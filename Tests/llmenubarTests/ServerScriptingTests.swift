// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import XCTest

@testable import llmenubar

/// What a script may do to the server: the rules as a table, and the commands
/// against a real manager whose engine is a stub script on a free port.
@MainActor
final class ServerScriptingTests: XCTestCase {

    private static let statuses: [ServerStatus] = [
        .stopped, .starting, .restarting, .running(pid: 7), .stopping, .error("boom"),
    ]

    private func plan(
        _ command: ServerScripting.Command, _ status: ServerStatus,
        setup: Bool = false, quitting: Bool = false
    ) -> ServerScripting.Plan {
        ServerScripting.plan(command, status: status, needsInitialSetup: setup, quitting: quitting)
    }

    func testEveryCommandIsRefusedWhileTheAppQuits() {
        for command in [ServerScripting.Command.start, .stop, .restart] {
            for status in Self.statuses {
                XCTAssertEqual(plan(command, status, quitting: true), .refuse(ServerScripting.quitting))
            }
        }
    }

    func testStopActsOnAnythingThatCanBeStoppedAndWaitsForAStopInProgress() {
        XCTAssertEqual(plan(.stop, .running(pid: 7)), .actAndWait)
        XCTAssertEqual(plan(.stop, .starting), .actAndWait, "cancels the start, as the menu does")
        XCTAssertEqual(plan(.stop, .restarting), .actAndWait)
        XCTAssertEqual(plan(.stop, .stopping), .actAndWait, "a stop in progress is stopped again")
        XCTAssertEqual(plan(.stop, .stopped), .none)
        XCTAssertEqual(plan(.stop, .error("boom")), .none)
    }

    func testStartActsFromStoppedAndErrorOnly() {
        XCTAssertEqual(plan(.start, .stopped), .act)
        XCTAssertEqual(plan(.start, .error("boom")), .act)
        XCTAssertEqual(plan(.start, .starting), .none)
        XCTAssertEqual(plan(.start, .restarting), .none)
        XCTAssertEqual(plan(.start, .running(pid: 7)), .none)
        XCTAssertEqual(plan(.start, .stopping), .refuse(ServerScripting.stopping))
    }

    func testRestartRestartsARunningServerAndStartsAStoppedOne() {
        XCTAssertEqual(plan(.restart, .running(pid: 7)), .act)
        XCTAssertEqual(plan(.restart, .stopped), .act)
        XCTAssertEqual(plan(.restart, .error("boom")), .act)
        XCTAssertEqual(plan(.restart, .starting), .none)
        XCTAssertEqual(plan(.restart, .restarting), .none)
        XCTAssertEqual(plan(.restart, .stopping), .refuse(ServerScripting.stopping))
    }

    func testAStartIsRefusedWhileSetupIsUnfinishedAndAStopIsNot() {
        for status in [ServerStatus.stopped, .error("boom")] {
            XCTAssertEqual(plan(.start, status, setup: true), .refuse(ServerScripting.setupUnfinished))
            XCTAssertEqual(plan(.restart, status, setup: true), .refuse(ServerScripting.setupUnfinished))
            XCTAssertEqual(plan(.stop, status, setup: true), .none)
        }
        XCTAssertEqual(plan(.restart, .running(pid: 7), setup: true), .act)
    }

    func testAStopWaitsLongerThanTheEngineIsGivenToExit() {
        XCTAssertGreaterThan(ServerScripting.stopTimeout, ProcessManager.defaultForceKillGrace)
        XCTAssertEqual(ProcessManager().forceKillGrace, ProcessManager.defaultForceKillGrace)
    }

    func testTheStatusAndTheDetailAreWhatAScriptReads() {
        XCTAssertEqual(Self.statuses.map(ServerScripting.statusName),
                       ["stopped", "starting", "restarting", "running", "stopping", "error"])
        XCTAssertEqual(ServerScripting.detail(.error("port in use")), "port in use")
        XCTAssertEqual(ServerScripting.detail(.running(pid: 7)), "")
    }

