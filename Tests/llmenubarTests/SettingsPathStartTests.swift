// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import XCTest

@testable import llmenubar

final class SettingsPathStartTests: XCTestCase {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-start-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root.resolvingSymlinksInPath()
    }

    func testALoopAdapterNotChosenYetOpensInTheHuggingFaceCache() throws {
        let root = try makeRoot()
        let cache = root.appendingPathComponent(".cache/huggingface/hub")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        XCTAssertEqual(
            SettingsPathField.loopAdapter.panelStartDirectory(stored: "", huggingFaceCache: cache.path)?.path,
            cache.path
        )
        // A cache not made yet opens at its nearest parent.
        let missing = root.appendingPathComponent("other/hub")
        XCTAssertEqual(
            SettingsPathField.loopAdapter.panelStartDirectory(stored: "", huggingFaceCache: missing.path)?.path,
            root.path
        )
    }

    func testAChosenLoopAdapterOpensWhereItIs() throws {
        let root = try makeRoot()
        let cache = root.appendingPathComponent("hub")
        let adapter = root.appendingPathComponent("adapters/default_t3")
        for folder in [cache, adapter] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        XCTAssertEqual(
            SettingsPathField.loopAdapter.panelStartDirectory(stored: adapter.path, huggingFaceCache: cache.path)?.path,
            adapter.path
        )
        // One that has gone falls back to what is left of its path, not to the cache.
        let gone = root.appendingPathComponent("adapters/gone/default_t3")
        XCTAssertEqual(
            SettingsPathField.loopAdapter.panelStartDirectory(stored: gone.path, huggingFaceCache: cache.path)?.path,
            root.appendingPathComponent("adapters").path
        )
    }

    func testOtherRowsKeepTheirOwnStart() throws {
        let root = try makeRoot()
        let cache = root.appendingPathComponent("hub")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        for field in [SettingsPathField.draft, .visionProjector, .chatTemplate, .model] {
            XCTAssertNil(field.panelStartDirectory(stored: "", huggingFaceCache: cache.path), "\(field)")
        }
        XCTAssertNil(SettingsPathField.draft.panelStartDirectory(stored: "owner/repo", huggingFaceCache: cache.path), "a repository ID is no place on this Mac")
        let file = root.appendingPathComponent("chat.jinja")
        FileManager.default.createFile(atPath: file.path, contents: Data())
        XCTAssertEqual(
            SettingsPathField.chatTemplate.panelStartDirectory(stored: file.path, huggingFaceCache: cache.path)?.path,
            root.path,
            "a file's row opens in the file's folder"
        )
    }
}
