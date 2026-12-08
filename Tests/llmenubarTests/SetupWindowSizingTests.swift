// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import XCTest
@testable import llmenubar

final class SetupWindowSizingTests: XCTestCase {
    func testStepsThatFitAreShownInFull() {
        XCTAssertEqual(SetupWindowSizing.scrollHeight(steps: 700, buttons: 60, tallest: 1200), 700)
        XCTAssertFalse(SetupWindowSizing.scrolls(steps: 700, buttons: 60, tallest: 1200))
    }

    func testStepsTallerThanTheScreenScrollAboveTheButtons() {
        XCTAssertEqual(SetupWindowSizing.scrollHeight(steps: 900, buttons: 60, tallest: 600), 540)
        XCTAssertTrue(SetupWindowSizing.scrolls(steps: 900, buttons: 60, tallest: 600))
    }

    func testStepsThatExactlyFitDoNotScroll() {
        XCTAssertEqual(SetupWindowSizing.scrollHeight(steps: 540, buttons: 60, tallest: 600), 540)
        XCTAssertFalse(SetupWindowSizing.scrolls(steps: 540, buttons: 60, tallest: 600))
    }

    func testAScreenShorterThanTheButtonsLeavesNoNegativeHeight() {
        XCTAssertEqual(SetupWindowSizing.scrollHeight(steps: 900, buttons: 60, tallest: 40), 0)
    }
}

@MainActor
final class LocalModelCheckTests: XCTestCase {
    func testSlowInspectionRunsOffMainThreadAndStaleResultIsIgnored() async {
        let firstStarted = LockedFlag()
        let releaseFirst = DispatchSemaphore(value: 0)
        let inspectedOffMain = LockedFlag()

        let check = LocalModelCheck { path in
            if !Thread.isMainThread { inspectedOffMain.set() }
            if path == "/models/slow.gguf" {
                firstStarted.set()
                releaseFirst.wait()
                return "stale error from slow path"
            }
            return nil
        }

        // Selecting a slow path returns immediately without blocking the main actor.
        check.select(path: "/models/slow.gguf")
        XCTAssertTrue(check.isChecking)
        XCTAssertEqual(check.path, "/models/slow.gguf")
        for _ in 0..<400 where !firstStarted.value {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(firstStarted.value, "detached inspection did not start")
        XCTAssertTrue(inspectedOffMain.value, "inspection must run off the main thread")

        // Choosing another path supersedes the in-flight slow inspection.
        check.select(path: "/models/fast.gguf")
        for _ in 0..<200 where check.isChecking {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertFalse(check.isChecking)
        XCTAssertNil(check.error)

        // When the slow inspection finally finishes, its stale error is dropped.
        releaseFirst.signal()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(check.path, "/models/fast.gguf")
        XCTAssertNil(check.error)
        XCTAssertFalse(check.isChecking)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.withLock { flag } }
    func set() { lock.withLock { flag = true } }
}
