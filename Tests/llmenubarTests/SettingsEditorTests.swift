// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import XCTest
@testable import llmenubar

@MainActor
final class SettingsEditorTests: XCTestCase {
    func testSelectedPaneSurvivesSettingsSceneRecreationWithSingleOwner() {
        let suite = "settings-pane-tests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = manager()

        let firstSelection = SettingsPaneSelection(defaults: defaults)
        let firstEditor = SettingsEditor(server: server, paneSelection: firstSelection, inspect: { _ in .uninspected })
        XCTAssertEqual(firstEditor.selectedPaneRaw, SettingsPane.general.rawValue)

        // Editor writes go straight through the single SettingsPaneSelection owner.
        XCTAssertTrue(firstEditor.revealFirstValidationError(in: [.maxMemory: "bad"]))
        XCTAssertEqual(firstSelection.rawValue, SettingsPane.memory.rawValue)
        XCTAssertEqual(firstEditor.selectedPaneRaw, SettingsPane.memory.rawValue)

        // Recreating the scene and editor restores the same pane from defaults.
        let reopenedSelection = SettingsPaneSelection(defaults: defaults)
        let reopenedEditor = SettingsEditor(server: server, paneSelection: reopenedSelection, inspect: { _ in .uninspected })
        XCTAssertEqual(reopenedEditor.selectedPaneRaw, SettingsPane.memory.rawValue)

        reopenedSelection.rawValue = SettingsPane.diagnostics.rawValue
        XCTAssertEqual(reopenedEditor.selectedPaneRaw, SettingsPane.diagnostics.rawValue)
        XCTAssertEqual(SettingsPaneSelection(defaults: defaults).rawValue, SettingsPane.diagnostics.rawValue)
    }

    private actor Inspection {
        var continuation: CheckedContinuation<SplashDerivedState, Never>?
        func inspect() async -> SplashDerivedState {
            await withCheckedContinuation { continuation = $0 }
        }
        var waiting: Bool { continuation != nil }
        func finish() { continuation?.resume(returning: .uninspected); continuation = nil }
    }
    private func manager() -> ServerManager {
        let suite = "editor-tests-\(UUID())"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let config = ServerConfiguration(defaults: UserDefaults(suiteName: suite)!)
        var value = config.snapshot()
        value.splashPath = "/bin/sh"
        value.huggingFaceModel = "owner/model"
        config.replace(with: value)
        return ServerManager(config: config, notificationSink: { _, _ in })
    }
    private func waitForInspection(_ inspection: Inspection) async {
        for _ in 0..<1000 {
            if await inspection.waiting { return }
            await Task.yield()
        }
        XCTFail("inspection did not start")
    }
    private func settle() async { for _ in 0..<100 { await Task.yield() } }

    func testClosingDraftRejectsPendingApply() async {
        let server = manager(), inspection = Inspection()
        let editor = SettingsEditor(server: server, inspect: { _ in await inspection.inspect() })
        editor.draft.maxContext = "128K"
        editor.applySettings()
        await waitForInspection(inspection)
        editor.restoreActiveDraft(refreshDerived: false)
        await inspection.finish()
        await settle()
        XCTAssertEqual(server.configurationSnapshot().maxContext, "")
        XCTAssertFalse(editor.isApplyingSettings)
    }

    func testEditDuringApplyRejectsOlderCandidate() async {
        let server = manager(), inspection = Inspection()
        let editor = SettingsEditor(server: server, inspect: { _ in await inspection.inspect() })
        editor.draft.maxContext = "128K"
        editor.applySettings()
        await waitForInspection(inspection)
        editor.draft.maxContext = "64K"
        await inspection.finish()
        await settle()
        XCTAssertEqual(server.configurationSnapshot().maxContext, "")
        XCTAssertTrue(editor.statusNoticeIsFailure)
        XCTAssertEqual(editor.draft.maxContext, "64K")
    }

    func testChangedBaselineCannotBeOverwritten() async {
        let server = manager()
        let editor = SettingsEditor(server: server, inspect: { _ in .uninspected })
        editor.draft.maxContext = "128K"
        var replacement = server.configurationSnapshot()
        replacement.port = 18992
        server.config.replace(with: replacement)
        editor.applySettings()
        await settle()
        XCTAssertEqual(server.configurationSnapshot().port, 18992)
        XCTAssertEqual(server.configurationSnapshot().maxContext, "")
        XCTAssertTrue(editor.statusNoticeIsFailure)
    }

    func testChoosingLogFolderWithRejectedFileNameKeepsLastUsableName() {
        let server = manager()
        let editor = SettingsEditor(server: server, inspect: { _ in .uninspected })
        editor.draft.logPath = "/tmp/old/engine.log"
        editor.logNameText = "bad/name"
        editor.logNameDidChange()
        XCTAssertNotNil(editor.fileNameError())
        XCTAssertEqual(editor.draft.logPath, "/tmp/old/engine.log")

        editor.applyPickedPath(.logDirectory, path: "/tmp/new")
        XCTAssertEqual(editor.draft.logPath, "/tmp/new/engine.log", "keeps the last usable file name")

        editor.logNameText = ".."
        editor.applyPickedPath(.logDirectory, path: "/tmp/newer")
        XCTAssertEqual(editor.draft.logPath, "/tmp/newer/engine.log")

        editor.logNameText = "custom.log"
        editor.applyPickedPath(.logDirectory, path: "/tmp/newest")
        XCTAssertEqual(editor.draft.logPath, "/tmp/newest/custom.log")
    }
}
