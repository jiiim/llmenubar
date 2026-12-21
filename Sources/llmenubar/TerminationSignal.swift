// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Foundation

/// Turns a termination signal into a call on the main thread.
///
/// AppKit's default for SIGTERM ends the process without
/// `applicationShouldTerminate`, so a `kill` or `pkill` left the engine child
/// running with its port and memory. Handling the signal lets the app quit as
/// it does for Cmd-Q, which stops the server first. SIGKILL cannot be handled.
///
/// The handler runs from a run-loop block, not from a block on the main
/// dispatch queue. A quit that is answered later waits in a nested run loop,
/// and that loop cannot run the other blocks the quit needs while a block of
/// the serial main queue is still executing.
@MainActor
final class TerminationSignal {
    private let number: Int32
    private var source: DispatchSourceSignal?

    init(signal number: Int32 = SIGTERM, handler: @escaping @MainActor () -> Void) {
        self.number = number
        // The default action must be off before the source can see the signal.
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: DispatchQueue(label: "llmenubar.termination-signal"))
        source.setEventHandler {
            let mainLoop = CFRunLoopGetMain()
            CFRunLoopPerformBlock(mainLoop, CFRunLoopMode.commonModes.rawValue) {
                MainActor.assumeIsolated { handler() }
            }
            CFRunLoopWakeUp(mainLoop)
        }
        source.resume()
        self.source = source
    }

    isolated deinit { remove() }

    /// Stops handling the signal and restores its default action.
    func remove() {
        // Once only: a later handler of the same signal is not undone.
        guard let source else { return }
        source.cancel()
        self.source = nil
        signal(number, SIG_DFL)
    }
}
