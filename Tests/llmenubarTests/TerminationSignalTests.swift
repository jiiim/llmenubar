// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import XCTest

@testable import llmenubar

/// A SIGTERM sent to the app must reach the app's own quit, which stops the
/// server first. SIGUSR2 stands in for it here: the test process must survive
/// the signal it raises.
@MainActor
final class TerminationSignalTests: XCTestCase {

    func testTheSignalCallsTheHandlerOnTheMainThreadInsteadOfEndingTheProcess() {
        let handled = expectation(description: "handler called")
        handled.expectedFulfillmentCount = 1
        let signal = TerminationSignal(signal: SIGUSR2) {
            XCTAssertTrue(Thread.isMainThread)
            handled.fulfill()
        }
        defer { signal.remove() }
        kill(getpid(), SIGUSR2)
        wait(for: [handled], timeout: 2)
    }

    func testARemovedSignalRestoresTheDefaultAction() {
        let signal = TerminationSignal(signal: SIGUSR2) {}
        signal.remove()
        var action = sigaction()
        sigaction(SIGUSR2, nil, &action)
        XCTAssertEqual(
            unsafeBitCast(action.__sigaction_u.__sa_handler, to: Int.self), unsafeBitCast(SIG_DFL, to: Int.self))
    }
}
