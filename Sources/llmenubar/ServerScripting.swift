// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import AppKit
import Combine

/// What a script may do to the server, and what the app answers.
///
/// The commands take no parameters: they act on the settings already applied.
/// Whether a command applies follows the rules of the Server menu
/// (`ServerStatus.canStart`, `canStop`, `canRestart`).
enum ServerScripting {
    enum Command: Equatable {
        case start, stop, restart
    }

    struct Refusal: Equatable {
        let number: Int
        let message: String
    }

    enum Plan: Equatable {
        /// Nothing to do: the server is already where the command leads.
        case none
        /// Act, and answer when the action is accepted.
        case act
        /// Act, then answer when the server has stopped.
        case actAndWait
        case refuse(Refusal)
    }

    static let quitting = Refusal(number: 4501, message: "LLMenuBar is quitting.")
    static let setupUnfinished = Refusal(
        number: 4502, message: "Setup is not finished. Open LLMenuBar and finish setup first.")
    static let stopping = Refusal(number: 4503, message: "The server is stopping. Try again once it has stopped.")
    static let notReady = Refusal(number: 4504, message: "LLMenuBar has not finished opening.")
    static let notStopped = Refusal(
        number: 4505, message: "The server did not stop in time. Check its status before starting it again.")

    /// How long a stop may take before the script is answered anyway: the
    /// engine's SIGTERM grace and a margin, so a stop that needs the forced
    /// kill still ends inside it.
    static let stopTimeout: TimeInterval = ProcessManager.defaultForceKillGrace + 10

    static func plan(
        _ command: Command, status: ServerStatus, needsInitialSetup: Bool, quitting isQuitting: Bool
    ) -> Plan {
        if isQuitting { return .refuse(quitting) }
        switch command {
        case .stop:
            // A stop in progress is stopped again: it may be the end of a health
            // failure, which an automatic restart would follow, and an explicit
            // stop is what cancels that.
            if status.canStop { return .actAndWait }
            if case .stopping = status { return .actAndWait }
            return .none
        case .start, .restart:
            if status.canStart {
                return needsInitialSetup ? .refuse(setupUnfinished) : .act
            }
            if command == .restart, status.canRestart { return .act }
            if case .stopping = status { return .refuse(stopping) }
            return .none
        }
    }

    /// The status as a script reads it.
    static func statusName(_ status: ServerStatus) -> String {
        switch status {
        case .stopped: return "stopped"
        case .starting: return "starting"
        case .restarting: return "restarting"
        case .running: return "running"
        case .stopping: return "stopping"
        case .error: return "error"
        }
    }

    /// The error text while the status is `error`, else empty.
    static func detail(_ status: ServerStatus) -> String {
        if case .error(let message) = status { return message }
        return ""
    }

    /// Whether a stop has finished.
    static func hasStopped(_ status: ServerStatus) -> Bool {
        switch status {
        case .stopped, .error: return true
        case .starting, .restarting, .running, .stopping: return false
        }
    }
}

/// The server the scripting commands act on, set by the app delegate.
@MainActor
enum ServerScriptingBridge {
    static weak var server: ServerManager?
    /// Called when a command arrives, before it is carried out.
    static var onCommand: (() -> Void)?

    /// Carries out `command`. `completion` is called once with nil, or with the
    /// refusal, when the script may be answered; it is called at once unless
    /// the command waits for a stop.
    static func perform(
        _ command: ServerScripting.Command, on server: ServerManager?,
        stopTimeout: TimeInterval = ServerScripting.stopTimeout,
        completion: @escaping (ServerScripting.Refusal?) -> Void
    ) {
        guard let server else { return completion(ServerScripting.notReady) }
        // What a script asks for replaces a start that waits for the app to
        // finish opening.
        onCommand?()
        let plan = ServerScripting.plan(
            command, status: server.status,
            needsInitialSetup: server.needsInitialSetup, quitting: server.isQuitting)
        switch plan {
        case .refuse(let refusal):
            completion(refusal)
        case .none:
            completion(nil)
        case .act:
            switch command {
            case .restart where server.status.canRestart: server.restart()
            default: server.startFromScript()
            }
            completion(nil)
        case .actAndWait:
            server.stop()
            waitForStop(of: server, timeout: stopTimeout, completion: completion)
        }
    }

