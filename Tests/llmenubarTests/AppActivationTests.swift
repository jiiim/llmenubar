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

    /// Opening a menu fronts every window. `NSApp.windows` is not in stacking
    /// order, so fronting in its order put About over Settings.
    func testFrontingKeepsTheStackingOrder() {
        let settings = makeWindow(SettingsView.windowIdentifier)
        let about = makeWindow(AboutWindowController.windowIdentifier)
        let elsewhere = makeWindow(InitialSetupView.windowIdentifier)
        let numbers = [ObjectIdentifier(settings): 11, ObjectIdentifier(about): 22, ObjectIdentifier(elsewhere): 33]

        let ordered = AppActivation.backToFront(
            [settings, about, elsewhere],
            frontToBack: [11, 99, 22],
            number: { numbers[ObjectIdentifier($0)]! }
        )
        // Each is fronted in turn, so the last one ends on top. A window the
        // list does not have, as on another space, goes furthest back.
        XCTAssertEqual(ordered.map(\.identifier), [elsewhere, about, settings].map(\.identifier))
    }
}
