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

    func testALoopAdapterBelongsToItsModelFamily() throws {
        var qwen4 = local("/m/Qwen4-35B-A3B-UD-Q4_K_M.gguf")
        qwen4.loopAdapterPath = "/a/default_t3"
        var memory = ModelFamilyMemory()
        memory.record(qwen4)

        // On another model the adapter is cleared, and Splash would refuse it.
        var current = qwen4
        current.modelPath = "/m/Qwen3.8-27B-Q4_K_M.gguf"
        let cleared = try XCTUnwrap(memory.restoration(for: "qwen3.8-27b", current: current))
        XCTAssertEqual(cleared.loopAdapter, "")
        XCTAssertEqual(cleared.message, "Cleared the loop adapter, which belongs to the previous model.")

        // Back on Qwen4 it returns.
        current.loopAdapterPath = ""
        let back = try XCTUnwrap(memory.restoration(for: ModelFamily.key(of: qwen4) ?? "", current: current))
        XCTAssertEqual(back.loopAdapter, "/a/default_t3")
        XCTAssertEqual(back.message, "Restored the loop adapter last used with this model.")

        // Three at once read as a list, not as "and" twice.
        var all = local("/m/Qwen3.8-27B-Q4_K_M.gguf", projector: "/m/mmproj.gguf", draft: "/d/draft")
        all.loopAdapterPath = "/a/default_t3"
        XCTAssertEqual(
            memory.restoration(for: "qwen3.8-27b", current: all)?.message,
            "Cleared the vision projector, draft and loop adapter, which belong to the previous model."
        )

        // A memory saved before the adapter existed reads as none.
        let old = Data(#"{"byFamily":{"x":{"visionProjector":"","draft":""}}}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(ModelFamilyMemory.self, from: old).companions(for: "x")?.loopAdapter, "")
    }

    func testALoRAAdapterBelongsToItsModelFamily() throws {
        var qwen4 = local("/m/Qwen4-35B-A3B-UD-Q4_K_M.gguf")
        qwen4.loraPath = "/a/mine"
        var memory = ModelFamilyMemory()
        memory.record(qwen4)

        // An adapter made for one model's projections is refused by another.
        var current = qwen4
        current.modelPath = "/m/Qwen3.8-27B-Q4_K_M.gguf"
        let cleared = try XCTUnwrap(memory.restoration(for: "qwen3.8-27b", current: current))
        XCTAssertEqual(cleared.lora, "")
        XCTAssertEqual(cleared.message, "Cleared the LoRA adapter, which belongs to the previous model.")

        current.loraPath = ""
        let back = try XCTUnwrap(memory.restoration(for: ModelFamily.key(of: qwen4) ?? "", current: current))
        XCTAssertEqual(back.lora, "/a/mine")
        XCTAssertEqual(back.message, "Restored the LoRA adapter last used with this model.")

        // A memory saved before the adapter existed reads as none.
        let old = Data(#"{"byFamily":{"x":{"visionProjector":"","draft":""}}}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(ModelFamilyMemory.self, from: old).companions(for: "x")?.lora, "")
    }

    func testAFolderNamedForItsQuantizationTakesTheFamilyOfTheFoldersAboveIt() throws {
        let cache = "/h/models--unsloth--Qwen4-35B-A3B-GGUF/snapshots/0123456789abcdef0123456789abcdef01234567"
        XCTAssertEqual(ModelFamily.key(localPath: cache + "/UD-Q4_K_M"), "qwen4-35b-a3b")
        XCTAssertEqual(ModelFamily.key(localPath: "/m/Qwen3.8-Flash-Next-GGUF/UD-Q4_K_XL"), "qwen3.8-flash-next")
        XCTAssertEqual(ModelFamily.key(localPath: "/m/Qwen4-35B-A3B/Q8_0/model.Q8_0.gguf"), "model")
        XCTAssertEqual(ModelFamily.key(localPath: "/m/Qwen4-35B-A3B/Q8_0"), "qwen4-35b-a3b")
        XCTAssertEqual(ModelFamily.key(localPath: "/m/Qwen3.8-27B-Q4_K_M.gguf"), "qwen3.8-27b", "a name with a model in it is unchanged")
        XCTAssertNil(ModelFamily.key(localPath: "/m/.gguf"))

        // A generic folder above says nothing of the model: each quantization
        // folder is a family of its own, so Qwen4's adapter never stays on
        // Flash Next's shards.
        let qwen4Shards = "/m/models/UD-Q4_K_M"
        let flashShards = "/m/models/UD-Q4_K_XL"
        XCTAssertNotEqual(ModelFamily.key(localPath: qwen4Shards), ModelFamily.key(localPath: flashShards))
        XCTAssertNotNil(ModelFamily.key(localPath: qwen4Shards))
        XCTAssertNotEqual(ModelFamily.key(localPath: "/a/models/UD-Q4_K_M"), ModelFamily.key(localPath: "/b/models/UD-Q4_K_M"))
        // A size alone names no model, and only the folder directly above decides.
        for (first, second) in [
            ("/m/35B/models/UD-Q4_K_M", "/m/35B/models/UD-Q4_K_XL"),
            ("/m/models/35B/UD-Q4_K_M", "/m/models/35B/UD-Q4_K_XL"),
            ("/m/Qwen4-35B-A3B/models/UD-Q4_K_M", "/m/Qwen4-35B-A3B/models/UD-Q4_K_XL"),
            ("/m/abcd-123B-ef/models/UD-Q4_K_M", "/m/abcd-123B-ef/models/UD-Q4_K_XL"),
        ] {
            XCTAssertNotEqual(ModelFamily.key(localPath: first), ModelFamily.key(localPath: second), first)
            XCTAssertEqual(ModelFamily.key(localPath: first)?.hasPrefix("folder:"), true, first)
        }
        XCTAssertEqual(ModelFamily.key(localPath: "/m/Qwen4-35B-A3B/UD-Q4_K_M"), "qwen4-35b-a3b")
        XCTAssertEqual(ModelFamily.key(localPath: "/m/Qwen3.8-27B/UD-Q4_K_M"), "qwen3.8-27b")
        XCTAssertEqual(ModelFamily.key(localPath: "/m/models/Qwen4-35B-A3B-GGUF/snapshots/0123456789abcdef0123456789abcdef01234567/UD-Q4_K_M"), "qwen4-35b-a3b")
        var generic = local(qwen4Shards)
        generic.loopAdapterPath = "/a/default_t3"
        var genericMemory = ModelFamilyMemory()
        genericMemory.record(generic)
        let flashOnGeneric = local(flashShards)
        var withAdapter = flashOnGeneric
        withAdapter.loopAdapterPath = "/a/default_t3"
        XCTAssertEqual(
            try XCTUnwrap(genericMemory.restoration(for: try XCTUnwrap(ModelFamily.key(of: flashOnGeneric)), current: withAdapter)).loopAdapter,
            ""
        )

        // Switching between two such folders is a switch of family: the
        // Qwen4 adapter does not go on to the Flash Next folder.
        var qwen4 = local(cache + "/UD-Q4_K_M")
        qwen4.loopAdapterPath = "/a/default_t3"
        var memory = ModelFamilyMemory()
        memory.record(qwen4)
        var flash = qwen4
        flash.modelPath = "/m/Qwen3.8-Flash-Next-GGUF/UD-Q4_K_XL"
        XCTAssertNotEqual(ModelFamily.key(of: qwen4), ModelFamily.key(of: flash))
        let restoration = try XCTUnwrap(memory.restoration(for: try XCTUnwrap(ModelFamily.key(of: flash)), current: flash))
        XCTAssertEqual(restoration.loopAdapter, "")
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

        // Loop adapter eligibility refuses known non-Qwen4 families and defers unknown names to Splash.
        XCTAssertTrue(ModelFamily.allowsLoopAdapter(config("unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M")))
        XCTAssertTrue(ModelFamily.allowsLoopAdapter(config("team/custom-assistant-GGUF:Q4_K_M")))
        XCTAssertFalse(ModelFamily.allowsLoopAdapter(config("qwen4-lab/Qwen3.8-27B-GGUF:UD-Q4_K_M")))
        XCTAssertFalse(ModelFamily.allowsLoopAdapter(config("unsloth/Inkling-2-Mini-GGUF:UD-Q4_K_M")))
        XCTAssertFalse(ModelFamily.allowsLoopAdapter(config("RecursiveSI/flint-GGUF:Q8_0")))
        XCTAssertFalse(ModelFamily.allowsLoopAdapter(config("incoai/Ornith-1.5-122B-GGUF:UD-Q4_K_M")))
        XCTAssertFalse(ModelFamily.allowsLoopAdapter(config("meta-models/Muse-Glimmer-1.5-30B-GGUF:INT4-Q4_K")))
        XCTAssertFalse(ModelFamily.allowsLoopAdapter(config("")))

        // What only Muse Glimmer takes is refused for the other known families and
        // left to Splash for a name that places none.
        XCTAssertTrue(ModelFamily.allowsMuseGlimmerOnly(config("meta-models/Muse-Glimmer-1.5-30B-GGUF:INT4-Q4_K")))
        XCTAssertTrue(ModelFamily.allowsMuseGlimmerOnly(config("unsloth/Muse-Glimmer-1.5-30B-GGUF:UD-Q4_K_XL")))
        XCTAssertTrue(ModelFamily.allowsMuseGlimmerOnly(config("mlx-community/Muse-Glimmer-1.5-30B-MLX-4bit")))
        XCTAssertTrue(ModelFamily.allowsMuseGlimmerOnly(config("team/custom-assistant-GGUF:Q4_K_M")))
        XCTAssertFalse(ModelFamily.allowsMuseGlimmerOnly(config("unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M")))
        XCTAssertFalse(ModelFamily.allowsMuseGlimmerOnly(config("unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M")))
        XCTAssertFalse(ModelFamily.allowsMuseGlimmerOnly(config("unsloth/Qwen3.8-Flash-Next-GGUF:Q8_0")))
        XCTAssertFalse(ModelFamily.allowsMuseGlimmerOnly(config("unsloth/Inkling-2-Mini-GGUF:UD-Q4_K_M")))
        XCTAssertFalse(ModelFamily.allowsMuseGlimmerOnly(config("RecursiveSI/flint-GGUF:Q8_0")))
        XCTAssertFalse(ModelFamily.allowsMuseGlimmerOnly(config("incoai/Ornith-1.5-122B-GGUF:UD-Q4_K_M")))
        XCTAssertFalse(ModelFamily.allowsMuseGlimmerOnly(config("prism-ml/Ternary-Bonsai-2.5-27B-GGUF:PQ2_0")))
        XCTAssertFalse(ModelFamily.allowsMuseGlimmerOnly(config("")))
    }

    /// Splash 1.9.3's Mistral 5 Nano, family `NemoChonk-Nano-95B-A7B`, by the
    /// names of its Hub repositories and of what its model type and architecture say.
    func testMistral5NanoIsKnownByTheNamesItGoesBy() {
        func config(_ model: String) -> ServerConfiguration.Config {
            var config = ServerConfiguration.Config()
            config.huggingFaceModel = model
            return config
        }
        for model in ["unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF:UD-IQ2_XXS",
                      "ISTA-DASLab/NemoChonk-Nano-95B-A7B-Preview-GSQ-RCO-GGUF:IQ3_XXS",
                      "mlx-community/NemoChonk-Nano-95B-A7B-Preview-oQ4e-mtp",
                      "lmstudio-community/Mistral-5-Nano-GGUF:Q4_K_M",
                      "someone/mistral_large5-nano-4bit"] {
            XCTAssertTrue(ModelFamily.isMistral5(config(model)), model)
            XCTAssertFalse(ModelFamily.isQwen4(config(model)), model)
            XCTAssertFalse(ModelFamily.allowsLoopAdapter(config(model)), "no loop adapter: \(model)")
            XCTAssertFalse(ModelFamily.allowsMuseGlimmerOnly(config(model)), "no INT4 KV cache: \(model)")
            XCTAssertEqual(ModelFamily.mlxVisionRequirement(configAtPath: "/nowhere", huggingFaceModel: model), .optional, model)
        }
        // The owner's name says nothing of the model, and other families are no Mistral 5.
        XCTAssertFalse(ModelFamily.isMistral5(config("nemochonk-labs/Qwen3.8-27B-GGUF:UD-Q4_K_M")))
        for model in ["unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", "meta-models/Muse-Glimmer-1.5-30B-GGUF:INT4-Q4_K",
                      "unsloth/Inkling-2-Mini-GGUF:UD-Q4_K_M", "mistralai/Mistral-Small-3.2-24B-Instruct-2506",
                      "TheBloke/Mistral-7B-v0.1-GGUF:Q4_K_M", ""] {
            XCTAssertFalse(ModelFamily.isMistral5(config(model)), model)
        }
        // An unknown name still defers to Splash.
        XCTAssertTrue(ModelFamily.allowsLoopAdapter(config("team/custom-assistant-GGUF:Q4_K_M")))
        // Mistral 5's close is the one `thinking_end_tokens` ends with, and its own chat of tools is no Qwen's.
        XCTAssertTrue(ModelFamily.mlxVisionRequirement(
            configAtPath: "/nowhere", huggingFaceModel: "unsloth/Qwen4-35B-A3B-GGUF") == .required)
        // A GGUF of its architecture asks for no projector: it serves text without one.
        XCTAssertFalse(ModelFamily.ggufArchitectureRequiresVisionProjector("nemochonk"))
        XCTAssertTrue(ModelFamily.ggufArchitectureRequiresVisionProjector("qwen35"))
    }

    func testWhatALocalMistral5NanoIsComesFromItsFilesAndItsConfiguration() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-mistral-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func make(_ path: String, files: [String: String]) throws -> URL {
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
        // A checkpoint, by its model type and architecture.
        let checkpoint = try make("elsewhere/abc123", files: [
            "config.json": #"{"model_type": "mistral_large5", "architectures": ["MistralLarge5ForConditionalGeneration"]}"#,
        ])
        let checkpointIdentity = ModelFamily.identity(ofLocalPath: checkpoint.path)
        XCTAssertTrue(ModelFamily.isMistral5(local(checkpoint.path), localIdentity: checkpointIdentity))
        XCTAssertFalse(ModelFamily.isQwen4(local(checkpoint.path), localIdentity: checkpointIdentity))
        // A composite one that names the family in its text_config alone.
        let composite = try make("elsewhere/def456", files: [
            "config.json": #"{"model_type": "composite", "text_config": {"model_type": "mistral_large5"}}"#,
        ])
        XCTAssertTrue(ModelFamily.isMistral5(
            local(composite.path), localIdentity: ModelFamily.identity(ofLocalPath: composite.path)))
        // A folder of GGUFs, by the model file's name: the projector, the draft, the MTP head
        // and the importance matrix beside it are no part of the model's name.
        let shards = try make("elsewhere/UD-IQ2_XXS", files: [
            "mmproj-F16.gguf": "", "DFlash-Nano.gguf": "", "dflash-nano.gguf": "", "mtp-NemoChonk-Nano-95B-A7B-Preview-UD-IQ2_XXS.gguf": "",
            "imatrix_unsloth.gguf": "", "NemoChonk-Nano-95B-A7B-Preview.imatrix.gguf": "",
            "nemochonk-nano-95b-a7b-preview-UD-IQ2_XXS-00001-of-00003.gguf": "",
        ])
        let identity = ModelFamily.identity(ofLocalPath: shards.path)
        XCTAssertEqual(identity, "nemochonk-nano-95b-a7b-preview")
        XCTAssertTrue(ModelFamily.isMistral5(local(shards.path), localIdentity: identity))
        // A head alone names no family, as a draft's file does not.
        let head = try make("elsewhere/UD-Q4_K_M", files: [
            "mtp-model-UD-Q4_K_M.gguf": "", "qwen4-35b-a3b-UD-Q4_K_M.gguf": "",
        ])
        XCTAssertEqual(ModelFamily.identity(ofLocalPath: head.path), "qwen4-35b-a3b", "an MTP head names no family")
        // A Hugging Face cache folder of its checkpoint.
        let cached = try make("hub/models--mlx-community--NemoChonk-Nano-95B-A7B-Preview-oQ4e-mtp/snapshots/abc123", files: [:])
        XCTAssertTrue(ModelFamily.isMistral5(local(cached.path), localIdentity: ModelFamily.identity(ofLocalPath: cached.path)))
        // Before the disk has been read, the path's name is all there is.
        XCTAssertTrue(ModelFamily.isMistral5(local("/models/NemoChonk-Nano-95B-A7B-Preview-UD-IQ2_XXS.gguf")))
    }

    /// Splash tells a GGUF's family from its header, so a Mistral 5 Nano under
    /// another name is one still: its context ceiling and thinking close are.
    func testARenamedMistral5GGUFIsKnownByItsHeader() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-family-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("UD-IQ2_XXS")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let header = ggufV3Header(architecture: "nemochonk")
        let file = root.appendingPathComponent("renamed.gguf")
        try header.write(to: file)
        try header.write(to: folder.appendingPathComponent("weights.gguf"))
        for path in [file.path, folder.path] {
            var config = ServerConfiguration.Config()
            config.modelSource = .local
            config.modelPath = path
            let identity = ModelFamily.identity(ofLocalPath: path)
            XCTAssertEqual(identity, "nemochonk", path)
            XCTAssertTrue(ModelFamily.isMistral5(config, localIdentity: identity), path)

            config.maxContext = "1024K"
            config.thinkingEndText = "Done.[/THINK]"
            var derived = SplashDerivedState()
            derived.localModelIdentity = identity
            let errors = config.validationErrors(derived: derived)
            XCTAssertNil(errors[.maxContext], path)
            XCTAssertNil(errors[.thinkingEndText], path)
        }
        // An architecture that several families share names none: the name does.
        let shared = root.appendingPathComponent("Qwen4-35B-A3B-UD-Q4_K_M.gguf")
        try ggufV3Header(architecture: "qwen4exp").write(to: shared)
        XCTAssertEqual(ModelFamily.identity(ofLocalPath: shared.path), "qwen4-35b-a3b")
    }

    /// So are Muse Glimmer and Inkling, whose own thinking closes and, for Muse
    /// Glimmer, context ceiling a renamed file keeps.
    func testARenamedMuseGlimmerOrInklingGGUFIsKnownByItsHeader() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-family-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (architecture, close) in [
            ("muse-glimmer", "<|eom|>"), ("inkling2", "<|end_message|>"), ("inkling2_loop", "<|end_message|>"),
        ] {
            let file = root.appendingPathComponent("renamed-\(architecture).gguf")
            try ggufV3Header(architecture: architecture).write(to: file)
            var config = ServerConfiguration.Config()
            config.modelSource = .local
            config.modelPath = file.path
            config.thinkingEndText = "Done." + close
            var derived = SplashDerivedState()
            derived.localModelIdentity = ModelFamily.identity(ofLocalPath: file.path)
            XCTAssertEqual(derived.localModelIdentity, architecture)
            XCTAssertNil(config.validationErrors(derived: derived)[.thinkingEndText], architecture)
            if architecture == "muse-glimmer" {
                config.maxContext = "1024K"
                XCTAssertNil(config.validationErrors(derived: derived)[.maxContext])
            }
        }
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
        // A folder named by its quantization alone, in a folder that names no model, is its own family.
        XCTAssertEqual(ModelFamily.key(localPath: shards.path)?.hasPrefix("folder:"), true)
        XCTAssertEqual(ModelFamily.key(localPath: shards.path)?.hasSuffix("/elsewhere/ud-q4_k_m"), true)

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
        // Muse Glimmer, by the architecture alone, and by a GGUF beside its draft.
        let muse = try make("elsewhere/jkl012", files: [
            "config.json": #"{"architectures": ["MuseGlimmerForConditionalGeneration"]}"#,
        ])
        XCTAssertTrue(ModelFamily.isMuseGlimmer(local(muse.path), localIdentity: ModelFamily.identity(ofLocalPath: muse.path)))
        let museShards = try make("elsewhere/UD-Q4_K_XL", files: [
            "DFlash-Qwen3.8-27B-Q4_K_M.gguf": "", "Muse-Glimmer-1.5-30B-UD-Q4_K_XL.gguf": "",
        ])
        let museIdentity = ModelFamily.identity(ofLocalPath: museShards.path)
        XCTAssertEqual(museIdentity, "muse-glimmer-1.5-30b", "a draft's GGUF names no family")
        XCTAssertTrue(ModelFamily.isMuseGlimmer(local(museShards.path), localIdentity: museIdentity))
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
        let derived = SplashDerivedState.compute(for: config, inspecting: TestHost.stubInspection)
        XCTAssertEqual(derived.localModelIdentity, "qwen4-35b-a3b")
        config.maxContext = "1024K"
        config.loopAdapterPath = "owner/repo:mlx/default_t3"
        var current = SplashDerivedState()
        current.build = SplashBuild(identity: .splash(version: "1.7.8"), serveFlags: ["--model-dir", "--max-context", "--loop-adapter", "--strict-thinking"])
        current.localModelIdentity = derived.localModelIdentity
        XCTAssertNil(config.validationErrors(derived: current)[.maxContext])
        XCTAssertNil(config.validationErrors(derived: current)[.loopAdapterPath])
        XCTAssertNotNil(config.validationErrors(derived: SplashDerivedState())[.maxContext], "the name alone is not enough")
        XCTAssertNil(config.validationErrors(derived: SplashDerivedState())[.loopAdapterPath], "an unknown folder name defers adapter eligibility to Splash")
        var knownNonQwen4 = current
        knownNonQwen4.localModelIdentity = "qwen3.8-27b"
        XCTAssertNotNil(config.validationErrors(derived: knownNonQwen4)[.loopAdapterPath], "a known non-Qwen4 model is refused")
        XCTAssertTrue(NativeContextWindow.note(for: config, derived: current).contains("1,048,576"))
        // The launch leaves a local model's identity to Splash.
        var launch = SplashDerivedState()
        launch.leavesModelIdentityToSplash = true
        XCTAssertNil(config.validationErrors(derived: launch)[.maxContext])
        XCTAssertNil(config.validationErrors(derived: launch)[.loopAdapterPath])
    }
}
