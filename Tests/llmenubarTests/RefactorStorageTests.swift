// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import CryptoKit
import XCTest
@testable import llmenubar

final class RefactorStorageTests: XCTestCase {
    private func makeBF16ProjectorHeader() -> Data {
        var data = Data("GGUF".utf8)
        func appendUInt32(_ value: UInt32) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendUInt64(_ value: UInt64) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func appendString(_ text: String) {
            let bytes = Data(text.utf8)
            appendUInt64(UInt64(bytes.count))
            data.append(bytes)
        }
        appendUInt32(3) // version 3
        appendUInt64(1) // tensor count
        appendUInt64(1) // metadata kv count
        appendString("general.architecture")
        appendUInt32(8) // string
        appendString("clip")
        appendString("v.weight")
        appendUInt32(1)  // n_dims
        appendUInt64(16) // dim[0]
        appendUInt32(30) // BF16
        appendUInt64(0)  // offset
        return data
    }

    func testOldModelResultIsHiddenWhileReplacementIsPending() {
        let location = ModelCache.Location(path: "/tmp/cache", source: .llmenubar)
        let old = ModelStorageCheck(model: "owner/a", languageOnly: false, location: location, revision: "main")
        let report = ModelStorageReport(location: location, freeBytes: 100, outcome: .alreadyDownloaded)
        let result = ModelStorageResult(check: old, report: report)
        XCTAssertEqual(result.report(for: old), report)
        XCTAssertNil(result.report(for: ModelStorageCheck(model: "owner/b", languageOnly: false, location: location, revision: "main")))
        XCTAssertNil(result.report(for: ModelStorageCheck(model: "owner/a", languageOnly: true, location: location, revision: "main")))
        XCTAssertNil(result.report(for: ModelStorageCheck(model: "owner/a", languageOnly: false, location: location, revision: "other")))
        XCTAssertNil(result.report(for: ModelStorageCheck(
            model: "owner/a", languageOnly: false, location: location, revision: "main",
            offline: true, offlineChecksMatch: true
        )))
    }

    func testOfflineStatusStaysSilentWhenBuildOfflineChecksDoNotMatch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("offline-status-\(UUID().uuidString)")
        let cache = root.appendingPathComponent("cache")
        defer { try? FileManager.default.removeItem(at: root) }

        let commit = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        func place(_ repo: String, file: String) throws {
            let repoDir = cache.appendingPathComponent("models--\(repo.replacingOccurrences(of: "/", with: "--"))")
            let target = repoDir.appendingPathComponent("snapshots/\(commit)/\(file)")
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: target)
            let refFile = repoDir.appendingPathComponent("refs/main")
            try FileManager.default.createDirectory(at: refFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(commit.utf8).write(to: refFile)
        }

        try place("o/m-GGUF", file: "m-Q4.gguf")
        try place("o/draft", file: "config.json")
        try place("o/draft", file: "model.safetensors")
        try place("o/adapter", file: "mlx/default_t3/loop_adapter_mlx.json")
        try place("o/adapter", file: "mlx/default_t3/loop_adapter_mlx.safetensors")

