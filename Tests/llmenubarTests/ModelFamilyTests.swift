// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import XCTest
@testable import llmenubar

final class ModelFamilyTests: XCTestCase {
    func testEveryVariantOfAHubRepositoryIsOneFamily() {
        XCTAssertEqual(
            ModelFamily.key(huggingFaceModel: "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M"),
            "unsloth/qwen3.8-27b-gguf"
        )
        XCTAssertEqual(
            ModelFamily.key(huggingFaceModel: "unsloth/Qwen3.8-27B-GGUF:UD-IQ3_XXS"),
            ModelFamily.key(huggingFaceModel: " Unsloth/Qwen3.8-27B-GGUF ")
        )
        XCTAssertNotEqual(
            ModelFamily.key(huggingFaceModel: "unsloth/Qwen3.8-27B-GGUF"),
            ModelFamily.key(huggingFaceModel: "unsloth/Qwen3.8-Flash-Next-GGUF")
        )
    }

    func testAHubNameStillBeingTypedHasNoFamily() {
        XCTAssertNil(ModelFamily.key(huggingFaceModel: ""))
        XCTAssertNil(ModelFamily.key(huggingFaceModel: "unsloth"))
        XCTAssertNil(ModelFamily.key(huggingFaceModel: "unsloth/"))
    }

    func testLocalFilesLoseTheirShardQuantizationAndExtension() {
        let key = ModelFamily.key(localPath:)
        XCTAssertEqual(key("/m/Qwen3.8-27B-UD-Q4_K_M.gguf"), "qwen3.8-27b")
        XCTAssertEqual(key("/m/Qwen3.8-27B-Q8_0.gguf"), "qwen3.8-27b")
        XCTAssertEqual(key("/m/Qwen3.8-27B-UD-IQ3_XXS.gguf"), "qwen3.8-27b")
        XCTAssertEqual(key("/m/Qwen3.8-Flash-Next-UD-Q4_K_XL-00001-of-00004.gguf"), "qwen3.8-flash-next")
        XCTAssertEqual(key("/m/Qwen3.8-Flash-Next-BF16.gguf"), "qwen3.8-flash-next")
        XCTAssertEqual(key("~/mlx/Qwen3.8-27B-4bit"), "qwen3.8-27b", "an MLX bit width")
        XCTAssertEqual(key("~/mlx/Qwen3.8-27B-8bit"), "qwen3.8-27b")
        XCTAssertEqual(key("~/gguf/Qwen3.8-27B-GGUF"), "qwen3.8-27b", "a folder of the model")
        XCTAssertEqual(key("/m/Qwen3.8-27B-GGUF/Qwen3.8-27B-UD-Q4_K_M.gguf"), "qwen3.8-27b", "a file and its folder agree")
    }

    func testDifferentModelsAreDifferentFamilies() {
        XCTAssertNotEqual(
            ModelFamily.key(localPath: "/m/Qwen3.8-27B-UD-Q4_K_M.gguf"),
            ModelFamily.key(localPath: "/m/Qwen3.8-Flash-Next-UD-Q4_K_XL.gguf")
        )
        XCTAssertEqual(ModelFamily.key(localPath: "/m/Qwen3.8-27B.gguf"), "qwen3.8-27b", "27B is a size, not a quantization")
        XCTAssertNil(ModelFamily.key(localPath: ""))
        XCTAssertNil(ModelFamily.key(localPath: "/m/.gguf"))
    }

    func testTheKeyFollowsTheModelSource() {
        var config = ServerConfiguration.Config()
        config.huggingFaceModel = "a/b:Q4"
        config.modelPath = "/m/Local-Model-Q4_K_M.gguf"
        XCTAssertEqual(ModelFamily.key(of: config), "a/b")
        config.modelSource = .local
        XCTAssertEqual(ModelFamily.key(of: config), "local-model")
    }

    // MARK: Memory

    private func local(_ model: String, projector: String = "", draft: String = "") -> ServerConfiguration.Config {
        var config = ServerConfiguration.Config()
        config.modelSource = .local
        config.modelPath = model
        config.visionProjectorPath = projector
        config.draftModel = draft
        return config
    }

