// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import XCTest

@testable import llmenubar

/// The helpers that keep the other tests off the machine's own state.
final class TestHostTests: XCTestCase {
    func testAFreePortCanBeListenedOnAndIsNotTheDefault() {
        let port = TestHost.freePort()
        XCTAssertTrue((1_024...65_535).contains(port))
        XCTAssertNotEqual(port, ServerConfiguration.Config().port)
        XCTAssertTrue(PortWaiter.isListenPortAvailable(host: "127.0.0.1", port: port))
    }

    func testTheInspectionIsTheOneComputeWasGiven() {
        var config = ServerConfiguration.Config()
        config.splashPath = TestHost.splashPath
        let asked = LockedBox<[String]>([])
        let state = SplashDerivedState.compute(for: config) { path in
            asked.mutate { $0.append(path) }
            return (SplashBuild(identity: .splash(version: "9.9.9"), serveFlags: []), "stubbed")
        }
        XCTAssertEqual(asked.value, [TestHost.splashPath])
        XCTAssertEqual(state.build.identity, .splash(version: "9.9.9"))
        XCTAssertEqual(state.splashIssue, "stubbed")
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func mutate(_ change: (inout Value) -> Void) { lock.withLock { change(&stored) } }
}