        let location = ModelCache.Location(path: cache.path, source: .llmenubar)
        XCTAssertEqual(
            ModelStorageReport.assessOffline(
                model: "o/m-GGUF:Q4", subject: .model, languageOnly: false,
                location: location, revision: "", offlineChecksMatch: true, installedSelection: nil
            ).outcome,
            .alreadyDownloaded
        )
        XCTAssertEqual(
            ModelStorageReport.assessOffline(
                model: "o/m-GGUF:Q4", subject: .model, languageOnly: false,
                location: location, revision: "", offlineChecksMatch: false, installedSelection: nil
            ).outcome,
            .unknown
        )
        XCTAssertEqual(
            ModelStorageReport.assessOffline(
                model: "o/draft", subject: .draft, languageOnly: false,
                location: location, revision: "", offlineChecksMatch: true, installedSelection: nil
            ).outcome,
            .alreadyDownloaded
        )
        XCTAssertEqual(
            ModelStorageReport.assessOffline(
                model: "o/draft", subject: .draft, languageOnly: false,
                location: location, revision: "", offlineChecksMatch: false, installedSelection: nil
            ).outcome,
            .unknown
        )
        XCTAssertEqual(
            ModelStorageReport.assessOffline(
                model: "o/adapter:mlx/default_t3", subject: .loopAdapter, languageOnly: false,
                location: location, revision: "", offlineChecksMatch: true, installedSelection: nil
            ).outcome,
            .alreadyDownloaded
        )
        XCTAssertEqual(
            ModelStorageReport.assessOffline(
                model: "o/adapter:mlx/default_t3", subject: .loopAdapter, languageOnly: false,
                location: location, revision: "", offlineChecksMatch: false, installedSelection: nil
            ).outcome,
            .unknown
        )
    }

    func testOfflineChecksHonorSplashInstallationPinsDamagedAssembliesAndProjectors() throws {
        // Use a /tmp path so the test exercises Splash's /private/tmp canonicalization
        // against an independently computed /private/tmp SHA-256 pin owner.
        let id = UUID().uuidString
        let root = URL(fileURLWithPath: "/tmp/llmenubar-pins-\(id)")
        let cache = root.appendingPathComponent("cache")
        let splashData = root.appendingPathComponent("splash-data")
        defer { try? FileManager.default.removeItem(at: root) }

        let targetCommit = "1111111111111111111111111111111111111111"
        let draftCommit = "2222222222222222222222222222222222222222"
        func place(_ repo: String, commit: String, file: String, data: Data = Data("x".utf8)) throws {
            let repoDir = cache.appendingPathComponent("models--\(repo.replacingOccurrences(of: "/", with: "--"))")
            let target = repoDir.appendingPathComponent("snapshots/\(commit)/\(file)")
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
        }
        func writePin(_ repo: String, owner: String, commit: String) throws {
            let repoDir = cache.appendingPathComponent("models--\(repo.replacingOccurrences(of: "/", with: "--"))")
            let pin = repoDir.appendingPathComponent("refs/splash/\(owner)/\(commit)")
            try FileManager.default.createDirectory(at: pin.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(commit.utf8).write(to: pin)
        }

        // Neither repository has refs/main; both snapshots exist under their pinned commits.
        try place("unsloth/Qwen4-35B-A3B-GGUF", commit: targetCommit, file: "Qwen4-35B-A3B-UD-Q4_K_M-00001-of-00002.gguf")
        try place("unsloth/Qwen4-35B-A3B-GGUF", commit: targetCommit, file: "Qwen4-35B-A3B-UD-Q4_K_M-00002-of-00002.gguf")
        try place("RadixArk/Qwen4-35B-A3B-Dflash2", commit: draftCommit, file: "config.json")
        try place("RadixArk/Qwen4-35B-A3B-Dflash2", commit: draftCommit, file: "model.safetensors")

        var config = ServerConfiguration.Config()
        config.splashPath = TestHost.splashPath
        config.modelSource = .huggingFace
        config.huggingFaceModel = "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"
        config.draftModel = "RadixArk/Qwen4-35B-A3B-Dflash2"
        config.modelCacheDirectory = cache.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)"
        config.offline = true

        let readBuild = SplashBuild(
            identity: .splash(version: "1.7.8"),
            serveFlags: ["--model", "--port", "--host", "--strict-thinking", "--loop-adapter"]
        )
        let selection = try XCTUnwrap(SplashInstallation.selection(for: config, process: [:]))
        let linkPath = try XCTUnwrap(selection.linkPath())
        // Compute Splash's pin owner independently using the /private/tmp canonical spelling.
        let canonicalLink = linkPath.replacingOccurrences(of: "/tmp/", with: "/private/tmp/")
        let owner = SHA256.hash(data: Data(canonicalLink.utf8)).map { String(format: "%02x", $0) }.joined()

        // Without refs/main or pins, both target and draft are missing.
        XCTAssertEqual(Set(SplashDerivedState.offlineIssues(for: config, build: readBuild).keys), [.huggingFaceModel, .draftModel])

        // Adding refs/splash/<owner>/<commit> resolves draft immediately, while target still lacks mmproj when languageOnly is false.
        try writePin("unsloth/Qwen4-35B-A3B-GGUF", owner: owner, commit: targetCommit)
        try writePin("RadixArk/Qwen4-35B-A3B-Dflash2", owner: owner, commit: draftCommit)
        XCTAssertEqual(Set(SplashDerivedState.offlineIssues(for: config, build: readBuild).keys), [.huggingFaceModel])

        // Adding a valid root BF16 mmproj satisfies target via its per-installation pin.
        try place("unsloth/Qwen4-35B-A3B-GGUF", commit: targetCommit, file: "mmproj-BF16.gguf", data: makeBF16ProjectorHeader())
        XCTAssertTrue(SplashDerivedState.offlineIssues(for: config, build: readBuild).isEmpty)
        let location = ModelCache.Location(path: cache.path, source: .llmenubar)
        XCTAssertEqual(
            ModelStorageReport.assessOffline(
                model: config.huggingFaceModel, subject: .model, languageOnly: false,
                location: location, revision: "", offlineChecksMatch: true, installedSelection: selection
            ).outcome,
            .alreadyDownloaded
        )
        XCTAssertEqual(
            ModelStorageReport.assessOffline(
                model: config.draftModel, subject: .draft, languageOnly: false,
                location: location, revision: "", offlineChecksMatch: true, installedSelection: selection
            ).outcome,
            .alreadyDownloaded
        )

        // Another selection (languageOnly: true has a different selectionLink and pin owner) does not inherit these pins.
        var textOnly = config
        textOnly.languageOnly = true
        XCTAssertEqual(Set(SplashDerivedState.offlineIssues(for: textOnly, build: readBuild).keys), [.huggingFaceModel, .draftModel])

        // Remove refs/splash pins and leave a damaged assembly with model.json recording sources: Splash can rebuild offline.
        try FileManager.default.removeItem(at: cache.appendingPathComponent("models--unsloth--Qwen4-35B-A3B-GGUF/refs"))
        try FileManager.default.removeItem(at: cache.appendingPathComponent("models--RadixArk--Qwen4-35B-A3B-Dflash2/refs"))
        XCTAssertEqual(Set(SplashDerivedState.offlineIssues(for: config, build: readBuild).keys), [.huggingFaceModel, .draftModel])

        let assembly = splashData.appendingPathComponent("models/.resolved/damaged")
        try FileManager.default.createDirectory(at: assembly, withIntermediateDirectories: true)
        let manifest: [String: Any] = [
            "version": 1,
            "sources": [
                "target": ["repo": "unsloth/Qwen4-35B-A3B-GGUF", "revision": targetCommit],
                "draft": ["repo": "RadixArk/Qwen4-35B-A3B-Dflash2", "revision": draftCommit],
            ],
            "files": [
                "target/missing.gguf": ["path": "/nonexistent", "bytes": 1],
            ],
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: assembly.appendingPathComponent("model.json"))
        let linkURL = URL(fileURLWithPath: linkPath)
        try FileManager.default.createDirectory(at: linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: assembly.path)

        XCTAssertFalse(SplashInstallation.hasVerifiedAssembly(at: linkPath, records: .withChangeTime), "assembly itself is damaged")
        XCTAssertTrue(
            SplashDerivedState.offlineIssues(for: config, build: readBuild).isEmpty,
            "damaged assembly's recorded source commits still allow offline rebuild from cache"
        )
    }

    /// An installation Splash 1.9.0 built records no change time, and Splash
    /// 1.8.2 discards such a record: the app approves an offline start from it
    /// for the one engine and not for the other.
    func testAnInstalledModelCountsOfflineByTheRecordsOfTheEnginesRelease() throws {
        let root = URL(fileURLWithPath: "/tmp/llmenubar-records-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("cache")
        let splashData = root.appendingPathComponent("splash-data")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let blob = root.appendingPathComponent("blob")
        try Data("weights".utf8).write(to: blob)
        var config = ServerConfiguration.Config()
        config.splashPath = TestHost.splashPath
        config.modelSource = .huggingFace
        config.huggingFaceModel = "o/r:Q4"
        config.modelCacheDirectory = cache.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)"
        config.offline = true
        let linkURL = URL(fileURLWithPath: try XCTUnwrap(SplashInstallation.selection(for: config, process: [:])?.linkPath()))

        let assembly = root.appendingPathComponent("assembly")
        try FileManager.default.createDirectory(at: assembly.appendingPathComponent("target"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: assembly.appendingPathComponent("target/M.gguf").path, withDestinationPath: blob.path)
        try FileManager.default.createDirectory(at: linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: assembly.path)
        var recorded = stat()
        XCTAssertEqual(stat(blob.path, &recorded), 0)
        func nanoseconds(_ time: timespec) -> Int64 { Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec) }
        func write(changeTime: Bool) throws {
            let entry = "{\"path\": \"\(blob.path)\", \"bytes\": \(recorded.st_size), "
                + "\"mtime_ns\": \(nanoseconds(recorded.st_mtimespec)), "
                + (changeTime ? "\"ctime_ns\": \(nanoseconds(recorded.st_ctimespec)), " : "")
                + "\"digest\": \"\(String(repeating: "b", count: 40))\"}"
            try Data(splashRecordJSON(files: "{\"target/M.gguf\": \(entry)}").utf8)
                .write(to: assembly.appendingPathComponent("model.json"))
        }
        func build(_ version: String) -> SplashBuild {
            SplashBuild(identity: .splash(version: version), serveFlags: ["--model", "--port", "--host"])
        }

        try write(changeTime: false)
        XCTAssertTrue(SplashDerivedState.offlineIssues(for: config, build: build("1.9.0")).isEmpty, "1.9.0 builds no change time")
        XCTAssertEqual(
            Set(SplashDerivedState.offlineIssues(for: config, build: build("1.8.2")).keys), [.huggingFaceModel],
            "1.8.2 discards a record without one")

        try write(changeTime: true)
        XCTAssertTrue(SplashDerivedState.offlineIssues(for: config, build: build("1.8.2")).isEmpty, "1.8.2 builds a change time")
        XCTAssertTrue(SplashDerivedState.offlineIssues(for: config, build: build("1.9.0")).isEmpty, "1.9.0 reads and ignores it")
    }

    /// A download line says what is still to fetch and what room the download
    /// location has, so the amount reads as data to come, not as a shortfall.
    @MainActor
    func testTheDownloadLineSaysWhatIsToComeAndWhatRoomThereIs() {
        let location = ModelCache.Location(path: "/x", source: .llmenubar)
        func message(_ outcome: ModelStorageReport.Outcome, free: Int64?, reuse: Bool = false,
                     _ subject: ModelDownloadSubject = .model) -> String? {
            var report = ModelStorageReport(location: location, freeBytes: free, outcome: outcome)
            report.mayReuseCachedCopy = reuse
            return ModelStorageOutcomeLine.message(for: report, subject: subject)
        }
        let size = { (bytes: Int64) in ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        let need: Int64 = 31_280_000_000, free: Int64 = 450_000_000_000

        let fits = message(.fits(bytes: need), free: free)
        XCTAssertEqual(
            fits,
            "Downloads about \(size(need)) of model data not on this Mac yet. \(size(free)) is available in the download location. A draft model is not counted.")
        XCTAssertFalse(fits?.contains("Needs") == true)

        XCTAssertEqual(
            message(.wontFit(bytes: need), free: 5_000_000_000),
            "Downloads about \(size(need)) of model data not on this Mac yet. With the \(size(1_000_000_000)) it keeps free for a draft and working files it needs \(size(need + 1_000_000_000)), and only \(size(5_000_000_000)) is available in the download location. Choose another location or a smaller model.")
        // Room for the data but not for the reserve beside it says so.
        XCTAssertEqual(
            message(.wontFit(bytes: 10_000_000_000), free: 10_500_000_000),
            "Downloads about \(size(10_000_000_000)) of model data not on this Mac yet. With the \(size(1_000_000_000)) it keeps free for a draft and working files it needs \(size(11_000_000_000)), and only \(size(10_500_000_000)) is available in the download location. Choose another location or a smaller model.")
        XCTAssertEqual(
            message(.wontFit(bytes: need), free: 5_000_000_000, reuse: true),
            "Downloads up to \(size(need)) of model data not on this Mac yet. With the \(size(1_000_000_000)) it keeps free for a draft and working files it needs \(size(need + 1_000_000_000)), and only \(size(5_000_000_000)) is available in the download location. Splash may update an older copy in the cache and need less space.")
        XCTAssertEqual(
            message(.fits(bytes: 1_000_000_000), free: free, .draft),
            "Downloads about \(size(1_000_000_000)) of draft data not on this Mac yet. \(size(free)) is available in the download location.")
        XCTAssertEqual(
            message(.wontFit(bytes: 1_000_000_000), free: 100, .draft),
            "Downloads about \(size(1_000_000_000)) of draft data not on this Mac yet. With the \(size(1_000_000_000)) it keeps free for working files it needs \(size(2_000_000_000)), and only \(size(100)) is available in the download location. Choose another location.")
        XCTAssertEqual(
            message(.wontFit(bytes: 1_000_000_000), free: 100, .loopAdapter),
            "Downloads about \(size(1_000_000_000)) of adapter data not on this Mac yet. With the \(size(1_000_000_000)) it keeps free for working files it needs \(size(2_000_000_000)), and only \(size(100)) is available in the download location. Choose another location.")
        XCTAssertNil(message(.alreadyDownloaded, free: free))
        XCTAssertNil(message(.unknown, free: free))
    }

    func testSplashDataDirectoryChangesTriggerDerivedRefreshWithoutTouchingOtherVars() {
        var base = ServerConfiguration.Config()
        base.splashPath = TestHost.splashPath
        base.modelSource = .huggingFace
        base.huggingFaceModel = "o/m-GGUF:Q4"
        base.offline = true
        base.environment = "SPLASH_DATA_DIR=/tmp/a"

        var unrelated = base
        unrelated.environment = "SPLASH_DATA_DIR=/tmp/a\nOTHER_VAR=1"
        XCTAssertEqual(SettingsDerivedInputs(base), SettingsDerivedInputs(unrelated))
        XCTAssertEqual(
            SplashInstallation.selection(for: base, process: [:]),
            SplashInstallation.selection(for: unrelated, process: [:])
        )

        var moved = base
        moved.environment = "SPLASH_DATA_DIR=/tmp/b"
        XCTAssertNotEqual(SettingsDerivedInputs(base), SettingsDerivedInputs(moved))
        XCTAssertNotEqual(
            SplashInstallation.selection(for: base, process: [:]),
            SplashInstallation.selection(for: moved, process: [:])
        )
    }

    func testCachePresenceRequiresRequestedCommit() throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: cache) }
        let snapshot = cache.appendingPathComponent("models--owner--model/snapshots/abc123")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data([1]).write(to: snapshot.appendingPathComponent("weights.gguf"))
        XCTAssertTrue(ModelCache.holds("weights.gguf", of: "owner/model", in: cache.path, commit: "abc123"))
        XCTAssertFalse(ModelCache.holds("weights.gguf", of: "owner/model", in: cache.path, commit: "def456"))
        XCTAssertEqual(HubModelFiles.listingURL(repository: "owner/model", revision: "refs/pr/1")?.absoluteString,
                       "https://huggingface.co/api/models/owner/model/revision/refs%2Fpr%2F1?blobs=true")
    }
}
