// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Foundation

/// Which family a model belongs to, as far as the app can tell without
/// running Splash. The key only files preferences: it is never shown, never
/// sent to Splash, and never used as a name.
///
/// A projector or a draft works with one family's models. Every quantization
/// of a model is one family, so the key drops what tells quantizations apart.
enum ModelFamily {
    /// The family of the model `config` is set to serve, or nil while none is
    /// named yet.
    static func key(of config: ServerConfiguration.Config) -> String? {
        switch config.modelSource {
        case .huggingFace: return key(huggingFaceModel: config.huggingFaceModel)
        case .local: return key(localPath: config.modelPath)
        }
    }

    /// Whether `config` is set to serve an Inkling model. `localIdentity` is
    /// what `identity(ofLocalPath:)` read of a local model.
    static func isInkling(_ config: ServerConfiguration.Config, localIdentity: String? = nil) -> Bool {
        name(of: config, localIdentity: localIdentity)?.contains("inkling") == true
    }

    /// Whether `config` is set to serve a Muse Glimmer model.
    static func isMuseGlimmer(_ config: ServerConfiguration.Config, localIdentity: String? = nil) -> Bool {
        guard let name = name(of: config, localIdentity: localIdentity) else { return false }
        return isMuseGlimmerName(name)
    }

    /// Whether `config` is set to serve a Mistral 5 Nano model (Splash 1.9.3's
    /// family `NemoChonk-Nano-95B-A7B`).
    static func isMistral5(_ config: ServerConfiguration.Config, localIdentity: String? = nil) -> Bool {
        guard let name = name(of: config, localIdentity: localIdentity) else { return false }
        return isMistral5Name(name)
    }

    /// Whether `config` is set to serve a Qwen4 model.
    static func isQwen4(_ config: ServerConfiguration.Config, localIdentity: String? = nil) -> Bool {
        guard let name = name(of: config, localIdentity: localIdentity) else { return false }
        return isQwen4Name(name)
    }

    /// Whether `config` may use a Qwen4 loop adapter or the 4-bit KV cache:
    /// true for known Qwen4 models and for models whose family cannot be told
    /// from their name or local metadata (such as renamed GGUFs or
    /// fine-tunes, which defer to Splash); false when no model is named or
    /// when the name identifies another Splash family.
    static func allowsLoopAdapter(_ config: ServerConfiguration.Config, localIdentity: String? = nil) -> Bool {
        guard let name = name(of: config, localIdentity: localIdentity) else { return false }
        if isQwen4Name(name) { return true }
        return !isKnownNonQwen4Name(name)
    }

    /// Whether `config` may use what only Muse Glimmer takes, its 4-bit KV
    /// cache and its packed INT4 draft: true for known Muse Glimmer models and
    /// for models whose family cannot be told from their name or local
    /// metadata, which defer to Splash; false when no model is named or when
    /// the name identifies another Splash family.
    static func allowsMuseGlimmerOnly(_ config: ServerConfiguration.Config, localIdentity: String? = nil) -> Bool {
        guard let name = name(of: config, localIdentity: localIdentity) else { return false }
        if isMuseGlimmerName(name) { return true }
        return !isQwen4Name(name) && !isKnownNonQwen4Name(name)
    }

    /// Whether a GGUF model with `architecture` (from `general.architecture` in
    /// its GGUF header) requires a vision projector when not serving text only.
    /// Splash 1.7.8's Qwen families (`qwen35`, `qwen35moe`, `qwen4exp`) require
    /// one; Flint has no vision tower, and Inkling, Muse Glimmer and Mistral 5
    /// Nano (`nemochonk`) fall back to text.
    static func ggufArchitectureRequiresVisionProjector(_ architecture: String) -> Bool {
        switch architecture {
        case "qwen35", "qwen35moe", "qwen4exp": return true
        default: return false
        }
    }

    /// The projector type the towers of the families that require one load
    /// (`install/gguf.py:QWEN_PROJECTOR`). Another family's projector is no
    /// projector of theirs.
    static let qwenProjectorType = "qwen3vl_merger"

