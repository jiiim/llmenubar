// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import CryptoKit
import Darwin
import XCTest
@testable import llmenubar

final class ModelCacheTests: XCTestCase {
    private let home = "/Users/test"

    private func location(
        setting: String = "",
        environment: String = "",
        process: [String: String] = [:]
    ) -> ModelCache.Location {
        ModelCache.effectiveLocation(setting: setting, environmentText: environment, process: process, home: home)
    }

    // MARK: Which cache

    func testWithNoSettingItIsHuggingFacesDefault() {
        XCTAssertEqual(
            location(),
            .init(path: "/Users/test/.cache/huggingface/hub", source: .huggingFaceDefault)
        )
    }

    func testTheFolderChosenHereBeatsEveryOtherSetting() {
        let chosen = location(
            setting: "~/Models",
            environment: "HF_HUB_CACHE=/env",
            process: ["HF_HUB_CACHE": "/process"]
        )
        XCTAssertEqual(chosen, .init(path: "/Users/test/Models", source: .llmenubar))
    }

    func testTheUsersHuggingFaceSettingIsUsedAndNamed() {
        XCTAssertEqual(
            location(process: ["HF_HUB_CACHE": "/Volumes/Models/hf"]),
            .init(path: "/Volumes/Models/hf", source: .variable("HF_HUB_CACHE"))
        )
        XCTAssertEqual(
            location(process: ["HUGGINGFACE_HUB_CACHE": "/Volumes/Legacy/hf"]),
            .init(path: "/Volumes/Legacy/hf", source: .variable("HUGGINGFACE_HUB_CACHE"))
        )
        XCTAssertEqual(
            location(process: ["HF_HOME": "/data/hf"]),
            .init(path: "/data/hf/hub", source: .variable("HF_HOME"))
        )
        XCTAssertEqual(
            location(process: ["XDG_CACHE_HOME": "/data/cache"]),
            .init(path: "/data/cache/huggingface/hub", source: .variable("XDG_CACHE_HOME"))
        )
    }

    func testTheCacheVariableBeatsHFHome() {
        XCTAssertEqual(
            location(process: ["HF_HOME": "/home", "HF_HUB_CACHE": "/cache"]).path,
            "/cache"
        )
        XCTAssertEqual(
            location(process: ["HF_HOME": "/home", "HUGGINGFACE_HUB_CACHE": "/legacy"]).path,
            "/legacy"
        )
        XCTAssertEqual(
            location(process: ["HUGGINGFACE_HUB_CACHE": "/legacy", "HF_HUB_CACHE": "/cache"]).path,
            "/cache"
        )
    }

    func testTheShellIsNeverConsultedForTheEffectiveLocation() {
        // Only what setup saved, the environment setting and the inherited
        // environment decide; a shell profile is read once, at setup.
        XCTAssertEqual(location().source, .huggingFaceDefault)
    }

    func testVariablesFromAShellResolveToOneFolder() {
        XCTAssertEqual(
            ModelCache.location(fromVariables: ["HF_HOME": "/Volumes/Models/hf"], home: home),
            .init(path: "/Volumes/Models/hf/hub", source: .variable("HF_HOME"))
        )
        XCTAssertEqual(
            ModelCache.location(fromVariables: ["HF_HOME": "~/hf", "HF_HUB_CACHE": "/cache"], home: home)?.path,
            "/cache"
        )
        XCTAssertEqual(ModelCache.location(fromVariables: ["HF_HOME": "~/hf"], home: home)?.path, "/Users/test/hf/hub")
        XCTAssertNil(ModelCache.location(fromVariables: ["PATH": "/usr/bin"], home: home))
        XCTAssertEqual(ModelCache.Source.variable("HF_HOME").variableName, "HF_HOME")
        XCTAssertNil(ModelCache.Source.llmenubar.variableName)
    }

    func testAnInheritedSettingNeedsNoCopy() {
        XCTAssertNil(LoginShellEnvironment.cacheLocation(inheriting: ["HF_HOME": "/already"]))
        XCTAssertNil(LoginShellEnvironment.cacheLocation(inheriting: ["HUGGINGFACE_HUB_CACHE": "/legacy"]))
    }

    func testTheEnvironmentSettingBeatsTheInheritedEnvironment() {
        XCTAssertEqual(
            location(environment: "HF_HUB_CACHE=/env", process: ["HF_HUB_CACHE": "/process"]).path,
            "/env"
        )
    }

    func testBlankValuesAreIgnored() {
        XCTAssertEqual(location(process: ["HF_HUB_CACHE": "  "]).source, .huggingFaceDefault)
    }

    // MARK: Disk

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-cache-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testFreeSpaceIsReadFromTheNearestFolderThatExists() throws {
        let directory = try makeDirectory()
        XCTAssertNotNil(ModelCache.freeBytes(at: directory.path))
        XCTAssertNotNil(ModelCache.freeBytes(at: directory.appendingPathComponent("not/made/yet").path))
    }

    func testAnUnmountedVolumeHasNoFreeSpace() {
        XCTAssertNil(ModelCache.freeBytes(at: "/Volumes/llmenubar-not-mounted-\(UUID().uuidString)/hub"))
    }