    func testSwitchingFamilyPutsItsFilesBack() throws {
        var memory = ModelFamilyMemory()
        memory.record(local("/m/Qwen3.8-27B-Q4_K_M.gguf", projector: "/m/27b-mmproj.gguf", draft: "/d/27b"))
        memory.record(local("/m/Qwen3.8-Flash-Next-Q4_K_XL.gguf", projector: "/m/fn-mmproj.gguf"))

        // The draft is on the 27B with its files; the model changes to Flash Next.
        let current = local("/m/Qwen3.8-Flash-Next-Q4_K_XL.gguf", projector: "/m/27b-mmproj.gguf", draft: "/d/27b")
        let restoration = try XCTUnwrap(memory.restoration(for: "qwen3.8-flash-next", current: current))
        XCTAssertEqual(restoration.visionProjector, "/m/fn-mmproj.gguf")
        XCTAssertEqual(restoration.draft, "")
        XCTAssertEqual(
            restoration.message,
            "Restored the vision projector last used with this model. Cleared the draft, which belongs to the previous model."
        )
    }

    func testAFamilyNeverAppliedStartsWithNoProjectorOrDraft() throws {
        let memory = ModelFamilyMemory()
        let current = local("/m/New-Model.gguf", projector: "/m/old-mmproj.gguf", draft: "/d/old")
        let restoration = try XCTUnwrap(memory.restoration(for: "new-model", current: current))
        XCTAssertEqual(restoration.visionProjector, "")
        XCTAssertEqual(restoration.draft, "")
        XCTAssertEqual(
            restoration.message,
            "Cleared the vision projector and draft, which belong to the previous model."
        )
    }

    func testNothingChangesWhenTheFilesAlreadyMatch() {
        var memory = ModelFamilyMemory()
        let config = local("/m/Qwen3.8-27B-Q4_K_M.gguf", projector: "/m/p.gguf")
        memory.record(config)
        XCTAssertNil(memory.restoration(for: "qwen3.8-27b", current: config))
        XCTAssertNil(ModelFamilyMemory().restoration(for: "x", current: local("/m/X.gguf")))
    }

    func testSeedingKeepsWhatIsAlreadyKnown() {
        var memory = ModelFamilyMemory()
        memory.record(local("/m/A-Q4_K_M.gguf", projector: "/m/p1.gguf"))
        memory.seed(local("/m/A-Q8_0.gguf", projector: "/m/p2.gguf"))
        XCTAssertEqual(memory.companions(for: "a")?.visionProjector, "/m/p1.gguf")
        memory.seed(local("/m/B-Q8_0.gguf", projector: "/m/pb.gguf"))
        XCTAssertEqual(memory.companions(for: "b")?.visionProjector, "/m/pb.gguf")
    }

    func testAHubModelHasNoProjectorButKeepsItsDraft() {
        var config = ServerConfiguration.Config()
        config.huggingFaceModel = "a/b:Q4"
        config.visionProjectorPath = "/stale.gguf"
        config.draftModel = "owner/draft"
        var memory = ModelFamilyMemory()
        memory.record(config)
        XCTAssertEqual(memory.companions(for: "a/b"), .init(visionProjector: "", draft: "owner/draft"))

        config.draftModel = "/draft"
        config.draftRevision = "v1"
        memory.record(config)
        XCTAssertEqual(memory.companions(for: "a/b"), .init(draft: "/draft"))
    }

    func testADraftRevisionGoesWithItsDraft() throws {
        var config = ServerConfiguration.Config()
        config.huggingFaceModel = "a/b:Q4"
        config.draftModel = "owner/draft"
        config.draftRevision = "v1"
        var memory = ModelFamilyMemory()
        memory.record(config)

        var other = config
        other.huggingFaceModel = "c/d:Q4"
        let cleared = try XCTUnwrap(memory.restoration(for: "c/d", current: other))
        XCTAssertEqual(cleared.draftRevision, "")
        XCTAssertEqual(cleared.message, "Cleared the draft, which belongs to the previous model.")

        other = config
        other.draftModel = ""
        other.draftRevision = ""
        let restored = try XCTUnwrap(memory.restoration(for: "a/b", current: other))
        XCTAssertEqual(restored.draft, "owner/draft")
        XCTAssertEqual(restored.draftRevision, "v1")
        XCTAssertEqual(restored.message, "Restored the draft last used with this model.")
    }