    /// The projectors a family's tower loads (`install/families.py`):
    /// `projector_type`, and its `projectors`' weights.
    struct ProjectorTower: Equatable, Sendable {
        let type: String
        let precisions: [SplashModel.GGUFProjectorPrecision]
        /// Whether a start without one is refused rather than served as text.
        var required = false
    }

    /// The tower of a GGUF model: by the architecture in its header, else, while
    /// the weights are not there to read, by its repository's name. Nil where
    /// neither says. The Qwen families' weights follow the engine's release.
    static func projectorTower(
        architecture: String?, huggingFaceModel model: String,
        qwenPrecisions: [SplashModel.GGUFProjectorPrecision]
    ) -> ProjectorTower? {
        let widest: [SplashModel.GGUFProjectorPrecision] = [.bf16, .f32, .f16, .q8_0]
        let qwen = ProjectorTower(type: qwenProjectorType, precisions: qwenPrecisions, required: true)
        let inkling = ProjectorTower(type: "inkling2v", precisions: widest)
        let muse = ProjectorTower(type: "muse-glimmer-1.5", precisions: widest + [.q4_1])
        let mistral = ProjectorTower(type: "pixtral", precisions: widest)
        switch architecture {
        case "qwen35", "qwen35moe", "qwen4exp": return qwen
        case "inkling2", "inkling2_loop": return inkling
        case "muse-glimmer": return muse
        case "nemochonk": return mistral
        default: break
        }
        guard let name = key(huggingFaceModel: model)?.split(separator: "/").last.map(String.init) else { return nil }
        if name.contains("inkling") { return inkling }
        if isMuseGlimmerName(name) { return muse }
        if isMistral5Name(name) { return mistral }
        return requiresVisionProjector(huggingFaceModel: model) ? qwen : nil
    }

    /// The GGUF architectures that alone name a family the app tells apart,
    /// whatever the file is called.
    private static let namingArchitectures: Set<String> = ["nemochonk", "muse-glimmer", "inkling2", "inkling2_loop"]

    private static func namingArchitecture(ofGGUF path: String) -> String? {
        SplashModel.ggufArchitecture(atPath: path).flatMap { namingArchitectures.contains($0) ? $0 : nil }
    }

    /// Fallback when a GGUF header cannot be read: whether a Hugging Face
    /// repository name clearly identifies a Splash vision-required family
    /// (Qwen3.x, Qwen4 / Qwen4Exp, Ornith). Flint, Inkling, and unknown names
    /// return false so text-only or fallback models are never refused.
    static func requiresVisionProjector(huggingFaceModel model: String) -> Bool {
        guard let name = key(huggingFaceModel: model)?.split(separator: "/").last.map(String.init) else { return false }
        return name.contains("qwen3")
            || name.contains("qwen4")
            || name.range(of: #"(?:^|[^a-z0-9])ornith(?:$|[^a-z0-9])"#, options: .regularExpression) != nil
    }

    /// What Splash 1.7.8 requires of an MLX checkpoint's vision tower when
    /// `--language-only` is off (`install/families.py` + `install/upstream.py`):
    /// - `required`: Qwen families (`vision=True, text_fallback=False`) require
    ///   both vision shards and an image processor configuration.
    /// - `optional`: Flint (`vision=False`), Inkling, Muse Glimmer and
    ///   Mistral 5 Nano (`text_fallback=True`) serve text even when vision
    ///   shards or processor files are absent.
    /// - `unknown`: neither `config.json` nor the repository name identifies a
    ///   known Splash family.
    enum MLXVisionRequirement: Equatable, Sendable {
        case required
        case optional
        case unknown
    }

    static func mlxVisionRequirement(configAtPath path: String, huggingFaceModel model: String) -> MLXVisionRequirement {
        if let data = FileManager.default.contents(atPath: path),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let textType: String?
            if let textConfig = json["text_config"] as? [String: Any],
               let type = textConfig["model_type"] as? String {
                textType = type
            } else if let type = json["model_type"] as? String {
                textType = type
            } else {
                textType = nil
            }
            if let textType {
                switch textType {
                case "qwen3_5", "qwen3_5_text", "qwen3_5_moe", "qwen3_5_moe_text",
                     "qwen4_exp", "qwen4_exp_text", "qwen4_moe", "qwen4_moe_text":
                    return .required
                case "flint", "inkling2_loop", "inkling2_loop_text", "muse_glimmer", "muse_glimmer_text",
                     "mistral_large5", "mistral_large5_text":
                    return .optional
                default:
                    break
                }
            }
        }
        guard let name = key(huggingFaceModel: model)?.split(separator: "/").last.map(String.init) else {
            return .unknown
        }
        if name.contains("qwen3")
            || name.contains("qwen4")
            || name.range(of: #"(?:^|[^a-z0-9])ornith(?:$|[^a-z0-9])"#, options: .regularExpression) != nil {
            return .required
        }
        if name.contains("inkling")
            || isMuseGlimmerName(name)
            || isMistral5Name(name)
            || name.range(of: #"(?:^|[^a-z0-9])flint(?:$|[^a-z0-9])"#, options: .regularExpression) != nil {
            return .optional
        }
        return .unknown
    }