    func testTheSdefNamesTheCommandClassesTheAppDefines() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/LLMenuBar.sdef")
        let text = try String(contentsOf: url, encoding: .utf8)
        for name in ["LLMBStartServerCommand", "LLMBStopServerCommand", "LLMBRestartServerCommand"] {
            XCTAssertTrue(text.contains("class=\"\(name)\""))
            XCTAssertNotNil(NSClassFromString(name), "\(name) is not an Objective-C class of the app")
        }
        for key in ["serverStatus", "serverDetail"] {
            XCTAssertTrue(text.contains("key=\"\(key)\""))
            XCTAssertTrue(NSApplication.instancesRespond(to: Selector((key))))
        }
    }

    // MARK: - Against a manager

    @MainActor
    private final class Fixture {
        let directory: URL
        let ready: URL
        let manager: ServerManager
        let stub = LoopbackStubServer()
        private let suite: String

        init(setUp: Bool, grace: TimeInterval, ignoresSigterm: Bool) throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("llmenubar-scripting-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let splash = directory.appendingPathComponent("splash")
            ready = directory.appendingPathComponent("ready")
            // The marker is written after the trap is in place.
            let body = ignoresSigterm
                ? "trap '' TERM\ntouch '\(ready.path)'\nexec /bin/sleep 60"
                : "touch '\(ready.path)'\nexec /bin/sleep 60"
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: splash)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: splash.path)
            suite = "llmenubar-scripting-tests-\(UUID().uuidString)"
            let configuration = ServerConfiguration(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
            if setUp {
                var config = ServerConfiguration.Config()
                config.splashPath = splash.path
                config.huggingFaceModel = "owner/repo:Q4"
                config.host = "127.0.0.1"
                config.port = Int(stub.port)
                config.logPath = directory.appendingPathComponent("server.log").path
                configuration.replace(with: config)
                _ = configuration.save()
            }
            manager = ServerManager(
                config: configuration,
                processManager: ProcessManager(
                    forceKillGrace: grace, portWaitTimeout: 0.2, listenPortAvailable: { _, _ in true }),
                healthChecker: HealthChecker(
                    fastInterval: 1, steadyInterval: 1, stallAdvisoryInterval: 3_600, failureThreshold: 3),
                stabilityWindow: 300,
                notificationSink: { _, _ in }
            )
        }

        func shutDown() {
            manager.stop()
            // Until the engine is gone, so no child outlives the test.
            let deadline = Date().addingTimeInterval(10)
            while !ServerScripting.hasStopped(manager.status), Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            stub.stop()
            UserDefaults.standard.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func spin(timeout: TimeInterval = 12, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    private func run(
        _ command: ServerScripting.Command, on manager: ServerManager,
        stopTimeout: TimeInterval = ServerScripting.stopTimeout
    )
        -> (answered: Bool, refusal: ServerScripting.Refusal?, statusWhenAnswered: ServerStatus?, atOnce: Bool)
    {
        var result: (Bool, ServerScripting.Refusal?, ServerStatus?, Bool) = (false, nil, nil, false)
        ServerScriptingBridge.perform(command, on: manager, stopTimeout: stopTimeout) { refusal in
            result = (true, refusal, manager.status, false)
        }
        let atOnce = result.0
        spin { result.0 }
        result.3 = atOnce
        return result
    }

    func testStartThenStopWaitsForTheChildToExitEvenWhenItIgnoresSIGTERM() throws {
        let fixture = try Fixture(setUp: true, grace: 0.3, ignoresSigterm: true)
        defer { fixture.shutDown() }
        let started = run(.start, on: fixture.manager)
        XCTAssertTrue(started.atOnce, "a start answers when it is accepted")
        XCTAssertNil(started.refusal)
        spin { if case .running = fixture.manager.status { return true } else { return false } }
        guard case .running = fixture.manager.status else { return XCTFail("not running: \(fixture.manager.status)") }

        spin { FileManager.default.fileExists(atPath: fixture.ready.path) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.ready.path), "the engine is set up to ignore SIGTERM")
        let began = Date()
        let stopped = run(.stop, on: fixture.manager)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(began), 0.25, "it took the forced-kill grace")
        XCTAssertTrue(stopped.answered)
        XCTAssertFalse(stopped.atOnce, "the answer waits for the exit")
        XCTAssertNil(stopped.refusal)
        XCTAssertTrue(ServerScripting.hasStopped(try XCTUnwrap(stopped.statusWhenAnswered)), "\(String(describing: stopped.statusWhenAnswered))")

        let again = run(.stop, on: fixture.manager)
        XCTAssertTrue(again.atOnce, "stopping a stopped server answers at once")
        XCTAssertNil(again.refusal)
    }

    /// The wait for a stop holds its subscription and timer until it answers,
    /// and then lets go of them and of the script it answers.
    func testAnAnsweredStopReleasesWhatItHeld() throws {
        final class Probe {}
        let fixture = try Fixture(setUp: true, grace: 0.3, ignoresSigterm: false)
        defer { fixture.shutDown() }
        _ = run(.start, on: fixture.manager)
        spin { FileManager.default.fileExists(atPath: fixture.ready.path) }
        weak var probe: Probe?
        var answered = false
        do {
            let held = Probe()
            probe = held
            ServerScriptingBridge.perform(.stop, on: fixture.manager) { _ in
                _ = held
                answered = true
            }
        }
        spin { answered }
        XCTAssertTrue(answered)
        spin(timeout: 3) { probe == nil }
        XCTAssertNil(probe, "the completion is still held after the stop was answered")
    }

    func testAStopThatCannotBeConfirmedIsAnErrorNotASuccess() throws {
        let fixture = try Fixture(setUp: true, grace: 1, ignoresSigterm: true)
        defer { fixture.shutDown() }
        _ = run(.start, on: fixture.manager)
        spin { FileManager.default.fileExists(atPath: fixture.ready.path) }
        // The grace is longer than the wait, so the wait runs out first.
        let stopped = run(.stop, on: fixture.manager, stopTimeout: 0.3)
        XCTAssertEqual(stopped.refusal, ServerScripting.notStopped)
        XCTAssertFalse(ServerScripting.hasStopped(try XCTUnwrap(stopped.statusWhenAnswered)))
    }

    /// A health failure stops the engine and an automatic restart follows. An
    /// explicit stop during that stop ends it as a stop, not as a recovery.
    func testAStopDuringAHealthFailureShutdownLeavesTheServerStopped() {
        var lifecycle = ServerLifecycle()
        let id = UUID()
        _ = lifecycle.handle(.start(id, .manual))
        _ = lifecycle.handle(.launched(id, 7))
        _ = lifecycle.handle(.ready(id))
        _ = lifecycle.handle(.unhealthy(id, "no answer"))
        XCTAssertEqual(lifecycle.status, .stopping)
        XCTAssertEqual(ServerScripting.plan(.stop, status: lifecycle.status, needsInitialSetup: false, quitting: false), .actAndWait)
        _ = lifecycle.handle(.stop)
        let effects = lifecycle.handle(.exited(id, true, ""))
        XCTAssertEqual(lifecycle.status, .stopped)
        XCTAssertFalse(effects.contains { if case .waitForPort = $0 { return true } else { return false } })
    }

    /// A script has no one to dismiss a modal alert, and an alert would hold up
    /// its next Apple event, so a failed start is a status and a notification.
    func testAFailedScriptedStartIsAnErrorStatusNotAManualFailure() throws {
        let fixture = try Fixture(setUp: true, grace: 0.3, ignoresSigterm: false)
        defer { fixture.shutDown() }
        var config = fixture.manager.config.snapshot()
        config.splashPath = fixture.directory.appendingPathComponent("missing-splash").path
        fixture.manager.config.replace(with: config)
        var sources: [ServerLaunchSource] = []
        fixture.manager.onLaunchFailure = { sources.append($0.source) }

        let started = run(.start, on: fixture.manager)
        XCTAssertNil(started.refusal, "the start was accepted")
        spin { if case .error = fixture.manager.status { return true } else { return false } }
        guard case .error = fixture.manager.status else { return XCTFail("\(fixture.manager.status)") }
        XCTAssertFalse(ServerScripting.detail(fixture.manager.status).isEmpty)
        XCTAssertEqual(sources, [.scripted])
    }

    func testACommandCancelsAStartThatWaitsForTheAppToOpen() throws {
        let fixture = try Fixture(setUp: false, grace: 0.3, ignoresSigterm: false)
        defer { fixture.shutDown() }
        var calls = 0
        ServerScriptingBridge.onCommand = { calls += 1 }
        defer { ServerScriptingBridge.onCommand = nil }
        _ = run(.stop, on: fixture.manager)
        XCTAssertEqual(calls, 1)
    }

    func testAStartIsRefusedBeforeSetupAndStartsNothing() throws {
        let fixture = try Fixture(setUp: false, grace: 0.3, ignoresSigterm: false)
        defer { fixture.shutDown() }
        let started = run(.start, on: fixture.manager)
        XCTAssertEqual(started.refusal, ServerScripting.setupUnfinished)
        XCTAssertEqual(fixture.manager.status, .stopped)
    }

    func testACommandBeforeTheAppHasOpenedIsRefused() {
        var refusal: ServerScripting.Refusal?
        ServerScriptingBridge.perform(.start, on: nil) { refusal = $0 }
        XCTAssertEqual(refusal, ServerScripting.notReady)
    }
}