    func testALeftoverDraftRevisionIsNothingToClearForLocalFiles() {
        var config = local("/m/New-Model.gguf")
        config.draftRevision = "v1"
        XCTAssertNil(ModelFamilyMemory().restoration(for: "new-model", current: config))
    }

    func testAMemorySavedWithoutADraftRevisionStillLoads() throws {
        let stored = #"{"byFamily":{"a/b":{"visionProjector":"","draft":"owner/draft"}}}"#
        let memory = try JSONDecoder().decode(ModelFamilyMemory.self, from: Data(stored.utf8))
        XCTAssertEqual(memory.companions(for: "a/b"), .init(draft: "owner/draft"))
    }

    func testRoundTrip() throws {
        var memory = ModelFamilyMemory()
        memory.record(local("/m/A-Q4_K_M.gguf", projector: "/m/p.gguf", draft: "/d"))
        let decoded = try JSONDecoder().decode(ModelFamilyMemory.self, from: JSONEncoder().encode(memory))
        XCTAssertEqual(decoded, memory)
        XCTAssertEqual(try JSONDecoder().decode(ModelFamilyMemory.self, from: Data("{}".utf8)), ModelFamilyMemory())
    }

    func testTheOwnersNameSaysNothingOfTheModel() {
        func config(_ model: String) -> ServerConfiguration.Config {
            var config = ServerConfiguration.Config()
            config.huggingFaceModel = model
            return config
        }
        XCTAssertTrue(ModelFamily.isQwen4(config("unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M")))
        XCTAssertTrue(ModelFamily.isQwen4(config("mlx-community/Qwen4-35B-A3B-4bit")))
        XCTAssertFalse(ModelFamily.isQwen4(config("qwen4-lab/Qwen3.8-27B-GGUF:UD-Q4_K_M")))
        XCTAssertTrue(ModelFamily.isInkling(config("unsloth/Inkling-2-Mini-GGUF:UD-Q4_K_M")))
        XCTAssertFalse(ModelFamily.isInkling(config("inkling-labs/Qwen3.8-27B-GGUF:UD-Q4_K_M")))
        var local = ServerConfiguration.Config()
        local.modelSource = .local
        local.modelPath = "/models/Qwen4-35B-A3B-UD-IQ2_M.gguf"
        XCTAssertTrue(ModelFamily.isQwen4(local))
    }