    private static func isMuseGlimmerName(_ name: String) -> Bool {
        name.contains("muse-glimmer") || name.contains("muse_glimmer") || name.contains("museglimmer")
    }

    /// Mistral 5 Nano by the names it goes by: the family `NemoChonk-Nano-95B-A7B`
    /// of its Hub repositories and GGUF files, the model type `mistral_large5`
    /// and architecture `MistralLarge5ForConditionalGeneration` of a
    /// checkpoint's `config.json`, and its release name.
    private static func isMistral5Name(_ name: String) -> Bool {
        name.contains("nemochonk")
            || name.range(of: #"mistral[-_ ]?large[-_ ]?5"#, options: .regularExpression) != nil
            || name.range(of: #"mistral[-_ ]?5[-_ ]?nano"#, options: .regularExpression) != nil
    }

    private static func isQwen4Name(_ name: String) -> Bool {
        guard name.contains("qwen4") else { return false }
        // Qwen3.8-Flash-Next is built on the Qwen4Exp architecture, and an MLX
        // folder of it says `qwen4_exp`: it has the 256K window of Qwen3.8.
        return name.range(of: #"qwen4[-_ ]?exp"#, options: .regularExpression) == nil
    }

    /// Whether `name` clearly identifies one of Splash's non-looping families
    /// (Qwen3.x, Qwen4Exp / Flash-Next, Ornith, Inkling, Flint, Muse Glimmer,
    /// Mistral 5 Nano, and Ternary Bonsai, whose GGUFs are `qwen35` and so the
    /// Qwen3.8-27B family).
    private static func isKnownNonQwen4Name(_ name: String) -> Bool {
        name.contains("qwen3")
            || name.contains("inkling")
            || name.contains("bonsai")
            || isMuseGlimmerName(name)
            || isMistral5Name(name)
            || name.range(of: #"qwen4[-_ ]?exp"#, options: .regularExpression) != nil
            || name.range(of: #"(?:^|[^a-z0-9])flint(?:$|[^a-z0-9])"#, options: .regularExpression) != nil
            || name.range(of: #"(?:^|[^a-z0-9])ornith(?:$|[^a-z0-9])"#, options: .regularExpression) != nil
    }

    /// The model's own name, without the owner of a Hub repository: the
    /// owner's name says nothing of the model. A local model is named by what
    /// was read of it, else by its path.
    private static func name(of config: ServerConfiguration.Config, localIdentity: String?) -> String? {
        switch config.modelSource {
        case .huggingFace: return key(huggingFaceModel: config.huggingFaceModel)?.split(separator: "/").last.map(String.init)
        case .local: return localIdentity ?? key(localPath: config.modelPath)
        }
    }

    /// What a local model is, from what it holds and where it lives: the
    /// architecture in the header of a GGUF, where that alone names the
    /// family, else the name of the first GGUF shard of a folder, the
    /// architecture in an MLX folder's
    /// `config.json`, the repository of a Hugging Face cache folder, else the
    /// name of the path. The shards of `UD-Q4_K_M` are in a folder named by
    /// their quantization, an MLX snapshot's by its hash, and a cache folder
    /// can be named anything. Reads the disk; call it off the main thread.
    static func identity(ofLocalPath path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = PathText.expandingTilde(trimmed)
        let manager = FileManager.default
        var isFolder: ObjCBool = false
        if manager.fileExists(atPath: expanded, isDirectory: &isFolder), isFolder.boolValue,
           let names = try? manager.contentsOfDirectory(atPath: expanded) {
            // A projector, a draft, an MTP head and an importance matrix
            // published beside a model are no part of its name.
            let shard = names.sorted().first { name in
                let lowercased = name.lowercased()
                return lowercased.hasSuffix(".gguf") && !lowercased.contains("mmproj")
                    && !HubModelFiles.isCompanionName(name)
            }
            if let shard {
                return namingArchitecture(ofGGUF: (expanded as NSString).appendingPathComponent(shard))
                    ?? key(localPath: shard)
            }
            if let configuration = manager.contents(atPath: (expanded as NSString).appendingPathComponent("config.json")),
               let json = try? JSONSerialization.jsonObject(with: configuration) as? [String: Any] {
                // A composite checkpoint may name its family in text_config
                // alone, which is what Splash goes by.
                let text = json["text_config"] as? [String: Any]
                var words = [json["model_type"], text?["model_type"]].compactMap { $0 as? String }
                words += (json["architectures"] as? [String]) ?? []
                if !words.isEmpty { return words.joined(separator: " ").lowercased() }
            }
            // `.../models--mlx-community--Qwen4-35B-A3B-4bit/snapshots/<hash>`.
            for component in expanded.split(separator: "/") where component.hasPrefix("models--") {
                let parts = component.dropFirst("models--".count).components(separatedBy: "--")
                if parts.count >= 2, let repository = parts.last, !repository.isEmpty {
                    return key(localPath: repository)
                }
            }
        }
        return namingArchitecture(ofGGUF: expanded) ?? key(localPath: trimmed)
    }

    /// `unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M` -> `unsloth/qwen3.8-27b-gguf`.
    /// Nil until the text is a complete model ID.
    static func key(huggingFaceModel text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SplashModel.isModelID(trimmed) else { return nil }
        let repository = trimmed.split(separator: ":", maxSplits: 1).first.map(String.init) ?? trimmed
        return repository.lowercased()
    }

    /// `/m/Qwen3.8-Flash-Next-UD-Q4_K_XL-00001-of-00004.gguf` ->
    /// `qwen3.8-flash-next`: the file's or folder's own name without its
    /// extension, shard number, quantization or `-GGUF`.
    ///
    /// This is the key preferences are saved under, so it stays what it was:
    /// it reads the path's name alone and never the disk.
    static func key(localPath path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let path = PathText.expandingTilde(trimmed)
        let fileName = PathText.fileName(of: path)
        if let key = familyName(fileName) { return key }
        // A nameless file, `.gguf`, has no family.
        guard fileName.lowercased() != ".gguf" else { return nil }
        // A folder named for its quantization alone, `UD-Q4_K_M`, as a
        // Hugging Face repository lays them out, belongs to the family of the
        // folder above it, past a snapshot's own hash, when that one names a
        // model: a cache's `models--owner--repo`, a `-GGUF` folder, or a name
        // with a model's name and size, `Qwen4-35B-A3B`. A folder such as
        // `models` or `35B` holds any model, so a quantization folder in it
        // is a family of its own, named by its path: two models never share a
        // key, and the files of one never go to the other. Only the first
        // folder above decides; a name further up is not the model's.
        var parent: String?
        for component in path.split(separator: "/").dropLast().reversed() {
            let part = String(component)
            let isHash = part.range(of: #"^[0-9a-f]{32,}$"#, options: .regularExpression) != nil
            if part == "snapshots" || part == "blobs" || isHash { continue }
            parent = part
            break
        }
        if let parent {
            if parent.hasPrefix("models--") {
                if let key = familyName(String(parent.components(separatedBy: "--").last ?? parent)) { return key }
            } else if namesAModel(parent), let key = familyName(parent) {
                return key
            }
        }
        return "folder:" + (path as NSString).standardizingPath.lowercased()
    }

    /// Whether a folder's name says which model it holds: `Qwen3.8-Flash-Next-GGUF`
    /// or `Qwen4-35B-A3B`, not `models`, `gguf` or a size alone, `35B`.
    private static func namesAModel(_ name: String) -> Bool {
        name.range(of: #"-gguf$"#, options: [.regularExpression, .caseInsensitive]) != nil
            || name.range(
                of: #"^[A-Za-z]{3,}[A-Za-z0-9.]*[-_. ]A?\d+(?:\.\d+)?B(?:$|[-_. ])"#,
                options: [.regularExpression, .caseInsensitive]
            ) != nil
    }

    /// `Qwen3.8-Flash-Next-UD-Q4_K_XL-00001-of-00004.gguf` -> `qwen3.8-flash-next`.
    /// Nil for a name that is only a quantization, such as `UD-Q4_K_M`.
    private static func familyName(_ fileName: String) -> String? {
        var name = fileName
        if name.lowercased().hasSuffix(".gguf") { name.removeLast(5) }
        // Shard `-00001-of-00004`, then any run of quantization and format
        // tags: `-UD-Q4_K_XL`, `-Q8_0`, `-IQ3_XXS`, `-BF16`, `-4bit`, `-GGUF`.
        name = name.replacingOccurrences(
            of: #"-\d{3,6}-of-\d{3,6}$"#, with: "", options: [.regularExpression, .caseInsensitive]
        )
        let tag = #"(?:[-_.]UD)?[-_.](?:I?Q\d[A-Z0-9_]*|BF16|F16|F32|MXFP4|NVFP4|\d{1,2}bit|GGUF)$"#
        while let range = name.range(of: tag, options: [.regularExpression, .caseInsensitive]) {
            name.removeSubrange(range)
        }
        let key = name.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "-_. "))
        let onlyAQuantization = #"^(?:ud[-_.])?(?:i?q\d[a-z0-9_]*|bf16|f16|f32|mxfp4|nvfp4|\d{1,2}bit|ud)$"#
        if key.isEmpty || key.range(of: onlyAQuantization, options: .regularExpression) != nil { return nil }
        return key
    }
}

/// The files each family was last applied with: its vision projector, its
/// draft, its loop adapter and its LoRA adapter, as paths or, for a Hugging
/// Face model, a repository. Switching to a
/// family puts these back, so a projector never outlives the model it was
/// made for.
struct ModelFamilyMemory: Codable, Equatable {
    struct Companions: Codable, Equatable {
        var visionProjector = ""
        var draft = ""
        var draftRevision = ""
        var loopAdapter = ""
        var lora = ""

        init(
            visionProjector: String = "", draft: String = "", draftRevision: String = "",
            loopAdapter: String = "", lora: String = ""
        ) {
            self.visionProjector = visionProjector
            self.draft = draft
            self.draftRevision = draftRevision
            self.loopAdapter = loopAdapter
            self.lora = lora
        }

        /// A memory saved before a value was kept reads as blank for it.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            visionProjector = try c.decodeIfPresent(String.self, forKey: .visionProjector) ?? ""
            draft = try c.decodeIfPresent(String.self, forKey: .draft) ?? ""
            draftRevision = try c.decodeIfPresent(String.self, forKey: .draftRevision) ?? ""
            loopAdapter = try c.decodeIfPresent(String.self, forKey: .loopAdapter) ?? ""
            lora = try c.decodeIfPresent(String.self, forKey: .lora) ?? ""
        }
    }

    private var byFamily: [String: Companions] = [:]

    init() {}

    private enum CodingKeys: String, CodingKey { case byFamily }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        byFamily = try container.decodeIfPresent([String: Companions].self, forKey: .byFamily) ?? [:]
    }

    func companions(for family: String) -> Companions? { byFamily[family] }

    private static func companions(in config: ServerConfiguration.Config) -> Companions {
        Companions(
            // A Hugging Face model has no projector file.
            visionProjector: config.modelSource == .local
                ? config.visionProjectorPath.trimmingCharacters(in: .whitespacesAndNewlines) : "",
            draft: config.draftModel.trimmingCharacters(in: .whitespacesAndNewlines),
            draftRevision: config.usesDraftRepository
                ? config.draftRevision.trimmingCharacters(in: .whitespacesAndNewlines) : "",
            loopAdapter: config.loopAdapterPath.trimmingCharacters(in: .whitespacesAndNewlines),
            lora: config.loraPath.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// Remember what an applied configuration pairs its model's family with.
    mutating func record(_ config: ServerConfiguration.Config) {
        guard let family = ModelFamily.key(of: config) else { return }
        byFamily[family] = Self.companions(in: config)
    }

    /// Remember a configuration that predates this memory, without replacing
    /// what is already known about its family.
    mutating func seed(_ config: ServerConfiguration.Config) {
        guard let family = ModelFamily.key(of: config), byFamily[family] == nil else { return }
        byFamily[family] = Self.companions(in: config)
    }

    /// What switching `current` to `family` changes: the family's last files,
    /// or none for a family never applied. Nil when nothing would change.
    struct Restoration: Equatable {
        let visionProjector: String
        let draft: String
        let draftRevision: String
        let loopAdapter: String
        let lora: String
        /// What to tell the user happened.
        let message: String
    }

    /// `a`, `a and b`, `a, b and c`.
    private static func list(_ items: [String]) -> String {
        guard let last = items.last, items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + last
    }

    func restoration(for family: String, current config: ServerConfiguration.Config) -> Restoration? {
        let target = byFamily[family] ?? Companions()
        let oldProjector = config.visionProjectorPath
        // A draft and its revision go together, and are reported as the draft.
        // Local files have no revision, whatever is still saved for the Hub.
        let oldRevision = config.usesDraftRepository ? config.draftRevision : ""
        let oldDraft = [config.draftModel, oldRevision]
        let newDraft = [target.draft, target.draftRevision]
        guard target.visionProjector != oldProjector || newDraft != oldDraft
            || target.loopAdapter != config.loopAdapterPath || target.lora != config.loraPath else { return nil }

        var restored: [String] = []
        var cleared: [String] = []
        for (name, old, new) in [
            ("vision projector", [oldProjector], [target.visionProjector]),
            ("draft", oldDraft, newDraft),
            ("loop adapter", [config.loopAdapterPath], [target.loopAdapter]),
            ("LoRA adapter", [config.loraPath], [target.lora]),
        ] where old != new {
            if new.allSatisfy(\.isEmpty) { cleared.append(name) } else { restored.append(name) }
        }
        var sentences: [String] = []
        if !restored.isEmpty {
            sentences.append("Restored the \(Self.list(restored)) last used with this model.")
        }
        if !cleared.isEmpty {
            let verb = cleared.count == 1 ? "belongs" : "belong"
            sentences.append("Cleared the \(Self.list(cleared)), which \(verb) to the previous model.")
        }
        return Restoration(
            visionProjector: target.visionProjector,
            draft: target.draft,
            draftRevision: target.draftRevision,
            loopAdapter: target.loopAdapter,
            lora: target.lora,
            message: sentences.joined(separator: " ")
        )
    }
}