    /// Answers once the server has stopped, or after `timeout`.
    private static func waitForStop(
        of server: ServerManager, timeout: TimeInterval, completion: @escaping (ServerScripting.Refusal?) -> Void
    ) {
        if ServerScripting.hasStopped(server.status) { return completion(nil) }
        StopWait(server: server, timeout: timeout, completion: completion)
    }
}

/// One script's wait for a stop. It keeps itself alive through its status
/// subscription and its timer, and lets both go, with the completion, when it
/// answers, which the timer ensures it does.
@MainActor
private final class StopWait {
    private var subscription: AnyCancellable?
    private var timer: DispatchSourceTimer?
    private var completion: ((ServerScripting.Refusal?) -> Void)?

    @discardableResult
    init(server: ServerManager, timeout: TimeInterval, completion: @escaping (ServerScripting.Refusal?) -> Void) {
        self.completion = completion
        subscription = server.$status.dropFirst().sink { [self] status in
            // `$status` publishes before the property changes; answer a turn later.
            if ServerScripting.hasStopped(status) {
                DispatchQueue.main.async { MainActor.assumeIsolated { self.finish(nil) } }
            }
        }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler { [self] in
            // Success only for a server that has stopped by now.
            MainActor.assumeIsolated {
                finish(ServerScripting.hasStopped(server.status) ? nil : ServerScripting.notStopped)
            }
        }
        self.timer = timer
        timer.resume()
    }

    private func finish(_ refusal: ServerScripting.Refusal?) {
        guard let completion else { return }
        self.completion = nil
        subscription?.cancel()
        subscription = nil
        timer?.cancel()
        timer = nil
        completion(refusal)
    }
}

// MARK: - Apple events

/// Shared by the three commands.
class ServerScriptCommand: NSScriptCommand {
    var serverCommand: ServerScripting.Command { .start }

    /// Where the answer to one command is: given while it is still being
    /// carried out, or later, to a script that was suspended for it.
    private final class Answer {
        var carryingOut = true
        var given = false
        var refusal: ServerScripting.Refusal?
    }

    private func report(_ refusal: ServerScripting.Refusal?) {
        guard let refusal else { return }
        scriptErrorNumber = refusal.number
        scriptErrorString = refusal.message
    }

    override func performDefaultImplementation() -> Any? {
        let command = serverCommand
        // Apple events arrive on the main thread, where this object stays.
        nonisolated(unsafe) let script = self
        MainActor.assumeIsolated {
            let answer = Answer()
            ServerScriptingBridge.perform(command, on: ServerScriptingBridge.server) { refusal in
                if answer.carryingOut {
                    answer.given = true
                    answer.refusal = refusal
                } else {
                    script.report(refusal)
                    script.resumeExecution(withResult: nil)
                }
            }
            answer.carryingOut = false
            if answer.given {
                script.report(answer.refusal)
            } else {
                // A stop that has not finished: the script waits for it.
                script.suspendExecution()
            }
        }
        return nil
    }
}

@objc(LLMBStartServerCommand)
final class StartServerCommand: ServerScriptCommand {
    override var serverCommand: ServerScripting.Command { .start }
}

@objc(LLMBStopServerCommand)
final class StopServerCommand: ServerScriptCommand {
    override var serverCommand: ServerScripting.Command { .stop }
}

@objc(LLMBRestartServerCommand)
final class RestartServerCommand: ServerScriptCommand {
    override var serverCommand: ServerScripting.Command { .restart }
}

extension NSApplication {
    /// `server status` in the scripting dictionary.
    @objc var serverStatus: String {
        MainActor.assumeIsolated {
            ServerScriptingBridge.server.map { ServerScripting.statusName($0.status) } ?? "stopped"
        }
    }

    /// `server detail` in the scripting dictionary.
    @objc var serverDetail: String {
        MainActor.assumeIsolated {
            ServerScriptingBridge.server.map { ServerScripting.detail($0.status) } ?? ""
        }
    }
}