    func testWhatALocalModelIsComesFromWhereItLivesAndWhatItHolds() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-family-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func make(_ path: String, files: [String: String] = [:]) throws -> URL {
            let folder = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (name, text) in files { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
            return folder
        }
        func local(_ path: String) -> ServerConfiguration.Config {
            var config = ServerConfiguration.Config()
            config.modelSource = .local
            config.modelPath = path
            return config
        }

        // A folder of shards, named by its quantization.
        let shards = try make("elsewhere/UD-Q4_K_M", files: [
            "mmproj-F16.gguf": "", "Qwen4-35B-A3B-UD-Q4_K_M-00002-of-00002.gguf": "",
            "Qwen4-35B-A3B-UD-Q4_K_M-00001-of-00002.gguf": "",
        ])
        let identity = ModelFamily.identity(ofLocalPath: shards.path)
        XCTAssertEqual(identity, "qwen4-35b-a3b")
        XCTAssertTrue(ModelFamily.isQwen4(local(shards.path), localIdentity: identity))
        XCTAssertFalse(ModelFamily.isInkling(local(shards.path), localIdentity: identity))
        // The key saved preferences are filed under is the path's name, as it was.
        XCTAssertEqual(ModelFamily.key(localPath: shards.path), "ud")

        // An MLX snapshot, named by its hash, with the architecture in config.json.
        let mlx = try make("elsewhere/abc123", files: [
            "config.json": #"{"model_type": "qwen4_moe", "architectures": ["Qwen4MoeForConditionalGeneration"]}"#,
            "model.safetensors": "",
        ])
        let mlxIdentity = ModelFamily.identity(ofLocalPath: mlx.path)
        XCTAssertTrue(ModelFamily.isQwen4(local(mlx.path), localIdentity: mlxIdentity))
        // Qwen3.8-Flash-Next is built on the Qwen4Exp architecture and is not Qwen4.
        let flash = try make("elsewhere/ghi789", files: [
            "config.json": #"{"model_type": "qwen4_exp", "architectures": ["Qwen4ExpForConditionalGeneration"]}"#,
        ])
        XCTAssertFalse(ModelFamily.isQwen4(local(flash.path), localIdentity: ModelFamily.identity(ofLocalPath: flash.path)))
        let other = try make("elsewhere/def456", files: ["config.json": #"{"model_type": "qwen3_5"}"#])
        XCTAssertFalse(ModelFamily.isQwen4(local(other.path), localIdentity: ModelFamily.identity(ofLocalPath: other.path)))

        // A Hugging Face cache folder with nothing to read is named by its repository, and
        // what it holds comes before the repository's name.
        let cached = try make("hub/models--mlx-community--Qwen4-35B-A3B-4bit/snapshots/abc123")
        XCTAssertEqual(ModelFamily.identity(ofLocalPath: cached.path), "qwen4-35b-a3b")
        let renamed = try make("hub/models--team--assistant/snapshots/abc123/UD-Q4_K_M", files: [
            "Qwen4-35B-A3B-UD-Q4_K_M-00001-of-00002.gguf": "",
        ])
        XCTAssertEqual(ModelFamily.identity(ofLocalPath: renamed.path), "qwen4-35b-a3b")
        let renamedMLX = try make("hub/models--team--assistant/snapshots/def456", files: [
            "config.json": #"{"model_type": "qwen4_moe"}"#,
        ])
        XCTAssertEqual(ModelFamily.identity(ofLocalPath: renamedMLX.path), "qwen4_moe")

        // A folder of nothing known, and a path that is not there, are named by themselves.
        let empty = try make("elsewhere/Qwen3.8-27B-4bit")
        XCTAssertEqual(ModelFamily.identity(ofLocalPath: empty.path), "qwen3.8-27b")
        XCTAssertEqual(ModelFamily.identity(ofLocalPath: "/nowhere/Qwen4-35B-A3B-UD-IQ2_M.gguf"), "qwen4-35b-a3b")
        XCTAssertNil(ModelFamily.identity(ofLocalPath: " "))

        // Before the disk has been read, the path's name is all there is.
        XCTAssertTrue(ModelFamily.isQwen4(local("/models/Qwen4-35B-A3B-UD-IQ2_M.gguf")))
        XCTAssertFalse(ModelFamily.isQwen4(local(shards.path)))
    }

    func testTheDerivedStateHoldsWhatALocalModelIs() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-derived-\(UUID().uuidString)/UD-Q4_K_M")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        FileManager.default.createFile(atPath: folder.appendingPathComponent("Qwen4-35B-A3B-UD-Q4_K_M-00001-of-00002.gguf").path, contents: Data())
        var config = ServerConfiguration.Config()
        config.modelSource = .local
        config.modelPath = folder.path
        let derived = SplashDerivedState.compute(for: config)
        XCTAssertEqual(derived.localModelIdentity, "qwen4-35b-a3b")
        config.maxContext = "1024K"
        var current = SplashDerivedState()
        current.build = SplashBuild(identity: .splash(version: "1.7.6"), serveFlags: [])
        current.localModelIdentity = derived.localModelIdentity
        XCTAssertNil(config.validationErrors(derived: current)[.maxContext])
        XCTAssertNotNil(config.validationErrors(derived: SplashDerivedState())[.maxContext], "the name alone is not enough")
        XCTAssertTrue(NativeContextWindow.note(for: config, derived: current).contains("1,048,576"))
        // The launch leaves a local model's own limit to Splash.
        var launch = SplashDerivedState()
        launch.leavesModelContextLimitToSplash = true
        XCTAssertNil(config.validationErrors(derived: launch)[.maxContext])
    }
}
