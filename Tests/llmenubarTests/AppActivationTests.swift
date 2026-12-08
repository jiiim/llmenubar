// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import AppKit
import XCTest

@testable import llmenubar

@MainActor
final class AppActivationTests: XCTestCase {
    private func makeWindow(_ id: NSUserInterfaceItemIdentifier) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        window.identifier = id
        return window
    }

    func testOpeningSettingsOverAboutPicksSettingsEvenWhenAboutIsKey() {
        let about = makeWindow(AboutWindowController.windowIdentifier)
        let settings = makeWindow(SettingsView.windowIdentifier)

        let picked = AppActivation.targetWindow(
            for: SettingsView.windowIdentifier,
            in: [about, settings],
            keyWindow: about,
            isVisible: { _ in true }
        )
        XCTAssertTrue(picked === settings)
    }

    func testReturnsNilWhileRequestedWindowIsNotYetVisibleSoRetryContinues() {
        let about = makeWindow(AboutWindowController.windowIdentifier)
        let settings = makeWindow(SettingsView.windowIdentifier)

        let picked = AppActivation.targetWindow(
            for: SettingsView.windowIdentifier,
            in: [about, settings],
            keyWindow: about,
            isVisible: { $0 === about }
        )
        XCTAssertNil(picked, "must not fall back to About while Settings is still opening")
    }

    func testFallbackWithoutIdentifierPrefersVisibleKeyWindowThenLastVisible() {
        let about = makeWindow(AboutWindowController.windowIdentifier)
        let settings = makeWindow(SettingsView.windowIdentifier)

        let fromKey = AppActivation.targetWindow(
            for: nil,
            in: [about, settings],
            keyWindow: about,
            isVisible: { _ in true }
        )
        XCTAssertTrue(fromKey === about)

        let fromLastVisible = AppActivation.targetWindow(
            for: nil,
            in: [about, settings],
            keyWindow: nil,
            isVisible: { _ in true }
        )
        XCTAssertTrue(fromLastVisible === settings)
    }
}