    func testHoldsFindsAFileUnderAnyRevision() throws {
        let cache = try makeDirectory()
        let snapshot = cache.appendingPathComponent("models--o--r/snapshots/abc123")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: snapshot.appendingPathComponent("m-Q4.gguf").path, contents: Data())
        XCTAssertTrue(ModelCache.holds("m-Q4.gguf", of: "o/r", in: cache.path))
        XCTAssertFalse(ModelCache.holds("m-Q8.gguf", of: "o/r", in: cache.path))
        XCTAssertFalse(ModelCache.holds("m-Q4.gguf", of: "o/other", in: cache.path))
    }

    func testReceivedBytesCountsOnlyThisDownloadsFiles() throws {
        let cache = try makeDirectory()
        let blobs = cache.appendingPathComponent("models--o--r/blobs")
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
        func write(_ name: String, bytes: Int, modified: Date) throws {
            let url = blobs.appendingPathComponent(name)
            try Data(count: bytes).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
        let began = Date()
        try write("old-blob", bytes: 5_000, modified: began.addingTimeInterval(-3_600))
        try write("new.x1.incomplete", bytes: 3_000, modified: began.addingTimeInterval(10))
        try write("finished-blob", bytes: 2_000, modified: began.addingTimeInterval(20))
        XCTAssertEqual(ModelCache.receivedBytes(repository: "o/r", in: cache.path, since: began), 5_000)
        XCTAssertEqual(ModelCache.receivedBytes(repository: "o/missing", in: cache.path, since: began), 0)
    }

    // MARK: The login shell

    func testOnlyTheLinesBetweenTheMarkersAreRead() {
        let output = """
        Last login: Wed Nov 11 on ttys001
        welcome banner HF_HOME=/banner
        __LLMENUBAR_ENV_BEGIN__
        PATH=/usr/bin
        HF_HUB_CACHE=/Volumes/Models/hf
        HUGGINGFACE_HUB_CACHE=/Volumes/Legacy/hf
        HF_HOME=/Users/test/hf
        OTHER=1
        __LLMENUBAR_ENV_END__
        trailing noise XDG_CACHE_HOME=/no
        """
        XCTAssertEqual(
            LoginShellEnvironment.parse(output),
            [
                "HF_HUB_CACHE": "/Volumes/Models/hf",
                "HUGGINGFACE_HUB_CACHE": "/Volumes/Legacy/hf",
                "HF_HOME": "/Users/test/hf",
            ]
        )
        XCTAssertEqual(LoginShellEnvironment.parse("no markers HF_HOME=/x"), [:])
    }

    // MARK: Fitting a model

    private let listing: [HubFile] = [
        HubFile(name: "README.md", bytes: 5_000),
        HubFile(name: "Qwen3.8-27B-UD-Q4_K_M.gguf", bytes: 15_000_000_000),
        HubFile(name: "Qwen3.8-27B-UD-Q6_K.gguf", bytes: 20_000_000_000),
        HubFile(name: "Qwen3.8-27B-UD-IQ3_XXS.gguf", bytes: 10_000_000_000),
        HubFile(name: "mmproj-BF16.gguf", bytes: 900_000_000),
        HubFile(name: "mmproj-F16.gguf", bytes: 850_000_000),
    ]

    func testAVariantSelectsItsFileAndTheProjectorSplashTakesFirst() {
        let files = HubModelFiles.needed(from: listing, variant: "UD-Q6_K", languageOnly: false)
        XCTAssertEqual(files.map(\.name), ["Qwen3.8-27B-UD-Q6_K.gguf", "mmproj-BF16.gguf"])
        XCTAssertEqual(
            HubModelFiles.needed(from: listing, variant: "UD-Q6_K", languageOnly: true).map(\.name),
            ["Qwen3.8-27B-UD-Q6_K.gguf"],
            "text only skips the projector"
        )
    }

    func testAVariantDoesNotMatchALongerName() {
        XCTAssertEqual(
            HubModelFiles.needed(from: listing, variant: "Q6_K", languageOnly: true).map(\.name),
            ["Qwen3.8-27B-UD-Q6_K.gguf"]
        )
        XCTAssertEqual(HubModelFiles.needed(from: listing, variant: "Q4_K", languageOnly: true), [])
    }

    func testVariantSelectionMatchesSplashSelectGGUF() throws {
        // Complete Model-Q4_K_M.gguf beside an incomplete Model-UD-Q4_K_M split.
        let mixed = [
            HubFile(name: "Model-Q4_K_M.gguf", bytes: 10),
            HubFile(name: "Model-UD-Q4_K_M-00001-of-00002.gguf", bytes: 10),
        ]
        XCTAssertEqual(HubModelFiles.selectGGUF(in: mixed, variant: "Q4_K_M").map(\.name), ["Model-Q4_K_M.gguf"])
        XCTAssertEqual(
            HubModelFiles.selectGGUF(in: mixed, variant: "UD-Q4_K_M").map(\.name),
            ["Model-UD-Q4_K_M-00001-of-00002.gguf"]
        )

        // Whole file is preferred over incomplete split parts of the same name.
        let wholeAndSplit = [
            HubFile(name: "Model-Q4_K_M.gguf", bytes: 10),
            HubFile(name: "Model-Q4_K_M-00001-of-00002.gguf", bytes: 5),
        ]
        XCTAssertEqual(HubModelFiles.selectGGUF(in: wholeAndSplit, variant: "Q4_K_M").map(\.name), ["Model-Q4_K_M.gguf"])

        // Dot suffix `.VARIANT` matches when no `-VARIANT` root target exists.
        let dotted = [HubFile(name: "Model.Q4_K_M.gguf", bytes: 10)]
        XCTAssertEqual(HubModelFiles.selectGGUF(in: dotted, variant: "Q4_K_M").map(\.name), ["Model.Q4_K_M.gguf"])

        // Offline check accepts :Q4_K_M and rejects incomplete :UD-Q4_K_M in the same snapshot.
        let cache = try makeDirectory()
        let commit = "0123456789abcdef0123456789abcdef01234567"
        let repo = cache.appendingPathComponent("models--o--m-GGUF")
        let snapshot = repo.appendingPathComponent("snapshots/\(commit)")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("refs"), withIntermediateDirectories: true)
        try Data(commit.utf8).write(to: repo.appendingPathComponent("refs/main"))
        try Data().write(to: snapshot.appendingPathComponent("Model-Q4_K_M.gguf"))
        try Data().write(to: snapshot.appendingPathComponent("Model-UD-Q4_K_M-00001-of-00002.gguf"))
        XCTAssertTrue(ModelCache.holdsModel("o/m-GGUF:Q4_K_M", in: cache.path))
        XCTAssertFalse(ModelCache.holdsModel("o/m-GGUF:UD-Q4_K_M", in: cache.path))
    }

    func testShardsAndSubfoldersAreOneVariant() {
        let shards = [
            HubFile(name: "UD-Q4_K_XL/M-UD-Q4_K_XL-00001-of-00002.gguf", bytes: 60),
            HubFile(name: "UD-Q4_K_XL/M-UD-Q4_K_XL-00002-of-00002.gguf", bytes: 40),
            HubFile(name: "UD-Q2_K_XL/M-UD-Q2_K_XL-00001-of-00001.gguf", bytes: 30),
        ]
        XCTAssertEqual(
            HubModelFiles.needed(from: shards, variant: "UD-Q4_K_XL", languageOnly: true).map(\.bytes),
            [60, 40]
        )
    }

    func testAnMTPHeadADraftAndAnImportanceMatrixAreNotFetched() {
        let files = ["M-Q8_0.gguf", "mtp-M-Q8_0.gguf", "dflash-M-Q8_0.gguf", "DFlash-M-Q8_0.gguf",
                     "imatrix-M-Q8_0.gguf", "M-Q8_0-imatrix.gguf", "M-Q8_0.imatrix.gguf", "mmproj-M-BF16.gguf"]
        XCTAssertEqual(
            HubModelFiles.needed(from: files.map { HubFile(name: $0, bytes: 1) }, variant: "Q8_0", languageOnly: false)
                .map(\.name),
            ["M-Q8_0.gguf", "mmproj-M-BF16.gguf"]
        )
    }

    func testSplash178TakesTheQ8TableAndHasNoTableEnding() {
        func names(_ files: [String], _ variant: String) -> [String] {
            HubModelFiles.needed(
                from: files.map { HubFile(name: $0, bytes: 1) }, variant: variant, languageOnly: true,
                tableRule: .q8First
            ).map(\.name)
        }
        let q4 = "M-Q4-00001-of-00002.gguf"
        let both = ["ngram/M-ngram-BF16.gguf", "ngram/M-ngram-Q8_0.gguf"]
        XCTAssertEqual(names([q4] + both, "Q4"), [q4, "ngram/M-ngram-Q8_0.gguf"], "Q8_0 over BF16")
        XCTAssertEqual(names([q4, "ngram/M-ngram-BF16.gguf"], "Q4"), [q4, "ngram/M-ngram-BF16.gguf"], "the only table")
        XCTAssertEqual(
            names([q4, "ngram/M-ngram-F16.gguf", "ngram/M-ngram-BF16.gguf"], "Q4"), [q4],
            "several tables and no Q8_0: none, where 1.8.0 takes BF16"
        )
        XCTAssertEqual(names([q4] + both, "Q4-ngram-BF16"), [], "1.7.8 has no -ngram-TYPE ending")
    }

    func testASplitGGUFWithoutItsLastPartTakesTheSharedTable() {
        func names(_ files: [String], _ variant: String) -> [String] {
            HubModelFiles.needed(from: files.map { HubFile(name: $0, bytes: 1) }, variant: variant, languageOnly: true)
                .map(\.name)
        }
        let q4 = "M-Q4-00001-of-00002.gguf"
        let q8 = "M-Q8_0-00001-of-00002.gguf"
        let tables = ["ngram/M-ngram-BF16.gguf", "ngram/M-ngram-Q8_0.gguf"]
        // From Splash 1.8.0 the BF16 table, which 1.7.8 chose Q8_0 over.
        XCTAssertEqual(names([q4, q8] + tables, "Q4"), [q4, "ngram/M-ngram-BF16.gguf"])
        XCTAssertEqual(names([q4, q8] + tables, "Q8_0"), [q8, "ngram/M-ngram-BF16.gguf"], "the table is not a weight of its own")
        XCTAssertEqual(names([q4, "ngram/M-ngram-BF16.gguf"], "Q4"), [q4, "ngram/M-ngram-BF16.gguf"], "the only table")
        XCTAssertEqual(names([q4, "ngram/M-ngram-Q8_0.gguf"], "Q4"), [q4, "ngram/M-ngram-Q8_0.gguf"], "the only table")
        XCTAssertEqual(
            names([q4, "ngram/M-ngram-F16.gguf", "ngram/M-ngram-Q8_0.gguf"], "Q4"),
            [q4, "ngram/M-ngram-Q8_0.gguf"],
            "no BF16 table: the Q8_0 one"
        )
        XCTAssertEqual(
            names([q4, "ngram/M-ngram-F16.gguf", "ngram/M-ngram-F32.gguf"], "Q4"), [q4],
            "several tables and neither BF16 nor Q8_0: none"
        )
        let whole = [q4, "M-Q4-00002-of-00002.gguf"]
        XCTAssertEqual(names(whole + tables, "Q4"), whole, "a whole split GGUF takes no table")
        XCTAssertEqual(names(["M-Q4.gguf"] + tables, "Q4"), ["M-Q4.gguf"])

        // :VARIANT-ngram-TYPE takes another table, whatever its case.
        XCTAssertEqual(names([q4, q8] + tables, "Q4-ngram-Q8_0"), [q4, "ngram/M-ngram-Q8_0.gguf"])
        XCTAssertEqual(names([q4, q8] + tables, "q8_0-NGRAM-bf16"), [q8, "ngram/M-ngram-BF16.gguf"])
        XCTAssertEqual(names([q4, q8] + tables, "Q4-ngram-BF16"), [q4, "ngram/M-ngram-BF16.gguf"])
        XCTAssertEqual(names([q4, q8] + tables, "Q4-ngram-F16"), [], "no such table: no such variant")
        XCTAssertEqual(names([q4, q8] + tables, "-ngram-Q8_0"), [], "an ending needs a variant before it")

        // Only root split GGUFs take the shared table, matching Splash 1.8.0.
        let nested = "Q4/M-Q4-00001-of-00002.gguf"
        XCTAssertEqual(names([nested] + tables, "Q4"), [nested], "subfolder split GGUFs take no shared table")
        XCTAssertTrue(HubModelFiles.isWhole([HubFile(name: q4, bytes: 1), HubFile(name: "ngram/M-ngram-Q8_0.gguf", bytes: 1)]))
        XCTAssertFalse(HubModelFiles.isWhole([HubFile(name: nested, bytes: 1), HubFile(name: "ngram/M-ngram-Q8_0.gguf", bytes: 1)]))
    }

    func testMalformedGGUFShardCountsDoNotCrash() throws {
        XCTAssertFalse(HubModelFiles.isWhole([HubFile(name: "model-Q4-00001-of-00000.gguf", bytes: 1)]))
        XCTAssertFalse(HubModelFiles.isWhole([HubFile(name: "model-Q4-00000-of-00000.gguf", bytes: 1)]))
        XCTAssertFalse(HubModelFiles.isWhole([HubFile(name: "model-Q4-00000-of-00001.gguf", bytes: 1)]))
        XCTAssertTrue(HubModelFiles.isWhole([HubFile(name: "model-Q4-00001-of-00001.gguf", bytes: 1)]))
        XCTAssertTrue(HubModelFiles.isWhole([
            HubFile(name: "model-Q4-00001-of-00001.gguf", bytes: 1),
            HubFile(name: "ngram/model-ngram-Q8_0.gguf", bytes: 1),
        ]))

        let cache = try makeDirectory()
        let commit = "0123456789abcdef0123456789abcdef01234567"
        let snapshot = cache.appendingPathComponent("models--o--m-GGUF/snapshots/\(commit)")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        FileManager.default.createFile(
            atPath: snapshot.appendingPathComponent("model-Q4-00001-of-00000.gguf").path,
            contents: Data()
        )
        XCTAssertFalse(ModelCache.holdsModel("o/m-GGUF:Q4", revision: commit, in: cache.path))
    }

    private func makeGGUFv3Header(architecture: String, tensorTypes: [UInt32] = []) -> Data {
        ggufV3Header(architecture: architecture, tensorTypes: tensorTypes)
    }

    private func makeSafetensors(tensors: [String]) -> Data {
        var object: [String: Any] = ["__metadata__": ["format": "mlx"]]
        for name in tensors {
            object[name] = ["dtype": "F16", "shape": [1], "data_offsets": [0, 2]]
        }
        let header = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        var data = Data()
        var length = UInt64(header.count).littleEndian
        withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
        data.append(header)
        data.append(Data([0, 0]))
        return data
    }

    /// Splash loads a projector of the family's tower alone
    /// (`upstream.projector_fit`), whatever its weights.
    func testAProjectorOfAnotherTowerIsNoProjector() throws {
        let cache = try makeDirectory()
        let commit = "0123456789abcdef0123456789abcdef01234567"
        let repository = cache.appendingPathComponent("models--unsloth--Qwen4-35B-A3B-GGUF")
        let snapshot = repository.appendingPathComponent("snapshots/\(commit)")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repository.appendingPathComponent("refs"), withIntermediateDirectories: true)
        try Data(commit.utf8).write(to: repository.appendingPathComponent("refs/main"))
        try Data().write(to: snapshot.appendingPathComponent("Qwen4-35B-A3B-UD-Q4_K_M.gguf"))
        let projector = snapshot.appendingPathComponent("mmproj-Q8_0.gguf")
        func holds() -> Bool {
            ModelCache.holdsModel("unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", languageOnly: false, in: cache.path)
        }
        for type in ["pixtral", nil] as [String?] {
            try ggufV3Header(architecture: "clip", tensorTypes: [8], projectorType: type).write(to: projector)
            XCTAssertFalse(holds(), type ?? "no type")
            XCTAssertEqual(SplashModel.ggufProjector(atPath: projector.path), .init(precision: .q8_0, type: type))
        }
        // The other key is read where the first is absent.
        try ggufV3Header(architecture: "clip", tensorTypes: [8], projectorTypeKey: "clip.vision.projector_type")
            .write(to: projector)
        XCTAssertTrue(holds())
        // Another tower's projector of the same weights is in nobody's way.
        try ggufV3Header(architecture: "clip", tensorTypes: [8], projectorType: "pixtral")
            .write(to: snapshot.appendingPathComponent("mmproj-other-Q8_0.gguf"))
        XCTAssertTrue(holds())
    }

    /// The line under the model field follows the engine, as Apply does.
    func testTheOfflineStatusFollowsTheEnginesProjectorWeights() throws {
        let cache = try makeDirectory()
        let commit = "0123456789abcdef0123456789abcdef01234567"
        let repository = cache.appendingPathComponent("models--unsloth--Qwen4-35B-A3B-GGUF")
        let snapshot = repository.appendingPathComponent("snapshots/\(commit)")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repository.appendingPathComponent("refs"), withIntermediateDirectories: true)
        try Data(commit.utf8).write(to: repository.appendingPathComponent("refs/main"))
        try Data().write(to: snapshot.appendingPathComponent("Qwen4-35B-A3B-UD-Q4_K_M.gguf"))
        try ggufV3Header(architecture: "clip", tensorTypes: [8])
            .write(to: snapshot.appendingPathComponent("mmproj-Q8_0.gguf"))
        func status(_ version: String) -> ModelStorageReport.Outcome {
            ModelStorageReport.assessOffline(
                model: "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", subject: .model, languageOnly: false,
                location: ModelCache.effectiveLocation(setting: cache.path, environmentText: ""),
                revision: "", offlineChecksMatch: true, installedSelection: nil,
                projectors: SplashBuild(identity: .splash(version: version), serveFlags: []).projectorPrecisions
            ).outcome
        }
        XCTAssertEqual(status("1.9.3"), .alreadyDownloaded)
        XCTAssertEqual(status("1.9.2"), .unknown)
    }

    func testGGUFHeaderArchitectureProjectorSelectionAndAmbiguity() throws {
        let cache = try makeDirectory()
        let commit = "0123456789abcdef0123456789abcdef01234567"
        func place(_ repo: String, file: String, data: Data = Data()) throws {
            let repoDir = cache.appendingPathComponent("models--\(repo.replacingOccurrences(of: "/", with: "--"))")
            let target = repoDir.appendingPathComponent("snapshots/\(commit)/\(file)")
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
            let refFile = repoDir.appendingPathComponent("refs/main")
            try FileManager.default.createDirectory(at: refFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(commit.utf8).write(to: refFile)
        }

        let bf16Projector = makeGGUFv3Header(architecture: "clip", tensorTypes: [30, 0]) // BF16 + F32 -> BF16
        let f16Projector = makeGGUFv3Header(architecture: "clip", tensorTypes: [1, 0])   // F16 + F32 -> F16
        let q8Projector = makeGGUFv3Header(architecture: "clip", tensorTypes: [8, 0])    // Q8_0 + F32 -> Q8_0
        let q4Projector = makeGGUFv3Header(architecture: "clip", tensorTypes: [12])      // Q4_K -> unusable

        // Real GGUF v3 headers are parsed for general.architecture and projector precision.
        let qwen4File = cache.appendingPathComponent("qwen4.gguf")
        try makeGGUFv3Header(architecture: "qwen4exp").write(to: qwen4File)
        XCTAssertEqual(SplashModel.ggufArchitecture(atPath: qwen4File.path), "qwen4exp")
        let projFile = cache.appendingPathComponent("proj.gguf")
        try bf16Projector.write(to: projFile)
        XCTAssertEqual(SplashModel.ggufProjectorPrecision(atPath: projFile.path), .bf16)
        try f16Projector.write(to: projFile)
        XCTAssertEqual(SplashModel.ggufProjectorPrecision(atPath: projFile.path), .f16)
        try q8Projector.write(to: projFile)
        XCTAssertEqual(SplashModel.ggufProjectorPrecision(atPath: projFile.path), .q8_0)
        try q4Projector.write(to: projFile)
        XCTAssertNil(SplashModel.ggufProjectorPrecision(atPath: projFile.path))
        let badFile = cache.appendingPathComponent("not-gguf.bin")
        try Data("not gguf".utf8).write(to: badFile)
        XCTAssertNil(SplashModel.ggufArchitecture(atPath: badFile.path))
        XCTAssertNil(SplashModel.ggufProjectorPrecision(atPath: badFile.path))

        // Qwen4 GGUF requires a single unambiguous root BF16/F32/F16 projector when not languageOnly.
        try place("unsloth/Qwen4-35B-A3B-GGUF", file: "Qwen4-35B-A3B-UD-Q4_K_M-00001-of-00002.gguf")
        try place("unsloth/Qwen4-35B-A3B-GGUF", file: "Qwen4-35B-A3B-UD-Q4_K_M-00002-of-00002.gguf")
        XCTAssertFalse(ModelCache.holdsModel("unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", languageOnly: false, in: cache.path))
        XCTAssertTrue(ModelCache.holdsModel("unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", languageOnly: true, in: cache.path))
        // A subfolder projector and an unreadable one do not satisfy Qwen vision; a Q8_0 one
        // does only from Splash 1.9.3, where it comes after BF16, F32 and F16 (an
        // earlier engine served such a repository with Text only).
        let before193 = SplashBuild(identity: .splash(version: "1.9.2"), serveFlags: []).projectorPrecisions
        let from193 = SplashBuild(identity: .splash(version: "1.9.3"), serveFlags: []).projectorPrecisions
        try place("unsloth/Qwen4-35B-A3B-GGUF", file: "sub/mmproj-BF16.gguf", data: bf16Projector)
        try place("unsloth/Qwen4-35B-A3B-GGUF", file: "mmproj-corrupt.gguf", data: Data("bad".utf8))
        XCTAssertFalse(ModelCache.holdsModel("unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", languageOnly: false, projectors: from193, in: cache.path))
        try place("unsloth/Qwen4-35B-A3B-GGUF", file: "mmproj-Q8_0.gguf", data: q8Projector)
        XCTAssertFalse(ModelCache.holdsModel("unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", languageOnly: false, projectors: before193, in: cache.path),
                       "a Q8_0 projector alone is Text only for 1.9.2")
        XCTAssertTrue(ModelCache.holdsModel("unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", languageOnly: false, projectors: from193, in: cache.path),
                      "a Q8_0 projector alone serves images from 1.9.3")
        XCTAssertTrue(ModelCache.holdsModel("unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", languageOnly: true, projectors: before193, in: cache.path))
        // Two of Q8_0 describe no single tower, as two of any precision do.
        try place("unsloth/Qwen4-35B-A3B-GGUF", file: "mmproj-second-Q8_0.gguf", data: q8Projector)
        XCTAssertFalse(ModelCache.holdsModel("unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", languageOnly: false, projectors: from193, in: cache.path))
        try FileManager.default.removeItem(at: cache.appendingPathComponent(
            "models--unsloth--Qwen4-35B-A3B-GGUF/snapshots/\(commit)/mmproj-second-Q8_0.gguf"))

        // One BF16 projector (even alongside an F16 projector) is unambiguous and accepted,
        // and a Q8_0 one beside it is not in its way.
        try place("unsloth/Qwen4-35B-A3B-GGUF", file: "mmproj-F16.gguf", data: f16Projector)
        try place("unsloth/Qwen4-35B-A3B-GGUF", file: "mmproj-BF16.gguf", data: bf16Projector)
        for projectors in [before193, from193] {
            XCTAssertTrue(ModelCache.holdsModel("unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", languageOnly: false, projectors: projectors, in: cache.path))
        }

        // Adding a second root BF16 projector makes BF16 ambiguous, matching Splash select_vision refusal.
        try place("unsloth/Qwen4-35B-A3B-GGUF", file: "mmproj-second-BF16.gguf", data: bf16Projector)
        XCTAssertFalse(ModelCache.holdsModel("unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", languageOnly: false, in: cache.path))
        XCTAssertTrue(ModelCache.holdsModel("unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", languageOnly: true, in: cache.path))

        // Generic repo name with a qwen4exp GGUF header still requires a selectable root projector.
        try place("o/custom-GGUF", file: "model-Q4.gguf", data: makeGGUFv3Header(architecture: "qwen4exp"))
        XCTAssertFalse(ModelCache.holdsModel("o/custom-GGUF:Q4", languageOnly: false, in: cache.path))
        XCTAssertTrue(ModelCache.holdsModel("o/custom-GGUF:Q4", languageOnly: true, in: cache.path))
        try place("o/custom-GGUF", file: "mmproj-F16.gguf", data: f16Projector)
        XCTAssertTrue(ModelCache.holdsModel("o/custom-GGUF:Q4", languageOnly: false, in: cache.path))

        // Flint (vision=False) and Inkling (text_fallback=True) pass offline without a projector.
        try place("RecursiveSI/Flint-GGUF", file: "Flint-Q8_0.gguf", data: makeGGUFv3Header(architecture: "flint"))
        try place("unsloth/Inkling-2-Mini-GGUF", file: "Inkling-2-Mini-UD-Q4_K_M.gguf", data: makeGGUFv3Header(architecture: "inkling2_loop"))
        XCTAssertTrue(ModelCache.holdsModel("RecursiveSI/Flint-GGUF:Q8_0", languageOnly: false, in: cache.path))
        XCTAssertTrue(ModelCache.holdsModel("unsloth/Inkling-2-Mini-GGUF:UD-Q4_K_M", languageOnly: false, in: cache.path))
    }

    func testMLXOfflineVisionRulesMatchSplashForInklingFlintAndQwen() throws {
        let cache = try makeDirectory()
        let commit = "0123456789abcdef0123456789abcdef01234567"
        func place(_ repo: String, file: String, data: Data = Data()) throws {
            let repoDir = cache.appendingPathComponent("models--\(repo.replacingOccurrences(of: "/", with: "--"))")
            let target = repoDir.appendingPathComponent("snapshots/\(commit)/\(file)")
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
            let refFile = repoDir.appendingPathComponent("refs/main")
            try FileManager.default.createDirectory(at: refFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(commit.utf8).write(to: refFile)
        }
        let shardedIndex = Data(#"{"weight_map":{"model.embed.weight":"model-00001-of-00002.safetensors","model.vision_tower.patch":"model-00002-of-00002.safetensors"}}"#.utf8)

        // 1. Inkling MLX with only the text shard cached passes offline via automatic text fallback.
        try place("o/custom-inkling", file: "config.json", data: Data(#"{"text_config":{"model_type":"inkling2_loop_text"}}"#.utf8))
        try place("o/custom-inkling", file: "tokenizer.json")
        try place("o/custom-inkling", file: "tokenizer_config.json")
        try place("o/custom-inkling", file: "model.safetensors.index.json", data: shardedIndex)
        try place("o/custom-inkling", file: "model-00001-of-00002.safetensors")
        XCTAssertTrue(ModelCache.holdsModel("o/custom-inkling", languageOnly: false, in: cache.path))

        // 2. Flint MLX (vision=False) also needs only non-vision shards and no processor file.
        try place("o/custom-flint", file: "config.json", data: Data(#"{"model_type":"flint"}"#.utf8))
        try place("o/custom-flint", file: "tokenizer.json")
        try place("o/custom-flint", file: "tokenizer_config.json")
        try place("o/custom-flint", file: "model.safetensors.index.json", data: shardedIndex)
        try place("o/custom-flint", file: "model-00001-of-00002.safetensors")
        XCTAssertTrue(ModelCache.holdsModel("o/custom-flint", languageOnly: false, in: cache.path))

        // Splash 1.8.1 also counts MLX-LM's `visual.` tensors as the vision tower.
        let visualIndex = Data(#"{"weight_map":{"model.embed.weight":"model-00001-of-00002.safetensors","visual.patch":"model-00002-of-00002.safetensors"}}"#.utf8)
        try place("o/visual-qwen4", file: "config.json", data: Data(#"{"text_config":{"model_type":"qwen4_exp_text"}}"#.utf8))
        try place("o/visual-qwen4", file: "tokenizer.json")
        try place("o/visual-qwen4", file: "tokenizer_config.json")
        try place("o/visual-qwen4", file: "model.safetensors.index.json", data: visualIndex)
        try place("o/visual-qwen4", file: "model-00001-of-00002.safetensors")
        XCTAssertTrue(ModelCache.holdsModel("o/visual-qwen4", languageOnly: true, in: cache.path), "the tower's shard is not the text's")

        // 3. Qwen4 MLX requires an image processor config (preprocessor_config.json or processor_config.json with image_processor) when not text-only.
        try place("o/custom-qwen4", file: "config.json", data: Data(#"{"text_config":{"model_type":"qwen4_exp_text"}}"#.utf8))
        try place("o/custom-qwen4", file: "tokenizer-compat/tokenizer.json")
        try place("o/custom-qwen4", file: "tokenizer-compat/tokenizer_config.json")
        try place("o/custom-qwen4", file: "model.safetensors.index.json", data: shardedIndex)
        try place("o/custom-qwen4", file: "model-00001-of-00002.safetensors")
        try place("o/custom-qwen4", file: "model-00002-of-00002.safetensors")
        XCTAssertFalse(ModelCache.holdsModel("o/custom-qwen4", languageOnly: false, in: cache.path), "missing image processor")
        XCTAssertTrue(ModelCache.holdsModel("o/custom-qwen4", languageOnly: true, in: cache.path), "text-only skips image processor")

        // processor_config.json without image_processor object is still refused.
        try place("o/custom-qwen4", file: "processor_config.json", data: Data("{}".utf8))
        XCTAssertFalse(ModelCache.holdsModel("o/custom-qwen4", languageOnly: false, in: cache.path))
        try place("o/custom-qwen4", file: "processor_config.json", data: Data(#"{"image_processor":{"patch_size":16}}"#.utf8))
        XCTAssertTrue(ModelCache.holdsModel("o/custom-qwen4", languageOnly: false, in: cache.path))

        // 4. Single-file Qwen4 MLX inspects model.safetensors header for vision tower tensors when vision is enabled.
        try place("o/single-qwen4", file: "config.json", data: Data(#"{"text_config":{"model_type":"qwen4_exp_text"}}"#.utf8))
        try place("o/single-qwen4", file: "tokenizer.json")
        try place("o/single-qwen4", file: "tokenizer_config.json")
        try place("o/single-qwen4", file: "processor_config.json", data: Data(#"{"image_processor":{"patch_size":16}}"#.utf8))
        try place("o/single-qwen4", file: "model.safetensors", data: makeSafetensors(tensors: ["model.embed_tokens.weight"]))
        XCTAssertFalse(ModelCache.holdsModel("o/single-qwen4", languageOnly: false, in: cache.path), "text-only single safetensors lacks vision tower")
        XCTAssertTrue(ModelCache.holdsModel("o/single-qwen4", languageOnly: true, in: cache.path), "text-only mode accepts single safetensors without vision tower")

        try place("o/single-qwen4", file: "model.safetensors", data: Data("not-safetensors".utf8))
        XCTAssertFalse(ModelCache.holdsModel("o/single-qwen4", languageOnly: false, in: cache.path), "corrupt header refused with vision")

        try place("o/single-qwen4", file: "model.safetensors", data: makeSafetensors(tensors: ["model.embed_tokens.weight", "model.visual.patch_embed.weight"]))
        XCTAssertTrue(ModelCache.holdsModel("o/single-qwen4", languageOnly: false, in: cache.path), "vision tower tensor satisfies Qwen single-file MLX")
    }

    func testMLXOfflineVisionRulesMatchSplashForMuseGlimmer() throws {
        let cache = try makeDirectory()
        let commit = "0123456789abcdef0123456789abcdef01234567"
        func place(_ repo: String, file: String, data: Data = Data()) throws {
            let repoDir = cache.appendingPathComponent("models--\(repo.replacingOccurrences(of: "/", with: "--"))")
            let target = repoDir.appendingPathComponent("snapshots/\(commit)/\(file)")
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
            let refFile = repoDir.appendingPathComponent("refs/main")
            try FileManager.default.createDirectory(at: refFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(commit.utf8).write(to: refFile)
        }
        func index(_ tower: String) -> Data {
            Data(#"{"weight_map":{"model.language_model.embed.weight":"model-00001-of-00002.safetensors","\#(tower)":"model-00002-of-00002.safetensors"}}"#.utf8)
        }

        // Muse Glimmer serves text where its tower is missing, as Inkling 2 does:
        // a cache with the text shard alone is whole, with or without images.
        // Its tower's tensors, its adapter's and its projection's are in the
        // shards the text does not need, MLX's names and transformers'.
        for (repo, config, tower) in [
            ("o/muse-config", #"{"model_type":"muse_glimmer","text_config":{"model_type":"muse_glimmer_text"}}"#, "vision_tower.blocks.0.weight"),
            ("o/muse-adapter", #"{"text_config":{"model_type":"muse_glimmer_text"}}"#, "model.vision_adapter.mm.0.weight"),
            ("o/muse-projection", #"{"text_config":{"model_type":"muse_glimmer_text"}}"#, "vision_projection.weight"),
            ("o/muse-transformers", #"{"text_config":{"model_type":"muse_glimmer_text"}}"#, "model.vision_projection.weight"),
            // Nothing in its config names the family: its repository's name does.
            ("meta-models/Muse-Glimmer-1.5-30B-INT4", #"{"architectures":["SomethingElse"]}"#, "vision_adapter.mm.0.weight"),
        ] {
            try place(repo, file: "config.json", data: Data(config.utf8))
            try place(repo, file: "tokenizer.json")
            try place(repo, file: "tokenizer_config.json")
            try place(repo, file: "model.safetensors.index.json", data: index(tower))
            try place(repo, file: "model-00001-of-00002.safetensors")
            XCTAssertTrue(ModelCache.holdsModel(repo, languageOnly: false, in: cache.path), repo)
            XCTAssertTrue(ModelCache.holdsModel(repo, languageOnly: true, in: cache.path), repo)
        }

        // Without the text shard it is not whole.
        try place("o/muse-no-text", file: "config.json", data: Data(#"{"text_config":{"model_type":"muse_glimmer_text"}}"#.utf8))
        try place("o/muse-no-text", file: "tokenizer.json")
        try place("o/muse-no-text", file: "tokenizer_config.json")
        try place("o/muse-no-text", file: "model.safetensors.index.json", data: index("vision_projection.weight"))
        try place("o/muse-no-text", file: "model-00002-of-00002.safetensors")
        XCTAssertFalse(ModelCache.holdsModel("o/muse-no-text", languageOnly: false, in: cache.path))

        // A Qwen checkpoint's adapter and projection shards are its tower's too.
        try place("o/qwen4-adapter", file: "config.json", data: Data(#"{"text_config":{"model_type":"qwen4_exp_text"}}"#.utf8))
        try place("o/qwen4-adapter", file: "tokenizer.json")
        try place("o/qwen4-adapter", file: "tokenizer_config.json")
        try place("o/qwen4-adapter", file: "model.safetensors.index.json", data: index("model.vision_adapter.mm.0.weight"))
        try place("o/qwen4-adapter", file: "model-00001-of-00002.safetensors")
        XCTAssertTrue(ModelCache.holdsModel("o/qwen4-adapter", languageOnly: true, in: cache.path), "the adapter's shard is not the text's")
    }

    /// Splash 1.9.3's Mistral 5 Nano (`text_fallback`) serves text where its
    /// tower is missing, as Inkling 2 and Muse Glimmer do.
    func testOfflineRulesMatchSplashForMistral5Nano() throws {
        let cache = try makeDirectory()
        let commit = "0123456789abcdef0123456789abcdef01234567"
        func place(_ repo: String, file: String, data: Data = Data()) throws {
            let repoDir = cache.appendingPathComponent("models--\(repo.replacingOccurrences(of: "/", with: "--"))")
            let target = repoDir.appendingPathComponent("snapshots/\(commit)/\(file)")
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
            let refFile = repoDir.appendingPathComponent("refs/main")
            try FileManager.default.createDirectory(at: refFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(commit.utf8).write(to: refFile)
        }
        func index(_ tower: String) -> Data {
            Data(#"{"weight_map":{"language_model.model.embed_tokens.weight":"model-00001-of-00002.safetensors","\#(tower)":"model-00002-of-00002.safetensors"}}"#.utf8)
        }

        // An MLX checkpoint: the tower, as Splash names its prefixes (`kCheckpointPrefixes`) and
        // Mistral's projector beside it, is in shards the text does not need. Nothing but the
        // text shard is cached, and no image processor either.
        for (repo, config, tower) in [
            ("o/mistral-type", #"{"model_type":"mistral_large5","text_config":{"model_type":"mistral_large5"}}"#, "model.vision_tower.patch_conv.weight"),
            ("o/mistral-text-type", #"{"text_config":{"model_type":"mistral_large5_text"}}"#, "vision_tower.patch_conv.weight"),
            ("o/mistral-projector", #"{"text_config":{"model_type":"mistral_large5"}}"#, "multi_modal_projector.linear_1.weight"),
            ("o/mistral-model-projector", #"{"text_config":{"model_type":"mistral_large5"}}"#, "model.multi_modal_projector.linear_2.weight"),
            // Nothing in its config names the family: its repository's name does.
            ("mlx-community/NemoChonk-Nano-95B-A7B-Preview-oQ4e-mtp", #"{"architectures":["SomethingElse"]}"#, "multi_modal_projector.norm.weight"),
        ] {
            try place(repo, file: "config.json", data: Data(config.utf8))
            try place(repo, file: "tokenizer.json")
            try place(repo, file: "tokenizer_config.json")
            try place(repo, file: "model.safetensors.index.json", data: index(tower))
            try place(repo, file: "model-00001-of-00002.safetensors")
            XCTAssertTrue(ModelCache.holdsModel(repo, languageOnly: false, in: cache.path), repo)
            XCTAssertTrue(ModelCache.holdsModel(repo, languageOnly: true, in: cache.path), repo)
        }
        // The tokenizer is required of it as of every family: Splash refuses a checkpoint without a tokenizer.json.
        try place("o/mistral-no-tokenizer", file: "config.json", data: Data(#"{"text_config":{"model_type":"mistral_large5"}}"#.utf8))
        try place("o/mistral-no-tokenizer", file: "tokenizer_config.json")
        try place("o/mistral-no-tokenizer", file: "model.safetensors.index.json", data: index("vision_tower.x"))
        try place("o/mistral-no-tokenizer", file: "model-00001-of-00002.safetensors")
        XCTAssertFalse(ModelCache.holdsModel("o/mistral-no-tokenizer", languageOnly: true, in: cache.path))
        // Without the text shard it is not whole.
        try place("o/mistral-no-text", file: "config.json", data: Data(#"{"text_config":{"model_type":"mistral_large5"}}"#.utf8))
        try place("o/mistral-no-text", file: "tokenizer.json")
        try place("o/mistral-no-text", file: "tokenizer_config.json")
        try place("o/mistral-no-text", file: "model.safetensors.index.json", data: index("multi_modal_projector.linear_1.weight"))
        try place("o/mistral-no-text", file: "model-00002-of-00002.safetensors")
        XCTAssertFalse(ModelCache.holdsModel("o/mistral-no-text", languageOnly: false, in: cache.path))

        // A GGUF (`nemochonk`) is whole without a projector, with images or not, while a Qwen one is not.
        try place("unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF", file: "NemoChonk-Nano-95B-A7B-Preview-UD-IQ2_XXS.gguf",
                  data: makeGGUFv3Header(architecture: "nemochonk"))
        XCTAssertTrue(ModelCache.holdsModel("unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF:UD-IQ2_XXS", languageOnly: false, in: cache.path))
        XCTAssertTrue(ModelCache.holdsModel("unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF:UD-IQ2_XXS", languageOnly: true, in: cache.path))
        // Its MTP head, published beside it, is no target of the repository, and a name alone says
        // the same where the header cannot be read.
        try place("unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF", file: "mtp-NemoChonk-Nano-95B-A7B-Preview-UD-IQ2_XXS.gguf",
                  data: makeGGUFv3Header(architecture: "nemochonk"))
        XCTAssertTrue(ModelCache.holdsModel("unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF:UD-IQ2_XXS", languageOnly: false, in: cache.path))
        try place("ISTA-DASLab/NemoChonk-Nano-95B-A7B-Preview-GSQ-RCO-GGUF", file: "NemoChonk-Nano-95B-A7B-Preview-GSQ-RCO-IQ3_XXS.gguf",
                  data: Data("unreadable".utf8))
        XCTAssertTrue(ModelCache.holdsModel("ISTA-DASLab/NemoChonk-Nano-95B-A7B-Preview-GSQ-RCO-GGUF:IQ3_XXS", languageOnly: false, in: cache.path))
        XCTAssertFalse(ModelFamily.requiresVisionProjector(huggingFaceModel: "ISTA-DASLab/NemoChonk-Nano-95B-A7B-Preview-GSQ-RCO-GGUF:IQ3_XXS"))
        XCTAssertEqual(
            ModelFamily.mlxVisionRequirement(configAtPath: "/nowhere", huggingFaceModel: "mlx-community/NemoChonk-Nano-95B-A7B-Preview-oQ4e-mtp"),
            .optional
        )
    }

    func testARepositoryWithNoVariantIsItsWeights() {
        let mlx = [
            HubFile(name: "config.json", bytes: 1_000),
            HubFile(name: "model-00001-of-00002.safetensors", bytes: 4_000),
            HubFile(name: "model-00002-of-00002.safetensors", bytes: 3_000),
            HubFile(name: "README.md", bytes: 9_000),
            HubFile(name: ".gitattributes", bytes: 100),
        ]
        XCTAssertEqual(
            HubModelFiles.needed(from: mlx, variant: nil, languageOnly: false).map(\.name),
            ["config.json", "model-00001-of-00002.safetensors", "model-00002-of-00002.safetensors"]
        )

        // A repository without safetensors and with a single root GGUF selects that GGUF.
        let singleGGUF = [
            HubFile(name: "README.md", bytes: 500),
            HubFile(name: "model-Q4.gguf", bytes: 10_000),
            HubFile(name: "mmproj-F16.gguf", bytes: 1_000),
            HubFile(name: "mtp-model-Q4.gguf", bytes: 200),
        ]
        XCTAssertEqual(
            HubModelFiles.needed(from: singleGGUF, variant: nil, languageOnly: false).map(\.name),
            ["model-Q4.gguf", "mmproj-F16.gguf"]
        )
        XCTAssertEqual(
            HubModelFiles.needed(from: singleGGUF, variant: nil, languageOnly: true).map(\.name),
            ["model-Q4.gguf"]
        )
        // Multiple root GGUFs or folder-only GGUFs require :VARIANT.
        let multiGGUF = [
            HubFile(name: "model-Q4.gguf", bytes: 10_000),
            HubFile(name: "model-Q8.gguf", bytes: 20_000),
        ]
        XCTAssertEqual(HubModelFiles.needed(from: multiGGUF, variant: nil, languageOnly: true), [])
        let folderOnly = [HubFile(name: "Q4/model-Q4.gguf", bytes: 10_000)]
        XCTAssertEqual(HubModelFiles.needed(from: folderOnly, variant: nil, languageOnly: true), [])
    }

    func testARevisionOfTheFamilysOwnDraftIsPartOfTheSelectionLink() {
        // Vectors from Splash 1.8.1 `install.models.selection_link`: a draft
        // revision joins the hash where no draft is named.
        XCTAssertEqual(
            SplashInstallation.selectionLink(modelsDirectory: "/m", model: "o/m:Q4", draftRevision: "v2"),
            "/m/.selections/664dadba9453eee769abb9621ed71418d047c21c0b1152e4cb8354089e9ad04d"
        )
        XCTAssertEqual(
            SplashInstallation.selectionLink(
                modelsDirectory: "/m", model: "o/m:Q4", languageOnly: true, draftRevision: " v2 "
            ),
            "/m/.selections/7f42e0449c9a2e5f0a1b77f953e3f0ccfb6ce774f092de7b8275056042d89bdb"
        )
        XCTAssertEqual(
            SplashInstallation.selectionLink(modelsDirectory: "/m", model: "o/m:Q4", draftRevision: ""),
            "/m/o/m:Q4", "a blank revision is none"
        )
    }

    func testSplashInstallationSelectionLinksMatchSplash178() throws {
        // Vectors verified against Splash 1.7.8 `install/models.py --models /private/tmp/m ... link`.
        XCTAssertEqual(
            SplashInstallation.selectionLink(
                modelsDirectory: "/private/tmp/m",
                model: "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"
            ),
            "/private/tmp/m/unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"
        )
        XCTAssertEqual(
            SplashInstallation.selectionLink(
                modelsDirectory: "/private/tmp/m",
                model: "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M",
                languageOnly: true
            ),
            "/private/tmp/m/.selections/8d3dc581446cdc54ce944f96576c817bbbc2c87e47f12e2b9d84ac785ea2f4bb"
        )
        XCTAssertEqual(
            SplashInstallation.selectionLink(
                modelsDirectory: "/private/tmp/m",
                model: "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M",
                revision: "v2",
                draftModel: "RadixArk/Qwen4-35B-A3B-Dflash2"
            ),
            "/private/tmp/m/.selections/2ef1e96f4d2001edec567d98b405b2d1352bfc9fea78b46296a5381c06ad2762"
        )
        XCTAssertEqual(
            SplashInstallation.selectionLink(
                modelsDirectory: "/private/tmp/m",
                model: "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M",
                draftModel: "RadixArk/Qwen4-35B-A3B-Dflash2",
                draftRevision: "rev1"
            ),
            "/private/tmp/m/.selections/fb428a47551525a63ebb42a160909c977eed7bf523fec2e4efa8af14025654cc"
        )
        // Vectors verified against Splash 1.7.8 `install.hub.pin_owners`, including /tmp -> /private/tmp.
        let expectedDefaultOwner = ["8107f12e15d5e23ea90c231bf93e3626b2db22e6f05f4918e2594671c367675d"]
        let expectedTextOnlyOwner = ["36cae1fe0f37e14f3f60c87effbb1779411b13ea0a469db51cb7de54102232aa"]
        XCTAssertEqual(
            SplashInstallation.pinOwners(for: "/private/tmp/m/unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"),
            expectedDefaultOwner
        )
        XCTAssertEqual(
            SplashInstallation.pinOwners(for: "/tmp/m/unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"),
            expectedDefaultOwner
        )
        XCTAssertEqual(
            SplashInstallation.pinOwners(for: "/private/tmp/m/.selections/8d3dc581446cdc54ce944f96576c817bbbc2c87e47f12e2b9d84ac785ea2f4bb"),
            expectedTextOnlyOwner
        )
        XCTAssertEqual(
            SplashInstallation.pinOwners(for: "/tmp/m/.selections/8d3dc581446cdc54ce944f96576c817bbbc2c87e47f12e2b9d84ac785ea2f4bb"),
            expectedTextOnlyOwner
        )

        // Equivalent Unicode NFC/NFD directory spellings resolve to the on-disk directory entry's bytes.
        let unicodeRoot = "/tmp/llmenubar-unicode-\(UUID().uuidString)"
        let nfcDir = "\(unicodeRoot)/Caf\u{00E9}"
        let nfdDir = "\(unicodeRoot)/Cafe\u{0301}"
        XCTAssertEqual(unicodeRoot.withCString { mkdir($0, 0o755) }, 0)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: unicodeRoot) }
        XCTAssertEqual(nfcDir.withCString { mkdir($0, 0o755) }, 0)
        let nfcLink = "/private\(nfcDir)/models/o/m-GGUF:Q4"
        let nfdLink = "\(nfdDir)/models/o/m-GGUF:Q4"
        let nfcHash = SHA256.hash(data: Data(nfcLink.utf8)).map { String(format: "%02x", $0) }.joined()
        let nfdHash = SHA256.hash(data: Data("/private\(nfdLink)".utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertNotEqual(nfcHash, nfdHash)
        XCTAssertEqual(SplashInstallation.pinOwners(for: nfdLink), [nfcHash, nfdHash])
        XCTAssertEqual(SplashInstallation.pinOwners(for: "\(nfcDir)/models/o/m-GGUF:Q4"), [nfcHash])

        // End-to-end: a pin stored under the NFC owner is found when queried with the decomposed path.
        let cache = try makeDirectory()
        let commit = "0123456789abcdef0123456789abcdef01234567"
        let repoDir = cache.appendingPathComponent("models--o--m-GGUF")
        let snapshot = repoDir.appendingPathComponent("snapshots/\(commit)")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data().write(to: snapshot.appendingPathComponent("m-Q4.gguf"))
        let pinFile = repoDir.appendingPathComponent("refs/splash/\(nfcHash)/\(commit)")
        try FileManager.default.createDirectory(at: pinFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: pinFile)
        XCTAssertTrue(ModelCache.holdsModel("o/m-GGUF:Q4", languageOnly: true, installationLink: nfdLink, in: cache.path))

        // Models directory follows SPLASH_DATA_DIR, source checkout, else Application Support.
        XCTAssertEqual(
            SplashInstallation.modelsDirectory(
                splashPath: TestHost.splashPath,
                environmentText: "SPLASH_DATA_DIR=~/custom-splash",
                process: [:],
                home: home
            ),
            "/Users/test/custom-splash/models"
        )
        XCTAssertNil(
            SplashInstallation.modelsDirectory(
                splashPath: TestHost.splashPath,
                environmentText: "SPLASH_DATA_DIR=relative/dir",
                process: [:],
                home: home
            )
        )
        XCTAssertEqual(
            SplashInstallation.modelsDirectory(
                splashPath: "/Applications/Splash.app",
                environmentText: "",
                process: [:],
                home: home
            ),
            "/Users/test/Library/Application Support/Splash/models"
        )

        let checkout = try makeDirectory()
        try FileManager.default.createDirectory(at: checkout.appendingPathComponent("install"), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: checkout.appendingPathComponent("install/launcher.py").path, contents: Data())
        let splashScript = checkout.appendingPathComponent("splash")
        FileManager.default.createFile(atPath: splashScript.path, contents: Data())
        let resolvedCheckout = SplashInstallation.resolvePath(checkout.path)
        XCTAssertEqual(
            SplashInstallation.modelsDirectory(splashPath: splashScript.path, environmentText: "", process: [:], home: home),
            resolvedCheckout + "/install/models"
        )
        FileManager.default.createFile(atPath: checkout.appendingPathComponent("release.json").path, contents: Data())
        XCTAssertEqual(
            SplashInstallation.modelsDirectory(splashPath: splashScript.path, environmentText: "", process: [:], home: home),
            "/Users/test/Library/Application Support/Splash/models"
        )
    }

    func testASelectionIsMadeWithoutTouchingTheDisk() throws {
        var config = ServerConfiguration.Config()
        config.splashPath = "/no/such/place/splash"
        config.huggingFaceModel = "o/m-GGUF:Q4"
        config.environment = "SPLASH_DATA_DIR=/tmp/chosen-data"
        let selection = try XCTUnwrap(SplashInstallation.selection(for: config, process: [:]))
        XCTAssertEqual(selection.splashPath, "/no/such/place/splash")
        XCTAssertEqual(selection.dataDirectory, "/tmp/chosen-data")
        XCTAssertEqual(selection.linkPath(), "/tmp/chosen-data/models/o/m-GGUF:Q4", "resolved when the link is asked for")

        config.modelSource = .local
        XCTAssertNil(SplashInstallation.selection(for: config, process: [:]))
    }

    func testTheDataFolderSettingIsReadAsText() {
        let read = SplashInstallation.configuredDataDirectory(environmentText:process:)
        XCTAssertEqual(read("", [:]), "")
        XCTAssertEqual(read("", ["SPLASH_DATA_DIR": " /from/process "]), "/from/process")
        XCTAssertEqual(read("SPLASH_DATA_DIR=/from/settings", ["SPLASH_DATA_DIR": "/from/process"]), "/from/settings",
                       "the settings beat the process")
    }

    func testOnlyAnOfflineHubModelAsksAfterSplashsDataFolder() {
        var config = ServerConfiguration.Config()
        config.environment = "SPLASH_DATA_DIR=/tmp/chosen-data\nHF_HUB_OFFLINE=0"
        config.huggingFaceModel = "o/m-GGUF:Q4"
        XCTAssertEqual(SettingsDerivedInputs(config).offlineSplashDataDirectory, "")
        config.offline = true
        XCTAssertEqual(SettingsDerivedInputs(config).offlineSplashDataDirectory, "/tmp/chosen-data")
        config.modelSource = .local
        XCTAssertEqual(SettingsDerivedInputs(config).offlineSplashDataDirectory, "")
    }

    func testOfflineCacheFallbackMatchesSplashForDefaultBranchVariantsOnly() throws {
        let cache = try makeDirectory()
        let commitA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let commitB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        func place(_ repo: String, commit: String, file: String, ref: String? = nil) throws {
            let repoDir = cache.appendingPathComponent("models--\(repo.replacingOccurrences(of: "/", with: "--"))")
            let target = repoDir.appendingPathComponent("snapshots/\(commit)/\(file)")
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: target)
            if let ref {
                let refFile = repoDir.appendingPathComponent("refs/\(ref)")
                try FileManager.default.createDirectory(at: refFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(commit.utf8).write(to: refFile)
            }
        }

        // Default branch refs/main points to an incomplete commitB while commitA holds :Q4 whole.
        try place("o/m-GGUF", commit: commitA, file: "m-Q4.gguf")
        try place("o/m-GGUF", commit: commitB, file: "mmproj-F16.gguf", ref: "main")
        XCTAssertTrue(ModelCache.holdsModel("o/m-GGUF:Q4", in: cache.path), "default-branch :VARIANT falls back across snapshots")
        XCTAssertFalse(ModelCache.holdsModel("o/m-GGUF:Q4", revision: "v2", in: cache.path), "named revision never scans unrelated snapshots")
        XCTAssertFalse(ModelCache.holdsModel("o/m-GGUF:Q4", revision: "../main", in: cache.path), "unsafe ref path rejected")

        // Without :VARIANT (single root GGUF), Splash does not fall back to another snapshot.
        try place("o/one-GGUF", commit: commitA, file: "one-Q4.gguf")
        try place("o/one-GGUF", commit: commitB, file: "README.md", ref: "main")
        XCTAssertFalse(ModelCache.holdsModel("o/one-GGUF", in: cache.path))
        XCTAssertTrue(ModelCache.holdsModel("o/one-GGUF", revision: commitA, in: cache.path))
    }

    func testTheHubListingIsDecoded() throws {
        let json = #"{"id":"o/r","siblings":[{"rfilename":"a.gguf","size":12},{"rfilename":"b.md"}]}"#
        XCTAssertEqual(
            HubModelFiles.decode(Data(json.utf8)),
            [HubFile(name: "a.gguf", bytes: 12), HubFile(name: "b.md", bytes: nil)]
        )
        // The name the cache gives a file's blob: a large file's SHA-256, else the Git blob ID.
        let hashed = #"{"siblings":[{"rfilename":"w.safetensors","size":9,"blobId":"AAAA","lfs":{"sha256":"BBBB","size":9,"pointerSize":134}},{"rfilename":"c.json","size":3,"blobId":"CCCC"}]}"#
        XCTAssertEqual(
            HubModelFiles.decode(Data(hashed.utf8)),
            [HubFile(name: "w.safetensors", bytes: 9, hash: "bbbb"), HubFile(name: "c.json", bytes: 3, hash: "cccc")]
        )
        XCTAssertNil(HubModelFiles.decode(Data("{}".utf8)))
    }

    func testAFileIsHeldByItsBlobWhenTheRepositoryMovedToANewRevision() async throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-blob-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cache) }
        let repository = cache.appendingPathComponent("models--o--r")
        let blobs = repository.appendingPathComponent("blobs")
        let oldRevision = String(repeating: "a", count: 40), newRevision = String(repeating: "b", count: 40)
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
        let weightsHash = String(repeating: "1", count: 64), configHash = String(repeating: "2", count: 40)
        try Data(count: 24).write(to: blobs.appendingPathComponent(weightsHash))
        try Data(count: 7).write(to: blobs.appendingPathComponent(configHash))
        // Only the earlier revision's folder holds the links.
        let folder = repository.appendingPathComponent("snapshots/\(oldRevision)/mlx/t3")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("w.safetensors"), withDestinationURL: blobs.appendingPathComponent(weightsHash))
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("c.json"), withDestinationURL: blobs.appendingPathComponent(configHash))

        let weights = HubFile(name: "mlx/t3/w.safetensors", bytes: 24, hash: weightsHash)
        let config = HubFile(name: "mlx/t3/c.json", bytes: 7, hash: configHash)
        XCTAssertFalse(ModelCache.holds(weights.name, of: "o/r", in: cache.path, commit: newRevision), "the folder alone says no")
        XCTAssertTrue(ModelCache.holds(weights, of: "o/r", in: cache.path, commit: newRevision), "the blob is here")
        XCTAssertTrue(ModelCache.holds(config, of: "o/r", in: cache.path, commit: newRevision))
        // Bytes of another size, or no blob, are not the file.
        XCTAssertFalse(ModelCache.holds(HubFile(name: weights.name, bytes: 25, hash: weightsHash), of: "o/r", in: cache.path, commit: newRevision))
        XCTAssertFalse(ModelCache.holds(HubFile(name: weights.name, bytes: 24, hash: String(repeating: "3", count: 64)), of: "o/r", in: cache.path, commit: newRevision))
        // A file the Hub gave no hash for is looked for at the revision, as before.
        XCTAssertFalse(ModelCache.holds(HubFile(name: weights.name, bytes: 24), of: "o/r", in: cache.path, commit: newRevision))
        XCTAssertTrue(ModelCache.holds(HubFile(name: weights.name, bytes: 24), of: "o/r", in: cache.path, commit: oldRevision))
        // A name that is not a hash is never read as a path.
        XCTAssertFalse(ModelCache.holds(HubFile(name: "x", bytes: nil, hash: "../blobs/\(weightsHash)"), of: "o/r", in: cache.path, commit: newRevision))

        // The adapter's status after the repository moved on: nothing to fetch.
        let place = ModelCache.Location(path: cache.path, source: .llmenubar)
        let listing = [
            HubFile(name: "mlx/t3/loop_adapter_mlx.safetensors", bytes: 24, hash: weightsHash),
            HubFile(name: "mlx/t3/loop_adapter_mlx.json", bytes: 7, hash: configHash),
        ]
        let adapter = await ModelStorageReport.assessLoopAdapter(
            "o/r:mlx/t3", location: place, listing: listing, resolvedCommit: newRevision)
        XCTAssertEqual(adapter.outcome, .alreadyDownloaded)
        // And a file whose bytes did change is still to fetch.
        let changed = [
            HubFile(name: "mlx/t3/loop_adapter_mlx.safetensors", bytes: 24, hash: String(repeating: "4", count: 64)),
            HubFile(name: "mlx/t3/loop_adapter_mlx.json", bytes: 7, hash: configHash),
        ]
        let fresh = await ModelStorageReport.assessLoopAdapter(
            "o/r:mlx/t3", location: place, listing: changed, resolvedCommit: newRevision)
        XCTAssertEqual(fresh.outcome, .fits(bytes: 24))
    }

    func testModelIDsAreSplit() {
        XCTAssertEqual(HubModelFiles.parse("unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M")?.variant, "UD-Q4_K_M")
        XCTAssertNil(HubModelFiles.parse("mlx-community/Qwen3.8-27B-4bit")?.variant)
        XCTAssertNil(HubModelFiles.parse("not a model"))
    }

    func testTheReportSaysFitsWontFitAndAlreadyDownloaded() async throws {
        let cache = try {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("llmenubar-fit-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
            return directory
        }()
        let place = ModelCache.Location(path: cache.path, source: .llmenubar)
        let free = try XCTUnwrap(ModelCache.freeBytes(at: cache.path))

        // A model that fits.
        let small = [HubFile(name: "m-Q4.gguf", bytes: 1_000_000)]
        let fits = await ModelStorageReport.assess(model: "o/r:Q4", languageOnly: true, location: place, listing: small)
        XCTAssertEqual(fits.outcome, .fits(bytes: 1_000_000))

        // One bigger than the disk.
        let huge = [HubFile(name: "m-Q4.gguf", bytes: free + 10_000_000_000)]
        let wont = await ModelStorageReport.assess(model: "o/r:Q4", languageOnly: true, location: place, listing: huge)
        XCTAssertEqual(wont.outcome, .wontFit(bytes: free + 10_000_000_000))

        // The same file already in the cache needs nothing.
        let snapshot = cache.appendingPathComponent("models--o--r/snapshots/abc")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: snapshot.appendingPathComponent("m-Q4.gguf").path, contents: Data())
        let present = await ModelStorageReport.assess(model: "o/r:Q4", languageOnly: true, location: place, listing: huge)
        XCTAssertEqual(present.outcome, .alreadyDownloaded)

        // Text that is no model, and a listing with nothing for the variant, say nothing.
        let none = await ModelStorageReport.assess(model: "o/r:Q9", languageOnly: true, location: place, listing: small)
        XCTAssertEqual(none.outcome, .unknown)
        let junk = await ModelStorageReport.assess(model: "oops", languageOnly: true, location: place, listing: small)
        XCTAssertEqual(junk.outcome, .unknown)
    }

    func testDraftAndLoopAdapterStorageReports() async throws {
        let cache = try makeDirectory()
        let place = ModelCache.Location(path: cache.path, source: .llmenubar)
        let commit = "0123456789abcdef0123456789abcdef01234567"

        // Single-file draft with optional mask embedding.
        let singleListing = [
            HubFile(name: "config.json", bytes: 100),
            HubFile(name: "model.safetensors", bytes: 5_000),
            HubFile(name: "mask_embedding.safetensors", bytes: 400),
            HubFile(name: "README.md", bytes: 9_000),
        ]
        let singleMissing = await ModelStorageReport.assessDraft(
            " o/draft ", location: place, listing: singleListing, resolvedCommit: commit
        )
        XCTAssertEqual(singleMissing.outcome, .fits(bytes: 5_500))

        let draftSnap = cache.appendingPathComponent("models--o--draft/snapshots/\(commit)")
        try FileManager.default.createDirectory(at: draftSnap, withIntermediateDirectories: true)
        for name in ["config.json", "model.safetensors", "mask_embedding.safetensors"] {
            FileManager.default.createFile(atPath: draftSnap.appendingPathComponent(name).path, contents: Data())
        }
        let singleCached = await ModelStorageReport.assessDraft(
            "o/draft", location: place, listing: singleListing, resolvedCommit: commit
        )
        XCTAssertEqual(singleCached.outcome, .alreadyDownloaded)

        // Sharded draft.
        let shardedListing = [
            HubFile(name: "config.json", bytes: 100),
            HubFile(name: "model.safetensors.index.json", bytes: 200),
            HubFile(name: "model-00001-of-00002.safetensors", bytes: 3_000),
            HubFile(name: "model-00002-of-00002.safetensors", bytes: 4_000),
        ]
        let shardedMissing = await ModelStorageReport.assessDraft(
            "o/sharded", location: place, listing: shardedListing, resolvedCommit: commit
        )
        XCTAssertEqual(shardedMissing.outcome, .fits(bytes: 7_300))

        // Loop adapter with outer slashes and whitespace.
        let adapterListing = [
            HubFile(name: "mlx/default_t3/loop_adapter_mlx.json", bytes: 50),
            HubFile(name: "mlx/default_t3/loop_adapter_mlx.safetensors", bytes: 24_000),
        ]
        let adapterMissing = await ModelStorageReport.assessLoopAdapter(
            " o/adapter:/mlx/default_t3/ ", location: place, listing: adapterListing, resolvedCommit: commit
        )
        XCTAssertEqual(adapterMissing.outcome, .fits(bytes: 24_050))

        let adapterMalformed = await ModelStorageReport.assessLoopAdapter(
            "o/adapter:mlx//default_t3", location: place, listing: adapterListing, resolvedCommit: commit
        )
        XCTAssertEqual(adapterMalformed.outcome, .unknown)

        let adapterSnap = cache.appendingPathComponent("models--o--adapter/snapshots/\(commit)/mlx/default_t3")
        try FileManager.default.createDirectory(at: adapterSnap, withIntermediateDirectories: true)
        for name in SplashOptionValues.loopAdapterFiles {
            FileManager.default.createFile(atPath: adapterSnap.appendingPathComponent(name).path, contents: Data())
        }
        let adapterCached = await ModelStorageReport.assessLoopAdapter(
            "o/adapter:mlx/default_t3", location: place, listing: adapterListing, resolvedCommit: commit
        )
        XCTAssertEqual(adapterCached.outcome, .alreadyDownloaded)
    }

    func testOnlyTheMissingFilesCount() async throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-part-\(UUID().uuidString)")
        let snapshot = cache.appendingPathComponent("models--o--r/snapshots/abc")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: cache) }
        try ggufV3Header(architecture: "clip", tensorTypes: [1])
            .write(to: snapshot.appendingPathComponent("mmproj-F16.gguf"))
        let files = [HubFile(name: "m-Q4.gguf", bytes: 5_000), HubFile(name: "mmproj-F16.gguf", bytes: 700)]
        let report = await ModelStorageReport.assess(
            model: "o/r:Q4", languageOnly: false,
            location: .init(path: cache.path, source: .llmenubar), listing: files
        )
        XCTAssertEqual(report.outcome, .fits(bytes: 5_000), "the projector is already there")
    }

    /// A projector of weights Splash passes over is not the one it loads, so
    /// it spares no download.
    func testACachedLaterProjectorDoesNotSpareThePreferredOne() async throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-proj-\(UUID().uuidString)")
        let snapshot = cache.appendingPathComponent("models--o--r/snapshots/abc")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: cache) }
        let weights = HubFile(name: "m-Q4.gguf", bytes: 5_000)
        let bf16 = HubFile(name: "mmproj-m-BF16.gguf", bytes: 31)
        let f16 = HubFile(name: "mmproj-m-F16.gguf", bytes: 29)
        let q8 = HubFile(name: "mmproj-m-Q8_0.gguf", bytes: 17)
        func place(_ file: HubFile) {
            let type: UInt32 = file.name.contains("BF16") ? 30 : file.name.contains("F16") ? 1 : 8
            let data = file.name.contains("mmproj") ? ggufV3Header(architecture: "clip", tensorTypes: [type]) : Data()
            FileManager.default.createFile(atPath: snapshot.appendingPathComponent(file.name).path, contents: data)
        }
        func outcome(_ listing: [HubFile]) async -> ModelStorageReport.Outcome {
            await ModelStorageReport.assess(
                model: "o/r:Q4", languageOnly: false,
                location: .init(path: cache.path, source: .llmenubar), listing: listing
            ).outcome
        }
        place(weights)
        place(q8)
        var found = await outcome([weights, q8, f16, bf16])
        XCTAssertEqual(found, .fits(bytes: 31))
        place(f16)
        found = await outcome([weights, q8, f16, bf16])
        XCTAssertEqual(found, .fits(bytes: 31), "F16 comes after BF16")
        found = await outcome([weights, q8, f16])
        XCTAssertEqual(found, .alreadyDownloaded, "and before Q8_0")
        found = await outcome([weights, q8])
        XCTAssertEqual(found, .alreadyDownloaded, "Q8_0 where it is all there is")
        place(bf16)
        found = await outcome([weights, q8, f16, bf16])
        XCTAssertEqual(found, .alreadyDownloaded)
        // A name that says no weights may be any, so names cannot choose.
        XCTAssertEqual(
            HubModelFiles.projector(
                among: [HubFile(name: "mmproj-Q8_0.gguf", bytes: 1), HubFile(name: "mmproj.gguf", bytes: 2)],
                tower: nil),
            .uncertain)
    }

    /// A cached projector is judged by what it holds: its tower, and whether
    /// the family takes its weights and in what order.
    func testACachedProjectorCountsOnlyAsTheOneSplashTakes() async throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-tower-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: cache) }
        /// What is left to fetch of `repository`, holding `architecture`
        /// weights and, of `listing`, the projector `cached`.
        func outcome(
            _ repository: String, architecture: String, cached: (name: String, header: Data),
            listing: [HubFile], version: String = "1.9.3", also: (name: String, header: Data)? = nil
        ) async throws -> ModelStorageReport.Outcome {
            try? FileManager.default.removeItem(at: cache)
            let snapshot = cache.appendingPathComponent(
                "models--\(repository.replacingOccurrences(of: "/", with: "--"))/snapshots/abc")
            try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
            try ggufV3Header(architecture: architecture).write(to: snapshot.appendingPathComponent("m-Q4.gguf"))
            try cached.header.write(to: snapshot.appendingPathComponent(cached.name))
            if let also { try also.header.write(to: snapshot.appendingPathComponent(also.name)) }
            return await ModelStorageReport.assess(
                model: "\(repository):Q4", languageOnly: false,
                location: .init(path: cache.path, source: .llmenubar),
                listing: [HubFile(name: "m-Q4.gguf", bytes: 5_000)] + listing,
                projectors: SplashBuild(identity: .splash(version: version), serveFlags: []).projectorPrecisions
            ).outcome
        }
        func header(_ type: UInt32, _ tower: String) -> Data {
            ggufV3Header(architecture: "clip", tensorTypes: [type], projectorType: tower)
        }

        // Muse Glimmer takes Q8_0 before its INT4 tower, whose tensors are Q4_1.
        let int4 = HubFile(name: "mmproj-muse-INT4.gguf", bytes: 16)
        let museQ8 = HubFile(name: "mmproj-muse-Q8_0.gguf", bytes: 17)
        var found = try await outcome(
            "o/r", architecture: "muse-glimmer",
            cached: (int4.name, header(3, "muse-glimmer-1.5")), listing: [int4, museQ8])
        XCTAssertEqual(found, .fits(bytes: 17))
        found = try await outcome(
            "o/r", architecture: "muse-glimmer",
            cached: (int4.name, header(3, "muse-glimmer-1.5")), listing: [int4])
        XCTAssertEqual(found, .alreadyDownloaded, "INT4 where it is all there is")

        // Another family's projector is passed over, however it is named.
        let pixtral = HubFile(name: "mmproj-BF16.gguf", bytes: 31)
        let qwenQ8 = HubFile(name: "mmproj-Q8_0.gguf", bytes: 17)
        found = try await outcome(
            "o/r", architecture: "qwen4exp", cached: (pixtral.name, header(30, "pixtral")), listing: [pixtral, qwenQ8])
        XCTAssertEqual(found, .fits(bytes: 17))
        found = try await outcome(
            "o/r", architecture: "qwen4exp", cached: (pixtral.name, header(30, "pixtral")), listing: [pixtral])
        XCTAssertEqual(found, .unknown, "a Qwen model has no start with that")
        found = try await outcome(
            "o/r", architecture: "nemochonk", cached: (pixtral.name, header(30, "pixtral")), listing: [pixtral, qwenQ8])
        XCTAssertEqual(found, .alreadyDownloaded, "it is Mistral 5 Nano's own")

        // None to take, or two of the precision Splash takes first, is no
        // start for a Qwen model; the other families serve text.
        let twin = HubFile(name: "mmproj-other-Q8_0.gguf", bytes: 18)
        for (architecture, tower, expected) in [
            ("qwen4exp", "qwen3vl_merger", ModelStorageReport.Outcome.unknown),
            ("nemochonk", "pixtral", .alreadyDownloaded),
        ] {
            found = try await outcome(
                "o/r", architecture: architecture, cached: (qwenQ8.name, header(8, tower)), listing: [qwenQ8, twin])
            XCTAssertEqual(found, .unknown, "\(architecture): the one on the Hub may be another tower's")
            found = try await outcome(
                "o/r", architecture: architecture, cached: (twin.name, header(8, tower)), listing: [qwenQ8, twin],
                also: (qwenQ8.name, header(8, tower)))
            XCTAssertEqual(found, expected, "\(architecture): two cached")
            found = try await outcome(
                "o/r", architecture: architecture, cached: ("unlisted.gguf", Data()), listing: [qwenQ8, twin])
            XCTAssertEqual(found, .unknown, "\(architecture): neither is read")
            found = try await outcome(
                "o/r", architecture: architecture, cached: ("unlisted.gguf", Data()), listing: [])
            XCTAssertEqual(found, expected, "\(architecture): none listed")
        }

        // A name with no weights in it could rank anywhere among others.
        let plain = HubFile(name: "mmproj-a.gguf", bytes: 10)
        let other = HubFile(name: "mmproj-b.gguf", bytes: 17)
        found = try await outcome(
            "o/r", architecture: "muse-glimmer", cached: ("unlisted.gguf", Data()), listing: [plain, other])
        XCTAssertEqual(found, .unknown, "two on the Hub")
        found = try await outcome(
            "o/r", architecture: "muse-glimmer",
            cached: (other.name, header(8, "muse-glimmer-1.5")), listing: [plain, other])
        XCTAssertEqual(found, .unknown, "beside a cached Q8_0")
        found = try await outcome(
            "o/r", architecture: "muse-glimmer", cached: ("unlisted.gguf", Data()), listing: [plain])
        XCTAssertEqual(found, .fits(bytes: 10), "alone it is the one there is")

        // The Qwen families take Q8_0 from 1.9.3 alone.
        found = try await outcome(
            "o/r", architecture: "qwen35", cached: (qwenQ8.name, header(8, "qwen3vl_merger")), listing: [qwenQ8])
        XCTAssertEqual(found, .alreadyDownloaded)
        found = try await outcome(
            "o/r", architecture: "qwen35", cached: (qwenQ8.name, header(8, "qwen3vl_merger")), listing: [qwenQ8],
            version: "1.9.2")
        XCTAssertEqual(found, .unknown)
    }

    func testTheProjectorSplashTakesFirstCountsAsTheModelsVision() async throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-proj-\(UUID().uuidString)")
        let snapshot = cache.appendingPathComponent("models--o--r/snapshots/abc")
        try FileManager.default.createDirectory(at: snapshot.appendingPathComponent("notes"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: cache) }
        FileManager.default.createFile(atPath: snapshot.appendingPathComponent("m-Q4.gguf").path, contents: Data())
        FileManager.default.createFile(atPath: snapshot.appendingPathComponent("notes/mmproj.txt").path, contents: Data())
        let files = [
            HubFile(name: "m-Q4.gguf", bytes: 5_000),
            HubFile(name: "notes/mmproj.txt", bytes: 50),
            HubFile(name: "mmproj-BF16.gguf", bytes: 900),
            HubFile(name: "mmproj-F16.gguf", bytes: 850),
        ]
        // Non-GGUF or nested files named mmproj do not satisfy the root GGUF projector.
        let missingProjector = await ModelStorageReport.assess(
            model: "o/r:Q4", languageOnly: false,
            location: .init(path: cache.path, source: .llmenubar), listing: files
        )
        XCTAssertEqual(missingProjector.outcome, .fits(bytes: 900))

        FileManager.default.createFile(atPath: snapshot.appendingPathComponent("mmproj-BF16.gguf").path,
                                       contents: ggufV3Header(architecture: "clip", tensorTypes: [30]))
        let report = await ModelStorageReport.assess(
            model: "o/r:Q4", languageOnly: false,
            location: .init(path: cache.path, source: .llmenubar), listing: files
        )
        XCTAssertEqual(report.outcome, .alreadyDownloaded)
    }

    /// A model installed with the Q8_0 table of its repository, 1.7.8's choice,
    /// is whole to Splash 1.8.0, which keeps the table an installation has
    /// (`upstream._keeping_table`) where its own choice is BF16.
    func testAnInstallationKeepsItsSharedTable() async throws {
        let cache = try makeDirectory()
        let snapshot = cache.appendingPathComponent("models--o--r/snapshots/abc")
        try FileManager.default.createDirectory(at: snapshot.appendingPathComponent("ngram"), withIntermediateDirectories: true)
        for name in ["M-Q4-00001-of-00002.gguf", "ngram/M-ngram-Q8_0.gguf"] {
            FileManager.default.createFile(atPath: snapshot.appendingPathComponent(name).path, contents: Data())
        }
        let place = ModelCache.Location(path: cache.path, source: .llmenubar)
        let listing = [
            HubFile(name: "M-Q4-00001-of-00002.gguf", bytes: 1_000),
            HubFile(name: "ngram/M-ngram-BF16.gguf", bytes: 4_000),
            HubFile(name: "ngram/M-ngram-Q8_0.gguf", bytes: 2_000),
        ]
        func record(_ table: String, version: Int = 1) -> String {
            splashRecordJSON(files: """
            {"target/M-Q4-00001-of-00002.gguf": \(splashRecordEntry("\(snapshot.path)/M-Q4-00001-of-00002.gguf")),
             "target/M-ngram-Q8_0.gguf": \(splashRecordEntry("\(snapshot.path)/\(table)"))}
            """, version: version)
        }
        func installation(_ json: String) throws -> String {
            let link = try makeDirectory()
            try Data(json.utf8).write(to: link.appendingPathComponent("model.json"))
            return link.path
        }

        let without = await ModelStorageReport.assess(model: "o/r:Q4", languageOnly: true, location: place, listing: listing)
        XCTAssertEqual(without.outcome, .fits(bytes: 4_000), "no installation: Splash 1.8.0's own choice, BF16")

        let kept = try installation(record("ngram/M-ngram-Q8_0.gguf"))
        let installed = await ModelStorageReport.assess(
            model: "o/r:Q4", languageOnly: true, location: place, listing: listing, installationLink: kept)
        XCTAssertEqual(installed.outcome, .alreadyDownloaded, "the installation's table stays, and nothing is fetched")

        // A record that names no table of this listing, or is not Splash's, keeps nothing.
        let other = try installation(record("ngram/M-ngram-F16.gguf"))
        let unlisted = await ModelStorageReport.assess(
            model: "o/r:Q4", languageOnly: true, location: place, listing: listing, installationLink: other)
        XCTAssertEqual(unlisted.outcome, .fits(bytes: 4_000))
        let newer = try installation(record("ngram/M-ngram-Q8_0.gguf", version: 2))
        let unreadable = await ModelStorageReport.assess(
            model: "o/r:Q4", languageOnly: true, location: place, listing: listing, installationLink: newer)
        XCTAssertEqual(unreadable.outcome, .fits(bytes: 4_000))
        // Splash discards a record it would not have written, and chooses its own table.
        let malformed = try installation(
            record("ngram/M-ngram-Q8_0.gguf").replacingOccurrences(of: "\"family\": \"Qwen3.8-27B\", ", with: ""))
        let discarded = await ModelStorageReport.assess(
            model: "o/r:Q4", languageOnly: true, location: place, listing: listing, installationLink: malformed)
        XCTAssertEqual(discarded.outcome, .fits(bytes: 4_000), "a record without its family is not Splash's")
        let missing = await ModelStorageReport.assess(
            model: "o/r:Q4", languageOnly: true, location: place, listing: listing,
            installationLink: cache.appendingPathComponent("no-such-link").path)
        XCTAssertEqual(missing.outcome, .fits(bytes: 4_000))
    }

    /// Splash 1.8.0 may update a weight file from an older commit's copy and fetch
    /// only what changed, so the whole file is an upper bound on what it needs.
    func testAnOlderCachedCopyMakesTheEstimateAnUpperBound() async throws {
        let oldCommit = String(repeating: "a", count: 40), newCommit = String(repeating: "b", count: 40)
        let lfs = String(repeating: "c", count: 64)
        let cache = try makeDirectory()
        func cached(_ repository: String, _ name: String) throws {
            let snapshot = cache.appendingPathComponent("models--\(repository)/snapshots/\(oldCommit)")
            try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: snapshot.appendingPathComponent(name).path, contents: Data())
        }
        try cached("o--r", "M-Q4.gguf")
        try cached("o--d", "model.safetensors")
        let place = ModelCache.Location(path: cache.path, source: .llmenubar)
        let weights = [HubFile(name: "M-Q4.gguf", bytes: 1_000, hash: lfs)]
        let updated = await ModelStorageReport.assess(
            model: "o/r:Q4", languageOnly: true, location: place, listing: weights, resolvedCommit: newCommit)
        XCTAssertTrue(updated.mayReuseCachedCopy)
        let draft = await ModelStorageReport.assessDraft(
            "o/d", location: place,
            listing: [HubFile(name: "config.json", bytes: 1, hash: String(repeating: "d", count: 40)),
                      HubFile(name: "model.safetensors", bytes: 1_000, hash: lfs)],
            resolvedCommit: newCommit)
        XCTAssertTrue(draft.mayReuseCachedCopy, "a draft's weights go through the same updater")
        // Not updatable: no LFS digest, the same commit, a build before 1.8.0, no other copy.
        let noDigest = await ModelStorageReport.assess(
            model: "o/r:Q4", languageOnly: true, location: place,
            listing: [HubFile(name: "M-Q4.gguf", bytes: 1_000)], resolvedCommit: newCommit)
        XCTAssertFalse(noDigest.mayReuseCachedCopy)
        let sameCommit = await ModelStorageReport.assess(
            model: "o/r:Q4", languageOnly: true, location: place, listing: weights, resolvedCommit: oldCommit)
        XCTAssertEqual(sameCommit.outcome, .alreadyDownloaded)
        let older = await ModelStorageReport.assess(
            model: "o/r:Q4", languageOnly: true, location: place, listing: weights,
            resolvedCommit: newCommit, tableRule: .q8First)
        XCTAssertFalse(older.mayReuseCachedCopy)
        let fresh = try makeDirectory()
        let none = await ModelStorageReport.assess(
            model: "o/r:Q4", languageOnly: true, location: .init(path: fresh.path, source: .llmenubar),
            listing: weights, resolvedCommit: newCommit)
        XCTAssertFalse(none.mayReuseCachedCopy)
        XCTAssertFalse(ModelCache.mayUpdateFromAnotherCommit(
            HubFile(name: "README.md", bytes: 1, hash: lfs), of: "o/r", in: cache.path, besides: newCommit),
            "only weight files are updated in place")
    }

    /// `assembly.verify`: a well-formed record, and each linked file with its
    /// recorded size and times.
    func testAnAssemblyVerifiesAsSplashVerifiesIt() throws {
        let directory = try makeDirectory()
        let blob = directory.appendingPathComponent("blob")
        try Data("weights".utf8).write(to: blob)
        let assembly = directory.appendingPathComponent("assembly")
        try FileManager.default.createDirectory(at: assembly.appendingPathComponent("target"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: assembly.appendingPathComponent("target/M.gguf").path, withDestinationPath: blob.path)
        var recorded = stat()
        XCTAssertEqual(stat(blob.path, &recorded), 0)
        func nanoseconds(_ time: timespec) -> Int64 { Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec) }
        func entry(mtime: Int64, ctime: Int64? = nanoseconds(recorded.st_ctimespec)) -> String {
            "{\"path\": \"\(blob.path)\", \"bytes\": \(recorded.st_size), \"mtime_ns\": \(mtime), "
                + (ctime.map { "\"ctime_ns\": \($0), " } ?? "")
                + "\"digest\": \"\(String(repeating: "b", count: 40))\"}"
        }
        func write(_ json: String) throws {
            try Data(json.utf8).write(to: assembly.appendingPathComponent("model.json"))
        }
        func record(mtime: Int64, ctime: Int64? = nanoseconds(recorded.st_ctimespec)) -> String {
            splashRecordJSON(files: "{\"target/M.gguf\": \(entry(mtime: mtime, ctime: ctime))}")
        }
        let mtime = nanoseconds(recorded.st_mtimespec)

        // Splash 1.8.2 and before record a change time beside the modification
        // time, and compare both.
        let before = AssemblyRecords.withChangeTime
        try write(record(mtime: mtime))
        XCTAssertTrue(SplashInstallation.hasVerifiedAssembly(at: assembly.path, records: before))
        try write(record(mtime: mtime).replacingOccurrences(of: "\"family\": \"Qwen3.8-27B\", ", with: ""))
        XCTAssertFalse(SplashInstallation.hasVerifiedAssembly(at: assembly.path, records: before), "Splash discards a record without its family")
        try write(record(mtime: mtime + 1))
        XCTAssertFalse(SplashInstallation.hasVerifiedAssembly(at: assembly.path, records: before), "the file's recorded time differs")
        try write(record(mtime: mtime, ctime: 1))
        XCTAssertFalse(SplashInstallation.hasVerifiedAssembly(at: assembly.path, records: before), "the recorded change time differs")
        try write(record(mtime: mtime, ctime: nil))
        XCTAssertFalse(SplashInstallation.hasVerifiedAssembly(at: assembly.path, records: before), "a record without a change time is no record of Splash 1.8.2's")

        // Splash 1.9.0 records no change time and reads one an earlier release
        // recorded without comparing it.
        let current = AssemblyRecords.withoutChangeTime
        try write(record(mtime: mtime))
        XCTAssertTrue(SplashInstallation.hasVerifiedAssembly(at: assembly.path, records: current))
        try write(record(mtime: mtime).replacingOccurrences(of: "\"family\": \"Qwen3.8-27B\", ", with: ""))
        XCTAssertFalse(SplashInstallation.hasVerifiedAssembly(at: assembly.path, records: current), "Splash discards a record without its family")
        try write(record(mtime: mtime, ctime: nil))
        XCTAssertTrue(SplashInstallation.hasVerifiedAssembly(at: assembly.path, records: current), "a record without a change time")
        try write(record(mtime: mtime + 1, ctime: nil))
        XCTAssertFalse(SplashInstallation.hasVerifiedAssembly(at: assembly.path, records: current), "the modification time still counts")
        try write(record(mtime: mtime, ctime: 1))
        XCTAssertTrue(SplashInstallation.hasVerifiedAssembly(at: assembly.path, records: current), "a recorded change time is not compared")
        try write(record(mtime: mtime, ctime: nil).replacingOccurrences(of: "\"bytes\": ", with: "\"size\": "))
        XCTAssertFalse(SplashInstallation.hasVerifiedAssembly(at: assembly.path, records: current), "an entry of another shape")
    }

    /// An engine of the release the app reads its records by, as the offline
    /// checks hold them to.
    func testTheAssemblyRecordsFollowTheEnginesRelease() {
        func build(_ version: String) -> SplashBuild {
            SplashBuild(identity: .splash(version: version), serveFlags: [])
        }
        for version in ["1.7.8", "1.8.0", "1.8.1", "1.8.2"] {
            XCTAssertEqual(build(version).assemblyRecords, .withChangeTime, version)
        }
        for version in ["1.9.0", "1.9.1", "1.9.1-5-g705ad7ac"] {
            XCTAssertEqual(build(version).assemblyRecords, .withoutChangeTime, version)
        }
        for version in ["1.9.2", "2.0.0", "source checkout"] {
            XCTAssertEqual(build(version).assemblyRecords, .withTowerSources, version)
        }
        XCTAssertEqual(SplashBuild.unknown.assemblyRecords, .withTowerSources, "an engine not inspected follows the newest rule")
    }

    /// `assembly._well_formed` of Splash 1.9.2 takes `tower_sources`, an
    /// integer beside the record of a tower that was refused or is quantized,
    /// and no record of an earlier release has it.
    func testARecordMayCountTheTowerSourcesOfSplash192() throws {
        func isWellFormed(
            _ extra: String, towerFormat: String = "none", records: AssemblyRecords
        ) throws -> Bool {
            let json = splashRecordJSON(files: "{\"target/M.gguf\": \(splashRecordEntry("/x"))}", extra: extra)
                .replacingOccurrences(of: "\"vision_format\": \"none\"", with: "\"vision_format\": \"\(towerFormat)\"")
            let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            return SplashInstallation.isWellFormedRecord(record, records: records)
        }
        let refused = ", \"vision_unavailable\": \"its vision tower: not served\", \"tower_sources\": 2"
        let affine = ", \"tower_sources\": 2"
        // The record of a tower Splash refused, and of one it takes in MLX's affine format.
        XCTAssertTrue(try isWellFormed(refused, records: .withTowerSources))
        XCTAssertTrue(try isWellFormed(affine, towerFormat: "safetensors", records: .withTowerSources))
        XCTAssertTrue(try isWellFormed("", towerFormat: "safetensors", records: .withTowerSources), "most records hold none")
        XCTAssertTrue(
            try isWellFormed(", \"vision_unavailable\": \"its vision tower: not served\"", records: .withTowerSources),
            "a refusal 1.9.1 recorded holds no count")
        // The count belongs to a tower that is there or was refused.
        XCTAssertFalse(try isWellFormed(affine, records: .withTowerSources), "a count with nothing to count")
        XCTAssertFalse(try isWellFormed(", \"tower_sources\": 2.5", towerFormat: "gguf", records: .withTowerSources))
        XCTAssertFalse(try isWellFormed(", \"tower_sources\": \"2\"", towerFormat: "gguf", records: .withTowerSources))
        XCTAssertFalse(try isWellFormed(", \"tower_sources\": true", towerFormat: "gguf", records: .withTowerSources))
        XCTAssertFalse(try isWellFormed(", \"tower_sources\": null", towerFormat: "gguf", records: .withTowerSources))
        // An earlier release has no such key and discards a record that holds it.
        for records in [AssemblyRecords.withChangeTime, .withoutChangeTime] {
            XCTAssertFalse(try isWellFormed(refused, records: records), "\(records)")
            XCTAssertFalse(try isWellFormed(affine, towerFormat: "safetensors", records: records), "\(records)")
        }
        XCTAssertTrue(try isWellFormed(", \"vision_unavailable\": \"its vision tower: not served\"", records: .withoutChangeTime))
    }

    /// `assembly._well_formed` of Splash 1.9.3 takes the options its record says
    /// the app offers by, `quantizable_weights` and `reasoning`, as it has since
    /// 1.7.4; 1.9.3 records the `off` of the model's efforts in `reasoning` too,
    /// and writes a record of 1.9.2's, which lacks it, again at the first start
    /// (`upstream._lacks_options`). A record with or without `off` is an
    /// installation to every release, so the offline checks take both.
    func testARecordMayHoldTheOptionsAndTheOffOfSplash193() throws {
        func isWellFormed(_ extra: String, records: AssemblyRecords) throws -> Bool {
            let json = splashRecordJSON(files: "{\"target/M.gguf\": \(splashRecordEntry("/x"))}", extra: extra)
            let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            return SplashInstallation.isWellFormedRecord(record, records: records)
        }
        let efforts = "\"thinks\": true, \"efforts\": [\"low\", \"high\", \"max\"], \"default\": \"high\""
        let from193 = ", \"quantizable_weights\": false, \"reasoning\": {\(efforts), \"off\": false}"
        let from192 = ", \"quantizable_weights\": false, \"reasoning\": {\(efforts)}"
        for records in [AssemblyRecords.withChangeTime, .withoutChangeTime, .withTowerSources] {
            XCTAssertTrue(try isWellFormed(from193, records: records), "\(records)")
            XCTAssertTrue(try isWellFormed(from192, records: records), "\(records)")
            XCTAssertTrue(try isWellFormed(", \"quantizable_weights\": null, \"reasoning\": null", records: records), "\(records)")
            XCTAssertTrue(try isWellFormed("", records: records), "a record of before 1.7.4 holds neither")
            XCTAssertFalse(try isWellFormed(", \"reasoning\": [\"low\"]", records: records), "\(records)")
            XCTAssertFalse(try isWellFormed(", \"quantizable_weights\": 1", records: records), "\(records)")
            XCTAssertFalse(try isWellFormed(", \"options\": {}", records: records), "a key no release writes")
        }
    }

    /// An assembly whose reasoning has no `off` is one Splash 1.9.2 wrote and 1.9.3 serves as installed, by
    /// the same check, and the other way round.
    func testAnAssemblyWithOrWithoutTheOffOfItsReasoningVerifiesForEveryRelease() throws {
        let directory = try makeDirectory()
        let blob = directory.appendingPathComponent("blob")
        try Data("weights".utf8).write(to: blob)
        let assembly = directory.appendingPathComponent("assembly")
        try FileManager.default.createDirectory(at: assembly.appendingPathComponent("target"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: assembly.appendingPathComponent("target/M.gguf").path, withDestinationPath: blob.path)
        var recorded = stat()
        XCTAssertEqual(stat(blob.path, &recorded), 0)
        let mtime = Int64(recorded.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(recorded.st_mtimespec.tv_nsec)
        let entry = "{\"path\": \"\(blob.path)\", \"bytes\": \(recorded.st_size), \"mtime_ns\": \(mtime), "
            + "\"digest\": \"\(String(repeating: "b", count: 40))\"}"
        let efforts = "\"thinks\": true, \"efforts\": [\"low\", \"high\"], \"default\": \"high\""
        for reasoning in ["{\(efforts)}", "{\(efforts), \"off\": false}"] {
            let json = splashRecordJSON(
                files: "{\"target/M.gguf\": \(entry)}",
                extra: ", \"quantizable_weights\": true, \"reasoning\": \(reasoning)")
            try Data(json.utf8).write(to: assembly.appendingPathComponent("model.json"))
            for records in [AssemblyRecords.withoutChangeTime, .withTowerSources] {
                XCTAssertTrue(SplashInstallation.hasVerifiedAssembly(at: assembly.path, records: records), "\(records) \(reasoning)")
            }
        }
    }

    /// An assembly with `tower_sources` verifies for Splash 1.9.2 and not for 1.9.1.
    func testAnAssemblyWithTowerSourcesVerifiesOnlyForSplash192() throws {
        let directory = try makeDirectory()
        let blob = directory.appendingPathComponent("blob")
        try Data("weights".utf8).write(to: blob)
        let assembly = directory.appendingPathComponent("assembly")
        try FileManager.default.createDirectory(at: assembly.appendingPathComponent("target"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: assembly.appendingPathComponent("target/M.gguf").path, withDestinationPath: blob.path)
        var recorded = stat()
        XCTAssertEqual(stat(blob.path, &recorded), 0)
        let mtime = Int64(recorded.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(recorded.st_mtimespec.tv_nsec)
        let entry = "{\"path\": \"\(blob.path)\", \"bytes\": \(recorded.st_size), \"mtime_ns\": \(mtime), "
            + "\"digest\": \"\(String(repeating: "b", count: 40))\"}"
        let json = splashRecordJSON(
            files: "{\"target/M.gguf\": \(entry)}",
            extra: ", \"vision_unavailable\": \"its vision tower: not served\", \"tower_sources\": 2")
        try Data(json.utf8).write(to: assembly.appendingPathComponent("model.json"))
        XCTAssertTrue(SplashInstallation.hasVerifiedAssembly(at: assembly.path, records: .withTowerSources))
        XCTAssertFalse(SplashInstallation.hasVerifiedAssembly(at: assembly.path, records: .withoutChangeTime), "1.9.1 discards it")
        XCTAssertFalse(SplashInstallation.hasVerifiedAssembly(at: assembly.path, records: .withChangeTime), "1.8.2 discards it")
    }

    func testSplash178KeepsNoTableAndAsksForTheQ8OneWhereBothAreListed() async throws {
        let cache = try makeDirectory()
        let place = ModelCache.Location(path: cache.path, source: .llmenubar)
        let listing = [
            HubFile(name: "M-Q4-00001-of-00002.gguf", bytes: 1_000),
            HubFile(name: "ngram/M-ngram-BF16.gguf", bytes: 4_000),
            HubFile(name: "ngram/M-ngram-Q8_0.gguf", bytes: 2_000),
        ]
        let q8 = await ModelStorageReport.assess(
            model: "o/r:Q4", languageOnly: true, location: place, listing: listing, tableRule: .q8First)
        XCTAssertEqual(q8.outcome, .fits(bytes: 3_000), "the part and the Q8_0 table")
        let bf16 = await ModelStorageReport.assess(
            model: "o/r:Q4", languageOnly: true, location: place, listing: listing, tableRule: .bf16First)
        XCTAssertEqual(bf16.outcome, .fits(bytes: 5_000), "the part and the BF16 table")
    }

    func testTheTableAnInstallationKeepsIsReadFromItsRecord() throws {
        let link = try makeDirectory()
        let tables = ["ngram/M-ngram-BF16.gguf", "ngram/M-ngram-Q8_0.gguf"]
        func write(_ files: String) throws {
            try Data(splashRecordJSON(files: files).utf8).write(to: link.appendingPathComponent("model.json"))
        }
        let cache = "/Users/x/.cache/huggingface/hub/models--o--r/snapshots/abc"
        try write("""
        {"target/M-ngram-BF16.gguf": \(splashRecordEntry("\(cache)/ngram/M-ngram-BF16.gguf"))}
        """)
        XCTAssertEqual(SplashInstallation.keptTable(at: link.path, among: tables, records: .withChangeTime), "ngram/M-ngram-BF16.gguf")
        // A file of the draft is not the target's table, and a path outside a snapshot has none.
        try write("""
        {"draft/M-ngram-BF16.gguf": \(splashRecordEntry("\(cache)/ngram/M-ngram-BF16.gguf"))}
        """)
        XCTAssertNil(SplashInstallation.keptTable(at: link.path, among: tables, records: .withChangeTime))
        try write("""
        {"target/M-ngram-BF16.gguf": \(splashRecordEntry("/models/ngram/M-ngram-BF16.gguf"))}
        """)
        XCTAssertNil(SplashInstallation.keptTable(at: link.path, among: tables, records: .withChangeTime))
        // A file straight in the snapshot is no table of the ngram folder.
        try write("""
        {"target/M-ngram-BF16.gguf": \(splashRecordEntry("\(cache)/M-ngram-BF16.gguf"))}
        """)
        XCTAssertNil(SplashInstallation.keptTable(at: link.path, among: tables, records: .withChangeTime))
        XCTAssertNil(SplashInstallation.keptTable(at: link.path, among: [], records: .withChangeTime))
        // Splash 1.8.2 discards a record that holds no change time, and keeps
        // nothing of it; Splash 1.9.0 keeps the table of one.
        try write("""
        {"target/M-ngram-BF16.gguf": {"path": "\(cache)/ngram/M-ngram-BF16.gguf", "bytes": 1, "mtime_ns": 1, "digest": "\(String(repeating: "b", count: 40))"}}
        """)
        XCTAssertNil(SplashInstallation.keptTable(at: link.path, among: tables, records: .withChangeTime))
        XCTAssertEqual(
            SplashInstallation.keptTable(at: link.path, among: tables, records: .withoutChangeTime), "ngram/M-ngram-BF16.gguf")
        // A record Splash would discard keeps nothing: here its version is a boolean.
        try Data(splashRecordJSON(files: """
        {"target/M-ngram-BF16.gguf": \(splashRecordEntry("\(cache)/ngram/M-ngram-BF16.gguf"))}
        """).replacingOccurrences(of: "\"version\": 1", with: "\"version\": true").utf8)
            .write(to: link.appendingPathComponent("model.json"))
        XCTAssertNil(SplashInstallation.keptTable(at: link.path, among: tables, records: .withChangeTime))
    }

    func testOutcomeLeavesSlackAndTreatsAnUnmountedVolumeAsNoVerdict() {
        XCTAssertEqual(ModelStorageReport.outcome(neededBytes: 100, freeBytes: 100), .wontFit(bytes: 100))
        XCTAssertEqual(
            ModelStorageReport.outcome(neededBytes: 100, freeBytes: 100 + ModelStorageReport.slackBytes),
            .fits(bytes: 100)
        )
        XCTAssertEqual(ModelStorageReport.outcome(neededBytes: 100, freeBytes: nil), .unknown,
                       "an unmounted volume cannot be said to fit anything")
    }
}

// MARK: - The setting in a launch

final class ModelCacheSettingTests: XCTestCase {
    private func hubConfig(cache: String = "") -> ServerConfiguration.Config {
        var config = ServerConfiguration.Config()
        config.huggingFaceModel = "o/r:Q4"
        config.modelCacheDirectory = cache
        return config
    }

    func testTheChosenFolderIsPassedAsTheCacheVariable() {
        let environment = SplashCommand.launchEnvironment(
            configuration: hubConfig(cache: "/Volumes/Models/hf"),
            inheriting: ["HF_HUB_CACHE": "/old", "PATH": "/usr/bin"]
        )
        XCTAssertEqual(environment["HF_HUB_CACHE"], "/Volumes/Models/hf")
        XCTAssertEqual(environment["PATH"], "/usr/bin")
    }

    func testTheChosenFolderBeatsTheEnvironmentSetting() {
        var config = hubConfig(cache: "/chosen")
        config.environment = "HF_HUB_CACHE=/typed"
        let environment = SplashCommand.launchEnvironment(configuration: config, inheriting: [:])
        XCTAssertEqual(environment["HF_HUB_CACHE"], "/chosen")
    }

    func testNothingIsAddedWithoutAChosenFolder() {
        let environment = SplashCommand.launchEnvironment(
            configuration: hubConfig(), inheriting: ["HF_HOME": "/process/home"]
        )
        XCTAssertNil(environment["HF_HUB_CACHE"])
        XCTAssertEqual(environment["HF_HOME"], "/process/home", "an inherited value stays")
    }

    func testNothingIsPassedForLocalFiles() {
        var config = hubConfig(cache: "/chosen")
        config.modelSource = .local
        let environment = SplashCommand.launchEnvironment(configuration: config, inheriting: [:])
        XCTAssertNil(environment["HF_HUB_CACHE"])
    }

    func testRestoringDefaultsKeepsTheLocation() {
        var config = hubConfig(cache: "/Volumes/Models/hf")
        config.maxMemory = "28G"
        let restored = config.restoringDefaults()
        XCTAssertEqual(restored.modelCacheDirectory, "/Volumes/Models/hf")
        XCTAssertEqual(restored.maxMemory, "")
    }

    func testTheFolderIsCheckedOnlyForHubModels() throws {
        var config = hubConfig(cache: "relative/folder")
        config.splashPath = TestHost.splashPath
        XCTAssertNotNil(config.validationErrors(process: [:])[.modelCacheDirectory])
        XCTAssertEqual(SettingsPane.containing(.modelCacheDirectory), .model)

        config.modelCacheDirectory = "/Volumes/llmenubar-not-mounted-\(UUID().uuidString)/hf"
        XCTAssertEqual(config.validationErrors(process: [:])[.modelCacheDirectory], "That folder's disk is not connected.")
        // Working offline, by the switch or by HF_HUB_OFFLINE, an installed model
        // starts without the cache.
        var offlineByEnvironment = config
        offlineByEnvironment.environment = "HF_HUB_OFFLINE=1"
        XCTAssertNil(offlineByEnvironment.validationErrors()[.modelCacheDirectory])
        offlineByEnvironment.environment = "HF_HUB_OFFLINE=0"
        XCTAssertEqual(
            offlineByEnvironment.validationErrors()[.modelCacheDirectory], "That folder's disk is not connected.")

        // The variable the app inherited counts, and a caller's environment is the one read.
        XCTAssertNil(config.validationErrors(process: ["HF_HUB_OFFLINE": "1"])[.modelCacheDirectory])
        XCTAssertEqual(
            config.validationErrors(process: [:])[.modelCacheDirectory], "That folder's disk is not connected.")

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-file-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: file.path, contents: Data())
        defer { try? FileManager.default.removeItem(at: file) }
        config.modelCacheDirectory = file.path
        XCTAssertEqual(config.validationErrors(process: [:])[.modelCacheDirectory], "Choose a folder, not a file.")

        config.modelCacheDirectory = FileManager.default.temporaryDirectory.path + "/llmenubar-new-\(UUID().uuidString)"
        XCTAssertNil(config.validationErrors(process: [:])[.modelCacheDirectory], "a folder not made yet is fine")

        config.modelSource = .local
        config.modelCacheDirectory = "relative/folder"
        XCTAssertNil(config.validationErrors(process: [:])[.modelCacheDirectory], "files on this Mac have no cache")
    }

    func testSetupStoresTheChosenFolder() throws {
        let name = "llmenubar-config-tests-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: name) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let configuration = ServerConfiguration(defaults: defaults)
        configuration.completeInitialSetup(
            splashPath: TestHost.splashPath,
            model: .huggingFace("o/r:Q4"),
            modelCacheDirectory: "/Volumes/Models/hf"
        )
        XCTAssertEqual(ServerConfiguration(defaults: defaults).snapshot().modelCacheDirectory, "/Volumes/Models/hf")
    }

    /// The Hub can leave a size out. It is unknown, not zero bytes that always fit.
    func testAFileWithNoSizeGivesNoVerdict() async {
        let files = [HubFile(name: "m-Q4.gguf", bytes: nil)]
        let report = await ModelStorageReport.assess(
            model: "o/r:Q4", languageOnly: true,
            location: .init(path: NSTemporaryDirectory() + "llmenubar-no-size-\(UUID().uuidString)", source: .llmenubar),
            listing: files
        )
        XCTAssertEqual(report.outcome, .unknown)
    }

    func testDecodingKeepsAMissingSizeMissing() {
        let json = Data(#"{"siblings":[{"rfilename":"a.gguf"},{"rfilename":"b.gguf","size":7}]}"#.utf8)
        XCTAssertEqual(HubModelFiles.decode(json), [HubFile(name: "a.gguf", bytes: nil), HubFile(name: "b.gguf", bytes: 7)])
    }

    func testByteSumsNearInt64MaxClampInsteadOfTrapping() async {
        XCTAssertEqual(ModelStorageReport.clampedSum([Int64.max - 10, 100]), Int64.max)
        XCTAssertEqual(ModelStorageReport.clampedSum([Int64.max, Int64.max]), Int64.max)
        XCTAssertEqual(
            ModelStorageReport.outcome(neededBytes: Int64.max - 10, freeBytes: Int64.max),
            .wontFit(bytes: Int64.max - 10),
            "no room for slack when neededBytes + slackBytes overflows"
        )
        let files = [
            HubFile(name: "m-Q4-00001-of-00002.gguf", bytes: Int64.max - 10),
            HubFile(name: "m-Q4-00002-of-00002.gguf", bytes: 100),
        ]
        let report = await ModelStorageReport.assess(
            model: "o/r:Q4", languageOnly: true,
            location: .init(path: NSTemporaryDirectory() + "llmenubar-overflow-\(UUID().uuidString)", source: .llmenubar),
            listing: files
        )
        XCTAssertEqual(report.outcome, .wontFit(bytes: Int64.max))
    }

    func testFreeSpaceIsNeverMoreThanTheVolumeReportsAsPlainlyAvailable() throws {
        // The volume's free space moves while the suite runs, so read it before
        // and after and compare with the larger reading.
        func plainlyAvailable() throws -> Int64 {
            let plain = try URL(fileURLWithPath: NSTemporaryDirectory())
                .resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
            return Int64(try XCTUnwrap(plain))
        }
        let before = try plainlyAvailable()
        let free = try XCTUnwrap(ModelCache.freeBytes(at: NSTemporaryDirectory()))
        let after = try plainlyAvailable()
        XCTAssertLessThanOrEqual(free, max(before, after))
    }
}

extension ModelCacheTests {
    private func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// A Mac with an external disk, UUID A, that was `/Volumes/aa` when its
    /// models were installed and is `/Volumes/aa 1` now, and a disk B.
    private var renamedDisk: SplashInstallation.PinOwnerProbe {
        SplashInstallation.PinOwnerProbe(
            volume: { path in
                if path.hasPrefix("/Volumes/aa 1") { return "A" }
                if path.hasPrefix("/Volumes/bb") { return "B" }
                return "INTERNAL"
            },
            disks: { ["/Volumes/Macintosh HD", "/Volumes/aa 1", "/Volumes/bb"] },
            records: {
                [
                    (owner: "installed-as-aa", link: "/Volumes/aa/models/o/m-GGUF:Q4", volume: "A"),
                    (owner: "installed-on-bb", link: "/Volumes/bb/models/o/m-GGUF:Q4", volume: "B"),
                    (owner: "another-model", link: "/Volumes/aa/models/x/y", volume: "A"),
                    (owner: "installed-as-aa-too", link: "/Volumes/aa//models/o/m-GGUF:Q4", volume: "A"),
                ]
            }
        )
    }

    /// Splash 1.9.2 (`hub.pin_owners`) also takes the pins that a disk's earlier
    /// names recorded, found by its volume's UUID; an earlier release does not.
    func testSplash192FindsThePinsOfADisksEarlierName() {
        let link = "/Volumes/aa 1/models/o/m-GGUF:Q4"
        let own = sha256(link)
        XCTAssertEqual(
            SplashInstallation.pinOwners(for: link, records: .withTowerSources, probe: renamedDisk),
            [own, "installed-as-aa", "installed-as-aa-too"],
            "the link as it is named now, and the owners that recorded it under the disk's other name")
        XCTAssertEqual(
            SplashInstallation.pinOwners(for: link, records: .withoutChangeTime, probe: renamedDisk), [own], "Splash 1.9.1")
        XCTAssertEqual(
            SplashInstallation.pinOwners(for: link, records: .withChangeTime, probe: renamedDisk), [own], "Splash 1.8.2")
        // The disk under the name it had: its own record is the link's own owner.
        let installed = [(owner: own, link: link, volume: "A")]
        let unchanged = SplashInstallation.PinOwnerProbe(
            volume: renamedDisk.volume, disks: renamedDisk.disks, records: { installed })
        XCTAssertEqual(SplashInstallation.pinOwners(for: link, records: .withTowerSources, probe: unchanged), [own])
        // A disk that is not mounted names no earlier link.
        let away = SplashInstallation.PinOwnerProbe(volume: renamedDisk.volume, disks: { [] }, records: renamedDisk.records)
        XCTAssertEqual(SplashInstallation.pinOwners(for: link, records: .withTowerSources, probe: away), [own])
        // A link outside /Volumes has no disk to rename.
        let inside = "/private/tmp/m/unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"
        XCTAssertEqual(
            SplashInstallation.pinOwners(for: inside, records: .withTowerSources, probe: renamedDisk),
            ["8107f12e15d5e23ea90c231bf93e3626b2db22e6f05f4918e2594671c367675d"],
            "the owner of Splash 1.7.8's vectors")
    }

    func testAPathOnAnotherDiskIsFoundByItsVolumeLikeSplashFindsIt() {
        let probe = renamedDisk
        XCTAssertEqual(
            SplashInstallation.onVolume("/Volumes/aa/models/o", "A", probe: probe), "/Volumes/aa 1/models/o")
        XCTAssertEqual(
            SplashInstallation.onVolume("/Volumes/aa 1/models/o", "A", probe: probe), "/Volumes/aa 1/models/o",
            "the disk keeps the name")
        XCTAssertNil(SplashInstallation.onVolume("/Volumes/cc/models/o", "C", probe: probe), "a disk that is away")
        XCTAssertEqual(
            SplashInstallation.onVolume("/Users/x/models", "A", probe: probe), "/Users/x/models",
            "a path outside /Volumes stays")
    }

    /// `assembly.relink`: a selection an earlier release linked by the models
    /// folder's absolute path is linked again, by a relative one, when that
    /// folder was renamed. 1.9.2 does it at the start of a start.
    func testARenamedModelsFolderIsFoundThroughItsResolvedAssembly() throws {
        let directory = try makeDirectory()
        let blob = directory.appendingPathComponent("blob")
        try Data("weights".utf8).write(to: blob)
        let models = directory.appendingPathComponent("models-renamed")
        let digest = String(repeating: "c", count: 64)
        let assembly = models.appendingPathComponent(".resolved/\(digest)")
        let selections = models.appendingPathComponent(".selections")
        try FileManager.default.createDirectory(at: assembly.appendingPathComponent("target"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: selections, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: assembly.appendingPathComponent("target/M.gguf").path, withDestinationPath: blob.path)
        var recorded = stat()
        XCTAssertEqual(stat(blob.path, &recorded), 0)
        let mtime = Int64(recorded.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(recorded.st_mtimespec.tv_nsec)
        let entry = "{\"path\": \"\(blob.path)\", \"bytes\": \(recorded.st_size), \"mtime_ns\": \(mtime), "
            + "\"digest\": \"\(String(repeating: "b", count: 40))\"}"
        try Data(splashRecordJSON(files: "{\"target/M.gguf\": \(entry)}").utf8)
            .write(to: assembly.appendingPathComponent("model.json"))

        // Linked by the name the folder had.
        let link = selections.appendingPathComponent(String(repeating: "d", count: 64))
        try FileManager.default.createSymbolicLink(
            atPath: link.path, withDestinationPath: directory.path + "/models/.resolved/\(digest)")
        XCTAssertEqual(SplashInstallation.assemblyFolder(of: link.path, records: .withTowerSources), assembly.path)
        XCTAssertTrue(SplashInstallation.hasVerifiedAssembly(at: link.path, records: .withTowerSources))
        XCTAssertFalse(
            SplashInstallation.hasVerifiedAssembly(at: link.path, records: .withoutChangeTime),
            "1.9.1 does not link again")
        XCTAssertEqual(SplashInstallation.assemblyFolder(of: link.path, records: .withoutChangeTime), link.path)

        // Linked by a path from its own folder, or to a folder that is not there.
        let relative = selections.appendingPathComponent(String(repeating: "e", count: 64))
        try FileManager.default.createSymbolicLink(atPath: relative.path, withDestinationPath: "../.resolved/\(digest)")
        XCTAssertEqual(SplashInstallation.assemblyFolder(of: relative.path, records: .withTowerSources), relative.path)
        XCTAssertTrue(SplashInstallation.hasVerifiedAssembly(at: relative.path, records: .withTowerSources))
        let gone = selections.appendingPathComponent(String(repeating: "f", count: 64))
        try FileManager.default.createSymbolicLink(atPath: gone.path, withDestinationPath: "/nowhere/.resolved/\(String(repeating: "9", count: 64))")
        XCTAssertEqual(SplashInstallation.assemblyFolder(of: gone.path, records: .withTowerSources), gone.path)
        XCTAssertFalse(SplashInstallation.hasVerifiedAssembly(at: gone.path, records: .withTowerSources))
    }

    func testTheSystemProbeEndsItsSearchForAVolumeOnAPathWithoutAParent() throws {
        let probe = SplashInstallation.PinOwnerProbe.system()
        XCTAssertNil(probe.volume(""))
        XCTAssertNil(probe.volume("no/such/folder"))
        let directory = try makeDirectory()
        XCTAssertEqual(
            probe.volume(directory.appendingPathComponent("not/yet/here").path), probe.volume(directory.path),
            "the nearest folder that is there")
        XCTAssertNotNil(probe.volume(directory.path))
    }

    func testRecordedSourceCommitsMatchesRepositoryCaseInsensitivelyForSplash192() throws {
        let installation = try makeDirectory()
        let targetCommit = String(repeating: "a", count: 40)
        let draftCommit = "0123456789abcdef0123456789abcdef01234567"
        let json = """
        {"version": 1, "model": "unsloth/Qwen4-35B-A3B-GGUF:Q4", "family": "Qwen4-35B-A3B", "target_format": "gguf",
         "vision_format": "none", "metadata": "\(String(repeating: "c", count: 64))",
         "sources": {"target": {"repo": "unsloth/Qwen4-35B-A3B-GGUF", "revision": "\(targetCommit)"},
                     "draft": {"repo": "incoai/Qwen4-35B-A3B-DFlash2", "revision": "\(draftCommit)"}},
         "files": {}}
        """
        try Data(json.utf8).write(to: installation.appendingPathComponent("model.json"))

        for records in [AssemblyRecords.withTowerSources, .withoutChangeTime, .withChangeTime] {
            XCTAssertEqual(
                SplashInstallation.recordedSourceCommits(
                    of: "unsloth/Qwen4-35B-A3B-GGUF", at: installation.path, records: records),
                [targetCommit], "\(records)")
            XCTAssertEqual(
                SplashInstallation.recordedSourceCommits(
                    of: "incoai/Qwen4-35B-A3B-DFlash2", at: installation.path, records: records),
                [draftCommit], "\(records)")
        }
        XCTAssertEqual(
            SplashInstallation.recordedSourceCommits(
                of: "Unsloth/Qwen4-35B-A3B-GGUF", at: installation.path, records: .withTowerSources),
            [targetCommit])
        XCTAssertEqual(
            SplashInstallation.recordedSourceCommits(
                of: "INCOAI/qwen4-35b-a3b-dflash2", at: installation.path, records: .withTowerSources),
            [draftCommit])
        for records in [AssemblyRecords.withoutChangeTime, .withChangeTime] {
            XCTAssertEqual(
                SplashInstallation.recordedSourceCommits(
                    of: "Unsloth/Qwen4-35B-A3B-GGUF", at: installation.path, records: records),
                [], "\(records)")
            XCTAssertEqual(
                SplashInstallation.recordedSourceCommits(
                    of: "INCOAI/qwen4-35b-a3b-dflash2", at: installation.path, records: records),
                [], "\(records)")
        }

        let cache = try makeDirectory()
        let snapshot = cache.appendingPathComponent("models--unsloth--Qwen4-35B-A3B-GGUF/snapshots/\(targetCommit)")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data().write(to: snapshot.appendingPathComponent("Qwen4-35B-A3B-Q4.gguf"))

        for records in [AssemblyRecords.withTowerSources, .withoutChangeTime, .withChangeTime] {
            XCTAssertTrue(
                ModelCache.holdsModel(
                    "unsloth/Qwen4-35B-A3B-GGUF:Q4", languageOnly: true, installationLink: installation.path,
                    records: records, in: cache.path),
                "\(records)")
        }
        XCTAssertTrue(
            ModelCache.holdsModel(
                "Unsloth/Qwen4-35B-A3B-GGUF:Q4", languageOnly: true, installationLink: installation.path,
                records: .withTowerSources, in: cache.path))
        for records in [AssemblyRecords.withoutChangeTime, .withChangeTime] {
            XCTAssertFalse(
                ModelCache.holdsModel(
                    "Unsloth/Qwen4-35B-A3B-GGUF:Q4", languageOnly: true, installationLink: installation.path,
                    records: records, in: cache.path),
                "\(records)")
        }
    }

    func testTheKernelNamesAPathAsItIs() throws {
        let directory = try makeDirectory()
        let resolved = SplashInstallation.resolvePath(directory.path)
        XCTAssertEqual(SplashInstallation.kernelPath(of: resolved), resolved)
        XCTAssertEqual(
            SplashInstallation.kernelPath(of: resolved + "/not/there"), resolved + "/not/there",
            "the folders that are not there follow the nearest one that is")
    }

    /// Splash 1.8.1 records a third source, `tokenizer`, for a Qwen4 checkpoint
    /// that keeps only a tiktoken tokenizer (`assembly._well_formed`).
    func testARecordMayNameATokenizerSourceBesideTargetAndDraft() throws {
        let target = "\"target\": {\"repo\": \"o/r\", \"revision\": null}"
        let draft = "\"draft\": {\"repo\": \"o/d\", \"revision\": null}"
        let release = "{\"repo\": \"Qwen/Qwen4-35B-A3B\", \"revision\": \"\(String(repeating: "c", count: 40))\"}"
        func isWellFormed(sources: String) throws -> Bool {
            let json = splashRecordJSON(files: "{\"target/M.gguf\": \(splashRecordEntry("/x"))}")
            let original = "\"sources\": {\(target), \(draft)}"
            XCTAssertTrue(json.contains(original), "the fixture's sources")
            let replaced = json.replacingOccurrences(of: original, with: "\"sources\": {\(sources)}")
            let record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(replaced.utf8)) as? [String: Any])
            return SplashInstallation.isWellFormedRecord(record, records: .withChangeTime)
        }
        XCTAssertTrue(try isWellFormed(sources: "\(target), \(draft)"))
        XCTAssertTrue(try isWellFormed(sources: "\(target), \(draft), \"tokenizer\": \(release)"))
        XCTAssertFalse(try isWellFormed(sources: "\(target), \"tokenizer\": \(release)"), "the draft is required")
        XCTAssertFalse(try isWellFormed(sources: "\(target), \(draft), \"other\": \(release)"), "no other source")
        XCTAssertFalse(
            try isWellFormed(sources: "\(target), \(draft), \"tokenizer\": {\"repo\": \"o/x\"}"),
            "a source holds its repo and revision"
        )
    }
}

/// A `model.json` of the shape Splash 1.8.0 builds (`assembly._well_formed`):
/// `files` is the JSON of its entries, `extra` more top-level keys.
/// A GGUF version 3 header of `architecture` with one tensor of each of
/// `tensorTypes`, which is all the app reads of a file.
/// A `clip` header is a Qwen projector unless `projectorType` says otherwise.
func ggufV3Header(
    architecture: String, tensorTypes: [UInt32] = [], projectorType: String? = "qwen3vl_merger",
    projectorTypeKey: String = "clip.projector_type"
) -> Data {
    let type = architecture == "clip" ? projectorType : nil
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
    appendUInt64(UInt64(tensorTypes.count))
    appendUInt64(type == nil ? 3 : 4) // metadata kv count

    // Leading scalar + string-array keys exercise skipping before general.architecture.
    appendString("general.file_type")
    appendUInt32(4) // uint32
    appendUInt32(15)

    appendString("tokenizer.ggml.tokens")
    appendUInt32(9) // array
    appendUInt32(8) // string elements
    appendUInt64(2)
    appendString("a")
    appendString("b")

    appendString("general.architecture")
    appendUInt32(8) // string
    appendString(architecture)

    if let type {
        appendString(projectorTypeKey)
        appendUInt32(8) // string
        appendString(type)
    }

    for (index, typeID) in tensorTypes.enumerated() {
        appendString("t\(index)")
        appendUInt32(1) // n_dims
        appendUInt64(16) // dim[0]
        appendUInt32(typeID)
        appendUInt64(0) // offset
    }
    return data
}

func splashRecordJSON(files: String, version: Int = 1, extra: String = "") -> String {
    let digest = String(repeating: "a", count: 64)
    return """
    {"version": \(version), "model": "o/r:Q4", "family": "Qwen3.8-27B", "target_format": "gguf",
     "vision_format": "none", "metadata": "\(digest)"\(extra),
     "sources": {"target": {"repo": "o/r", "revision": null}, "draft": {"repo": "o/d", "revision": null}},
     "files": \(files)}
    """
}

/// One entry of a record's `files`.
func splashRecordEntry(_ path: String) -> String {
    "{\"path\": \"\(path)\", \"bytes\": 1, \"mtime_ns\": 1, \"ctime_ns\": 1, \"digest\": \"\(String(repeating: "b", count: 40))\"}"
}
