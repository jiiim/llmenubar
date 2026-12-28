// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Foundation

// MARK: - Derived state

/// What the files a draft names say about themselves. Reading them touches the
/// disk and runs the `splash` executable, so this is computed off the main
/// thread and held beside the draft rather than recomputed per keystroke.
struct SplashDerivedState: Equatable, Sendable {
    var build: SplashBuild = .unknown
    /// Why the selected executable cannot be used, if it cannot.
    var splashIssue: String?
    /// Why the local model files cannot be served, if they cannot.
    var modelIssue: SplashModel.LocalModelIssue?
    var visionProjectorIssue: String?
    var draftIssue: String?
    /// What a draft folder's `config.json` says of its weights.
    enum DraftQuantization: Equatable, Sendable {
        /// No `quantization_config`: BF16 weights, which every engine takes.
        case none
        /// Meta's packed INT4 assistant of Muse Glimmer, which Splash 1.9.1
        /// loads: `fractional_q4`, 4 bits, groups of 256, packed.
        case packedINT4
        /// Any other quantization, which no Splash release loads in a draft.
        case other
    }
    var draftQuantization = DraftQuantization.none
    var loopAdapterIssue: String?
    var loraIssue: String?
    /// What the engine would fetch from Hugging Face that is not in the cache,
    /// while it works offline: the model, a named draft, a repository's
    /// loop adapter. Each is a message for its field.
    var offlineIssues: [ServerConfiguration.Config.Field: String] = [:]
    var chatTemplateIssue: String?
    /// What `ModelFamily.identity(ofLocalPath:)` read of the local model.
    var localModelIdentity: String?
    /// The installation a start offline with a LoRA adapter or a local draft
    /// would serve as installed, where the build reads them.
    var reusedBase = SplashInstallation.ReusedBase.missing
    /// Whether model-family checks (context limit above 1,010,000 tokens and
    /// Qwen4-only loop adapters) are left to Splash. The launch sets this for a
    /// local model, whose files it does not read on the main queue.
    var leavesModelIdentityToSplash = false

    /// What a field is told when it names something the engine must download
    /// and the setting is to work offline.
    static func offlineMessage(for field: ServerConfiguration.Config.Field) -> String {
        let turnOff = "Work offline is on, and this \(field.offlineSubject) is not downloaded. Turn Work offline off for one start"
        return field == .loopAdapterPath
            ? "\(turnOff), or choose the adapter's folder on this Mac."
            : "\(turnOff)."
    }

    private static let offlineRepairDraftPrefix = "Splash needs "

    /// What the model field and the Work offline switch are told when the model
    /// is cached, but Splash needs its family draft to repair an installation.
    static func offlineRepairMessage(forDraft draft: String) -> String {
        "\(offlineRepairDraftPrefix)\(draft) to repair this model. Turn Work offline off for one start."
    }

    /// The same for the switch itself: what its setting leaves undownloaded.
    var offlineSummary: String? {
        formatOfflineSummary(fields: offlineIssues.keys)
    }

    /// Like `offlineSummary`, ignoring issues for fields `config` no longer uses
    /// while a new derived refresh is in flight.
    func offlineSummary(for config: ServerConfiguration.Config) -> String? {
        formatOfflineSummary(fields: offlineIssues.keys.filter { config.requiresOfflineCache(for: $0) })
    }

    private func formatOfflineSummary<S: Sequence>(fields: S) -> String?
    where S.Element == ServerConfiguration.Config.Field {
        let present = Set(fields)
        if present == [.huggingFaceModel],
           let issue = offlineIssues[.huggingFaceModel],
           issue.hasPrefix(Self.offlineRepairDraftPrefix) {
            return issue
        }
        let order: [ServerConfiguration.Config.Field] = [.huggingFaceModel, .draftModel, .loopAdapterPath]
        let names = order.filter { present.contains($0) }.map(\.offlineSubject)
        guard let last = names.last else { return nil }
        let list = names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last
        return "Work offline is on, and the \(list) \(names.count == 1 ? "is" : "are") not downloaded. Turn Work offline off for one start."
    }

    /// Nothing inspected: no file or executable problem is known.
    static let uninspected = SplashDerivedState()

    /// What the engine would fetch that is not downloaded, while it works
    /// offline. Said only for a build whose offline rules were read
    /// (`SplashBuild.offlineChecksMatch`): for any other, Splash decides, and
    /// a new release is never refused on what this app guessed of it.
    static func offlineIssues(
        for config: ServerConfiguration.Config,
        build: SplashBuild,
        reusedBase: SplashInstallation.ReusedBase? = nil
    ) -> [ServerConfiguration.Config.Field: String] {
        guard config.offline, build.offlineChecksMatch else { return [:] }
        var issues: [ServerConfiguration.Config.Field: String] = [:]
        let cache = config.effectiveModelCacheLocation.path
        let selection = SplashInstallation.selection(for: config)
        let installationLink = selection?.linkPath()
        // From 1.8.1 a start with a local draft or a LoRA adapter serves the
        // model as installed without them, whatever the Hub cache holds.
        let records = build.assemblyRecords
        var installed = installationLink.map { SplashInstallation.hasVerifiedAssembly(at: $0, records: records) } == true
        // Splash serves the base it finds, or refuses the start, without
        // looking in the cache: the model field says what is wrong with it.
        let base = reusedBase ?? SplashInstallation.reusedBase(for: config, build: build)
        let baseDecides = base == .damaged || base == .ambiguous
        if case .verified = base { installed = true }
        // A base Splash finds is the one it serves or sets up again, whether
        // or not the selection itself is installed.
        if base.repairLink != nil { installed = false }
        // A base Splash sets up again is set up from the cache by its own
        // pins and recorded commits, and as the text-only or full
        // installation it is, not as the start asks.
        let cacheLink = base.repairLink ?? installationLink
        let cacheLanguageOnly = base.repairsLanguageOnly ?? config.languageOnly
        let cacheModel = base.repairsModel ?? config.huggingFaceModel
        if config.requiresOfflineCache(for: .huggingFaceModel), !installed, !baseDecides {
            if !ModelCache.holdsModel(
                cacheModel,
                revision: config.revision,
                languageOnly: cacheLanguageOnly,
                installationLink: cacheLink,
                tableRule: build.sharedTableRule,
                records: records,
                projectors: build.projectorPrecisions,
                in: cache
            ) {
                issues[.huggingFaceModel] = offlineMessage(for: .huggingFaceModel)
            } else if let draft = base.missingRepairDraft(
                for: selection, usesBase: !SplashInstallation.installedBases(for: config).isEmpty,
                records: records, in: cache) {
                issues[.huggingFaceModel] = offlineRepairMessage(forDraft: draft)
            }
        }
        // A blank draft is the engine's own choice, which is not known here.
        if config.requiresOfflineCache(for: .draftModel),
           !installed, !baseDecides,
           !ModelCache.holdsDraft(
            config.draftModel,
            revision: config.draftRevision,
            installationLink: cacheLink,
            records: records,
            in: cache
           ) {
            issues[.draftModel] = offlineMessage(for: .draftModel)
        }
        if config.requiresOfflineCache(for: .loopAdapterPath),
           !ModelCache.holdsLoopAdapter(config.loopAdapterPath, in: cache) {
            issues[.loopAdapterPath] = offlineMessage(for: .loopAdapterPath)
        }
        return issues
    }

    /// Runs the Splash at a path and reports what it is.
    typealias SplashInspector = @Sendable (String) -> (build: SplashBuild, issue: String?)

    /// Read everything `config` names. Blocks; call it off the main thread.
    /// `inspecting` runs the Splash the configuration names; a test passes a
    /// stub so the verdict does not follow the Splash installed on the machine.
    static func compute(
        for config: ServerConfiguration.Config,
        inspecting inspect: SplashInspector = { inspectSplash(atPath: $0) }
    ) -> SplashDerivedState {
        var state = SplashDerivedState()

        if config.hasSplash {
            (state.build, state.splashIssue) = inspect(config.splashPath)
        }

        if !config.chatTemplatePath.isEmpty {
            let path = PathText.expandingTilde(config.chatTemplatePath)
            if !FileManager.default.isReadableRegularFile(atPath: path) {
                state.chatTemplateIssue = "Choose a readable chat template file."
            }
        }

        if PathText.isAbsolute(config.loopAdapterPath) {
            let path = PathText.expandingTilde(config.loopAdapterPath)
            var isDirectory: ObjCBool = false
            if !(FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue) {
                state.loopAdapterIssue = "Choose the folder of a loop adapter."
            } else if let missing = SplashOptionValues.loopAdapterFiles.first(where: {
                !FileManager.default.isReadableRegularFile(atPath: (path as NSString).appendingPathComponent($0))
            }) {
                state.loopAdapterIssue = "Choose a folder that holds \(missing), such as default_t3."
            }
        }

        if PathText.isAbsolute(config.loraPath) {
            let path = PathText.expandingTilde(config.loraPath)
            var isDirectory: ObjCBool = false
            if !(FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue) {
                state.loraIssue = "Choose the folder of a LoRA adapter."
            } else if let missing = SplashOptionValues.loraFiles.first(where: {
                !FileManager.default.isReadableRegularFile(atPath: (path as NSString).appendingPathComponent($0))
            }) {
                state.loraIssue = "Choose a folder that holds \(missing)."
            }
        }

        // Found once: a base's files are read to compare their content.
        if config.startsOffline(process: ProcessInfo.processInfo.environment), state.build.offlineChecksMatch {
            state.reusedBase = SplashInstallation.reusedBase(for: config, build: state.build)
        }
        state.offlineIssues = offlineIssues(for: config, build: state.build, reusedBase: state.reusedBase)

        if PathText.isAbsolute(config.draftModel) {
            let path = PathText.expandingTilde(config.draftModel)
            var isDirectory: ObjCBool = false
            if !(FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue) {
                state.draftIssue = "Choose the folder of a DFlash2 draft."
            } else {
                state.draftQuantization = Self.draftQuantization(inFolder: path)
            }
        } else if config.usesDraftRepository {
            // A repository's draft is read from the cache where the cache is
            // what Splash starts from: at a pinned commit, or offline, by
            // `--offline` or `HF_HUB_OFFLINE`: from the installation when it
            // verifies, else from the commit it recorded when it recorded
            // one, else from the branch. Any other start fetches the
            // branch's latest, which the cache may not hold, and Splash decides.
            let repository = config.draftModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let offline = config.startsOffline(process: ProcessInfo.processInfo.environment)
            // The base Splash sets up again keeps the draft it recorded.
            let link = offline
                ? state.reusedBase.repairLink ?? SplashInstallation.selection(for: config)?.linkPath() : nil
            // An installation that verifies is started as it is, with the
            // draft it holds, whatever the configured cache has since gained.
            if offline, let installed = Self.installedDraftConfig(for: config, build: state.build, reusedBase: state.reusedBase) {
                state.draftQuantization = Self.draftQuantization(configPath: installed)
            } else if SplashModel.isRepositoryID(repository), ModelCache.isCommitHash(config.draftRevision) || offline,
                      let file = ModelCache.cachedFile(
                        "config.json", of: repository, revision: config.draftRevision,
                        installationLink: link, records: state.build.assemblyRecords,
                        in: config.effectiveModelCacheLocation.path
                      ) {
                state.draftQuantization = Self.draftQuantization(configPath: file)
            }
        }
        guard config.modelSource == .local else { return state }
        if config.hasModel {
            if case .failure(let issue) = SplashModel.inspectLocalModel(atPath: config.modelPath) {
                state.modelIssue = issue
            }
            state.localModelIdentity = ModelFamily.identity(ofLocalPath: config.modelPath)
        }
        if !config.visionProjectorPath.isEmpty, !config.languageOnly {
            let path = PathText.expandingTilde(config.visionProjectorPath)
            if !FileManager.default.isReadableRegularFile(atPath: path) {
                state.visionProjectorIssue = "Choose a readable GGUF vision projector file."
            } else if !SplashModel.hasGGUFMagic(atPath: path) {
                state.visionProjectorIssue = "That file is not a GGUF."
            }
        }
        return state
    }

    /// The `draft/config.json` of the installation an offline start is served
    /// from, when one verifies: the selection itself, or from Splash 1.8.1 the
    /// installed base a start with a LoRA adapter or a local draft reuses
    /// (`SplashInstallation.installedBases`). Touches the disk.
    static func installedDraftConfig(
        for config: ServerConfiguration.Config, build: SplashBuild, reusedBase: SplashInstallation.ReusedBase
    ) -> String? {
        // Only for a release whose installation layout was read.
        guard build.offlineChecksMatch else { return nil }
        let records = build.assemblyRecords
        var links: [String] = []
        if let selection = SplashInstallation.selection(for: config),
           selection.hasVerifiedAssembly(records: records), let link = selection.linkPath() {
            links.append(link)
        }
        if let link = reusedBase.link { links.append(link) }
        return links
            .map { (SplashInstallation.assemblyFolder(of: $0, records: records) as NSString).appendingPathComponent("draft/config.json") }
            .first { FileManager.default.fileExists(atPath: $0) }
    }

    /// What the `config.json` in a draft's folder says of its quantization,
    /// by the test of Splash 1.9.1's installer (`install/components.py`): a
    /// `quantization_config` of `fractional_q4` with 4 bits, groups of 256 and
    /// the packed format, or none. A folder without a readable configuration
    /// holds BF16 weights as far as this can tell.
    static func draftQuantization(inFolder path: String) -> DraftQuantization {
        draftQuantization(configPath: (path as NSString).appendingPathComponent("config.json"))
    }

    /// The same for the `config.json` at `configPath`.
    static func draftQuantization(configPath: String) -> DraftQuantization {
        guard let data = FileManager.default.contents(atPath: configPath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let quantization = json["quantization_config"], !(quantization is NSNull)
        else { return .none }
        guard let table = quantization as? [String: Any],
              table["quant_method"] as? String == "fractional_q4",
              (table["bits"] as? NSNumber)?.doubleValue == 4,
              (table["group_size"] as? NSNumber)?.doubleValue == 256,
              table["format"] == nil || table["format"] is NSNull || table["format"] as? String == "packed"
        else { return .other }
        return .packedINT4
    }

    /// Run the executable at `path` and report what it is, with the reason it
    /// cannot be used when it cannot. Blocks; call it off the main thread.
    static func inspectSplash(atPath path: String) -> (build: SplashBuild, issue: String?) {
        let launcher: SplashLauncher
        switch SplashLauncher.resolve(path: path) {
        case .failure(let issue): return (.unknown, issue.message)
        case .success(let resolved): launcher = resolved
        }
        let build = SplashBuild.inspecting(launcher: launcher)
        switch build.identity {
        case .unknown: return (build, "This file could not be run.")
        case .notSplash: return (build, "Choose splash, not another executable.")
        case .splash: return (build, nil)
        }
    }
}

// MARK: - Validation

extension ServerConfiguration.Config {
    /// The Hugging Face cache folder Splash uses for this configuration.
    /// `modelCacheDirectory` is only passed to Splash when serving a Hugging Face
    /// model; for a local model, Splash uses its environment or Hugging Face's
    /// default cache.
    var effectiveModelCacheLocation: ModelCache.Location {
        effectiveModelCacheLocation(process: ProcessInfo.processInfo.environment)
    }

    /// The same, with the environment the app inherited given explicitly.
    func effectiveModelCacheLocation(process: [String: String]) -> ModelCache.Location {
        ModelCache.effectiveLocation(
            setting: modelSource == .huggingFace ? modelCacheDirectory : "",
            environmentText: environment,
            process: process
        )
    }

    /// Whether Splash starts offline: `--offline`, or `HF_HUB_OFFLINE` set to
    /// 1, on, yes or true in its environment, as the launcher reads it. The
    /// environment setting is merged over what the app inherited.
    func startsOffline(process: [String: String]) -> Bool {
        if offline { return true }
        var variables = process
        for assignment in EnvironmentText.parse(environment) { variables[assignment.name] = assignment.value }
        return ["1", "ON", "YES", "TRUE"].contains(variables["HF_HUB_OFFLINE"]?.uppercased() ?? "")
    }

    /// Whether `field` currently names a Hugging Face download whose cached
    /// files `offline` requires.
    func requiresOfflineCache(for field: Field) -> Bool {
        switch field {
        case .huggingFaceModel:
            return modelSource == .huggingFace && HubModelFiles.parse(huggingFaceModel) != nil
        case .draftModel:
            return usesDraftRepository
                && SplashModel.isRepositoryID(draftModel.trimmingCharacters(in: .whitespacesAndNewlines))
        case .loopAdapterPath:
            return SplashOptionValues.isHubLoopAdapter(loopAdapterPath)
        default:
            return false
        }
    }

    /// Identifies the field an error belongs to, so Settings can place a message
    /// next to the control that produced it. A typed enum rather than bare
    /// strings: a mismatch between the validator's key and the row's key would
    /// otherwise just silently hide the error.
    enum Field: String, CaseIterable, Hashable {
        case splashPath
        case huggingFaceModel, modelPath, localModelName, visionProjectorPath, draftModel, loopAdapterPath, loraPath, revision, draftRevision
        case languageOnly, offline
        case modelCacheDirectory, chatTemplatePath
        case host, port, allowedHosts, allowedOrigins, chatPageEnabled, apiKey, huggingFaceToken
        case maxMemory, maxContext, pleMemory, pleFileCache, expertMemory, expertFileCache, sparseKVMemory, idleRelease
        case weights, kvFormat, stateFormat, activations, cachedStates, disableANE, recalibrateANE
        case maxCacheDisk, maxCacheDiskWrites, cacheHistorySpacing, persistentCache, cacheDirectory
        case servedModelNames, announceServedName, reasoningEffort, thinkingTokenBudget, thinkingEndText, strictThinking
        case maxRequestSize, maxImagePixels, requestTimeout, shutdownTimeout, queueSize, maxConcurrentRequests, decodeShare, decodeGap, gpuShare
        case samplingTemperature, samplingTopP, samplingTopK, samplingMinP
        case samplingPresencePenalty, samplingFrequencyPenalty, samplingRepetitionPenalty
        case verifyRows, allowIdleSleep
        case logPath, logMaxSizeMB, environment
    }

    /// What is wrong with the draft's quantization, as read from its
    /// `config.json`: the folder's, or the cached repository's.
    private func draftQuantizationIssue(_ derived: SplashDerivedState) -> String? {
        switch derived.draftQuantization {
        case .none:
            return nil
        case .packedINT4:
            if !derived.build.supportsQuantizedDraft {
                return "This engine loads a BF16 draft only. Update the engine to Splash 1.9.1 or later, or choose a BF16 draft."
            }
            // Splash refuses it when it loads the model.
            if !derived.leavesModelIdentityToSplash,
               !ModelFamily.allowsMuseGlimmerOnly(self, localIdentity: derived.localModelIdentity) {
                return "A quantized draft runs on a Muse Glimmer model only. Choose a BF16 draft."
            }
            return nil
        case .other:
            // An engine before 1.9.1 tests the weights alone, and a later
            // release may take another quantization, so only a release whose
            // installer was read is sure.
            if derived.build.isAtLeast(SplashBuild.quantizedDraftRelease), derived.build.offlineChecksMatch {
                return "Splash loads a BF16 draft, or Meta's packed INT4 draft on Muse Glimmer. This draft holds another quantization. Choose a BF16 draft."
            }
            return nil
        }
    }

    /// Every field the draft gets wrong, with the message for each. Empty means
    /// the draft can be applied and launched.
    func validationErrors(
        derived: SplashDerivedState = .uninspected,
        process: [String: String] = ProcessInfo.processInfo.environment
    ) -> [Field: String] {
        var errors: [Field: String] = [:]
        func fail(_ field: Field, _ message: String) {
            if errors[field] == nil { errors[field] = message }
        }

        // Splash.
        if !hasSplash {
            fail(.splashPath, "Choose the splash executable.")
        } else if !PathText.isAbsolute(splashPath) {
            fail(.splashPath, "Choose the executable with the Choose button.")
        } else if let issue = derived.splashIssue {
            fail(.splashPath, issue)
        }

        // Model.
        switch modelSource {
        case .huggingFace:
            if huggingFaceModel.isEmpty {
                fail(.huggingFaceModel, "Enter a model as owner/repo or owner/repo:VARIANT.")
            } else if !SplashModel.isModelID(huggingFaceModel) {
                fail(.huggingFaceModel, "Use owner/repo or owner/repo:VARIANT, such as unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M.")
            }
        case .local:
            if modelPath.isEmpty {
                fail(.modelPath, "Choose a GGUF file, or the folder of a model.")
            } else if !PathText.isAbsolute(modelPath) {
                fail(.modelPath, "Choose the model with the Choose button.")
            } else if let issue = derived.modelIssue {
                fail(.modelPath, issue.message)
            }
            if !localModelName.isEmpty, !SplashModel.isModelID(localModelName) {
                fail(.localModelName, "Use a name such as local/my-model, or local/my-model:Q4 with a variant.")
            }
            if !languageOnly, !visionProjectorPath.isEmpty {
                if !PathText.isAbsolute(visionProjectorPath) {
                    fail(.visionProjectorPath, "Choose the projector with the Choose button.")
                } else if let issue = derived.visionProjectorIssue {
                    fail(.visionProjectorPath, issue)
                }
            }
        }
        if !draftModel.isEmpty {
            if PathText.isAbsolute(draftModel) {
                if let issue = derived.draftIssue {
                    fail(.draftModel, issue)
                } else if let issue = draftQuantizationIssue(derived) {
                    fail(.draftModel, issue)
                }
            } else if modelSource == .local {
                fail(.draftModel, "Choose the draft folder with the Choose button.")
            } else if !SplashModel.isRepositoryID(draftModel) {
                fail(.draftModel, "Enter a draft as owner/repo or choose its folder.")
            } else if let issue = draftQuantizationIssue(derived) {
                fail(.draftModel, issue)
            }
        }
        if !loopAdapterPath.isEmpty {
            if !derived.leavesModelIdentityToSplash,
               !ModelFamily.allowsLoopAdapter(self, localIdentity: derived.localModelIdentity) {
                // Splash refuses it when it loads the model, after downloading
                // and preparing it.
                fail(.loopAdapterPath, "A loop adapter runs on a Qwen4-35B-A3B model only. Choose one, or use None.")
            } else if PathText.isAbsolute(loopAdapterPath) {
                if let issue = derived.loopAdapterIssue { fail(.loopAdapterPath, issue) }
            } else if !SplashOptionValues.isHubLoopAdapter(loopAdapterPath) {
                fail(.loopAdapterPath, "Enter an adapter as owner/repo:folder or choose its folder.")
            } else if derived.build.supports("--loop-adapter"), !derived.build.supportsHubLoopAdapter {
                // An engine without the option at all is told so below.
                fail(.loopAdapterPath, "This engine takes a loop adapter folder only. Update the engine, or choose the folder.")
            }
        }
        if !loraPath.isEmpty {
            // Splash refuses one on these families when it prepares the model,
            // after the download: no layout of theirs takes an adapter.
            let refusing = derived.leavesModelIdentityToSplash ? nil
                : ModelFamily.isMistral5(self, localIdentity: derived.localModelIdentity) ? "Mistral 5 Nano"
                : ModelFamily.isInkling(self, localIdentity: derived.localModelIdentity) ? "Inkling 2"
                : nil
            if let refusing {
                fail(.loraPath, "Splash applies no LoRA adapter to \(refusing). Choose another model, or use None.")
            } else if !PathText.isAbsolute(loraPath) {
                fail(.loraPath, "Choose the adapter's folder with the Choose button.")
            } else if let issue = derived.loraIssue {
                fail(.loraPath, issue)
            }
        }
        // Splash looks for the base whichever way it starts offline.
        switch derived.reusedBase {
        case .ambiguous:
            fail(.huggingFaceModel, "Two installed models have this ID in different capitalization, and Splash cannot choose. Enter the ID as it was installed.")
        case .damaged:
            fail(.huggingFaceModel, "This model is installed, but a file of it is missing or changed, and a start offline with a LoRA adapter or a local draft serves it as installed. Start once without working offline to repair it.")
        case .verified, .missing, .repairable:
            break
        }
        if offline {
            for (field, message) in derived.offlineIssues where requiresOfflineCache(for: field) {
                fail(field, message)
            }
        }
        func checkRevision(_ value: String, field: Field) {
            if value.contains(where: \.isWhitespace) || value.hasPrefix("-") {
                fail(field, "Enter a branch, tag or commit.")
            }
        }
        if modelSource == .huggingFace { checkRevision(revision, field: .revision) }
        if usesDraftRepository { checkRevision(draftRevision, field: .draftRevision) }

        // Network and access.
        let address = ListenAddress(host)
        if address.kind == .unixSocket {
            // A path may hold spaces, and it names no port.
            if let issue = address.socketIssue {
                fail(.host, issue)
            } else if let path = address.socketPath {
                var isDirectory: ObjCBool = false
                let folder = (path as NSString).deletingLastPathComponent
                if !(FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory) && isDirectory.boolValue) {
                    fail(.host, "The folder for the socket does not exist: \(folder).")
                } else if !derived.build.supportsUnixSocket {
                    fail(.host, "This engine cannot listen on a UNIX socket. Update Splash to 1.7.0 or later.")
                }
            }
        } else if address.configured.isEmpty {
            fail(.host, "Enter an address, such as 127.0.0.1 or 0.0.0.0.")
        } else if address.configured.contains(where: \.isWhitespace) {
            fail(.host, "An address cannot contain spaces.")
        } else if address.isIPv6, !ListenAddress.acceptsIPv6 {
            fail(.host, "Splash listens on IPv4 addresses only. Use an address such as 127.0.0.1 or 0.0.0.0.")
        } else if !address.isWellFormed {
            if address.configured.contains(":") {
                fail(.host, "Enter the address without a port. The port is set below.")
            } else {
                fail(.host, "Use an IPv4 address or a host name of letters, digits, dots and hyphens.")
            }
        }
        if !(ConfigurationLimits.minPort(for: address)...ConfigurationLimits.maxPort).contains(port) {
            fail(.port, ConfigurationLimits.minPort(for: address) == ConfigurationLimits.minPortOnEveryAddress
                ? "Use a port from \(ConfigurationLimits.minPortOnEveryAddress) to \(ConfigurationLimits.maxPort)."
                : "Use a port from \(ConfigurationLimits.minPort) to \(ConfigurationLimits.maxPort), or from 1 with the address 0.0.0.0.")
        }
        for origin in SplashOptionValues.items(allowedOrigins) where !SplashOptionValues.isOrigin(origin) {
            fail(.allowedOrigins, "“\(origin)” is not an origin such as http://localhost:3000.")
        }
        // Splash compares each name with the Host header, which has no port, path
        // or spaces; a leading dash would be read as an option.
        for name in SplashOptionValues.items(allowedHosts)
        where name.hasPrefix("-") || name.contains("/") || !ListenAddress(name).isAllowedHostName {
            fail(.allowedHosts, "“\(name)” is not a host name. Give the name alone, without a port.")
        }
        if !apiKey.isEmpty, apiKey.unicodeScalars.contains(where: { $0.value <= 32 || $0.value >= 127 }) {
            fail(.apiKey, "A key can use only visible ASCII characters, with no spaces.")
        }
        if !huggingFaceToken.isEmpty, huggingFaceToken.unicodeScalars.contains(where: { $0.value <= 32 || $0.value >= 127 }) {
            fail(.huggingFaceToken, "A token can use only visible ASCII characters, with no spaces.")
        }

        // Memory and context.
        check(maxMemory, .maxMemory, "Use auto, or a size such as 28G.", &errors) {
            SplashOptionValues.isAuto($0) || SplashOptionValues.byteCount($0) != nil
        }
        // The engine takes 1024K from Splash 1.7.6, but a model serves up to
        // its own limit: Qwen4-35B-A3B, Muse Glimmer and Mistral 5 Nano
        // 1,048,576 tokens, the others 1,010,000.
        let spacingCeiling = SplashOptionValues.maximumContextTokens(for: derived.build)
        let contextCeiling = derived.leavesModelIdentityToSplash
            || ModelFamily.isQwen4(self, localIdentity: derived.localModelIdentity)
            || ModelFamily.isMuseGlimmer(self, localIdentity: derived.localModelIdentity)
            || ModelFamily.isMistral5(self, localIdentity: derived.localModelIdentity)
            ? spacingCeiling : SplashOptionValues.previousMaximumContextTokens
        check(maxContext, .maxContext, "Use auto, or a token count up to \(contextCeiling) such as 100K or 1M.", &errors) {
            SplashOptionValues.isAuto($0) || SplashOptionValues.contextTokens($0, maximum: contextCeiling) != nil
        }
        check(pleMemory, .pleMemory, "Use auto, off, or a size such as 2G.", &errors) {
            SplashOptionValues.isAuto($0) || $0.lowercased() == "off" || SplashOptionValues.byteCount($0) != nil
        }
        if kvFormat == .nvfp4 {
            if !derived.build.supportsNVFP4KV {
                fail(.kvFormat, "This engine has no 4-bit KV cache. Update the engine, or choose another KV cache.")
            } else if !derived.leavesModelIdentityToSplash,
                      !ModelFamily.allowsLoopAdapter(self, localIdentity: derived.localModelIdentity) {
                // Splash refuses it when it starts the model.
                fail(.kvFormat, "The 4-bit (NVFP4) KV cache runs on a Qwen4-35B-A3B model only. Choose another KV cache.")
            }
        }
        // Muse Glimmer's 4-bit format, from Splash 1.9.1: the help's values
        // decide whether the engine has it.
        if kvFormat == .q4gs32zpf16 {
            if !derived.build.supportsQ4KV {
                fail(.kvFormat, "This engine has no 4-bit KV cache for Muse Glimmer. Update the engine to Splash 1.9.1 or later, or choose another KV cache.")
            } else if !derived.leavesModelIdentityToSplash,
                      !ModelFamily.allowsMuseGlimmerOnly(self, localIdentity: derived.localModelIdentity) {
                // Splash refuses it when it starts the model.
                fail(.kvFormat, "The 4-bit (INT4) KV cache runs on a Muse Glimmer model only. Choose another KV cache.")
            }
        }
        check(expertMemory, .expertMemory, "Use auto, off, or a size such as 16G.", &errors) {
            SplashOptionValues.isAuto($0) || $0.lowercased() == "off" || SplashOptionValues.byteCount($0) != nil
        }
        check(sparseKVMemory, .sparseKVMemory, "Use auto, or a size such as 1200M.", &errors) {
            SplashOptionValues.isAuto($0) || SplashOptionValues.byteCount($0) != nil
        }
        check(idleRelease, .idleRelease, "Use off, or a duration such as 30m, 2h or 600.", &errors) {
            $0.lowercased() == "off" || SplashOptionValues.seconds($0) != nil
        }

        // SSD cache.
        check(maxCacheDisk, .maxCacheDisk, "Use auto, 0 to turn it off, or a size such as 16G.", &errors) {
            SplashOptionValues.isAuto($0) || SplashOptionValues.plainWholeNumber($0) == "0" || SplashOptionValues.byteCount($0) != nil
        }
        if usesSSDCache {
            check(maxCacheDiskWrites, .maxCacheDiskWrites, "Use 0 for no limit, or a size such as 200G.", &errors) {
                SplashOptionValues.plainWholeNumber($0) == "0" || SplashOptionValues.byteCount($0) != nil
            }
            check(cacheHistorySpacing, .cacheHistorySpacing, "SSD cache history spacing must be 4K to \(spacingCeiling) tokens, such as 8K or 16K.", &errors) {
                SplashOptionValues.cacheHistorySpacing($0, maximum: spacingCeiling) != nil
            }
            if persistentCache, !cacheDirectory.isEmpty, !PathText.isAbsolute(cacheDirectory) {
                fail(.cacheDirectory, "Choose the folder with the Choose button.")
            }
        }

        // Where Hugging Face models download.
        if modelSource == .huggingFace, !modelCacheDirectory.isEmpty {
            let path = PathText.expandingTilde(modelCacheDirectory)
            var isDirectory: ObjCBool = false
            if !PathText.isAbsolute(modelCacheDirectory) {
                fail(.modelCacheDirectory, "Choose the folder with the Choose button.")
            } else if ModelCache.freeBytes(at: path) == nil {
                // Working offline, an installed model starts without the
                // cache; one that needs it is named by the offline check.
                if !startsOffline(process: process) {
                    fail(.modelCacheDirectory, "That folder's disk is not connected.")
                }
            } else if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) {
                if !isDirectory.boolValue {
                    fail(.modelCacheDirectory, "Choose a folder, not a file.")
                } else if !FileManager.default.isWritableFile(atPath: path) {
                    fail(.modelCacheDirectory, "That folder cannot be written to.")
                }
            }
        }

        // The chat template that replaces the model's own.
        if !chatTemplatePath.isEmpty {
            if !PathText.isAbsolute(chatTemplatePath) {
                fail(.chatTemplatePath, "Choose the template with the Choose button.")
            } else if let issue = derived.chatTemplateIssue {
                fail(.chatTemplatePath, issue)
            }
        }

        // API.
        for name in SplashOptionValues.items(servedModelNames) where !SplashOptionValues.isModelAlias(name) {
            fail(.servedModelNames, "“\(name)” cannot be a model name: no spaces or URL characters.")
        }
        check(thinkingTokenBudget, .thinkingTokenBudget, "Use a whole number of tokens.", &errors) {
            SplashOptionValues.nonnegativeInteger($0) != nil
        }
        // Splash stops the start of a model whose thinking end text does not end
        // with the close of its thinking. </think> stands for every model's close;
        // a model's own, Inkling's <|end_message|>, Muse Glimmer's <|eom|> or
        // Mistral 5 Nano's [/THINK], also ends it (`think_close`, whose token
        // `thinking_end_tokens` wants last). How many tokens the text takes only
        // the tokenizer says.
        if !thinkingEndText.isEmpty {
            let text = SplashOptionValues.withoutTrailingWhitespace(thinkingEndText)
            // A launch has not read a local model's folder, so it may be of any family.
            var closes: [String] = []
            if ModelFamily.isInkling(self, localIdentity: derived.localModelIdentity)
                || derived.leavesModelIdentityToSplash { closes.append("<|end_message|>") }
            if ModelFamily.isMuseGlimmer(self, localIdentity: derived.localModelIdentity)
                || derived.leavesModelIdentityToSplash { closes.append("<|eom|>") }
            if ModelFamily.isMistral5(self, localIdentity: derived.localModelIdentity)
                || derived.leavesModelIdentityToSplash { closes.append("[/THINK]") }
            if !text.hasSuffix("</think>"), !closes.contains(where: text.hasSuffix) {
                let names = ["</think>"] + closes
                let list = names.count == 1 ? names[0]
                    : names.dropLast().joined(separator: ", ") + " or " + names[names.count - 1]
                fail(.thinkingEndText, "The text must end with \(list).")
            }
        }

        // Requests.
        check(maxRequestSize, .maxRequestSize, "Use a size such as 128M.", &errors) {
            SplashOptionValues.byteCount($0) != nil
        }
        check(maxImagePixels, .maxImagePixels,
              "Use a number from \(SplashOptionValues.imagePixelRange.lowerBound) to \(SplashOptionValues.imagePixelRange.upperBound).",
              &errors) {
            SplashOptionValues.pythonInteger($0).map(SplashOptionValues.imagePixelRange.contains) ?? false
        }
        check(requestTimeout, .requestTimeout, "Use a duration such as 30m, 2h or 3600.", &errors) {
            SplashOptionValues.seconds($0) != nil
        }
        // Before Splash 1.8.2 an engine refuses 0 and off, so the message does not offer them.
        let stopGraceMessage = derived.build.supportsImmediateShutdown
            ? "Use off, 0, or a duration up to 15 seconds, such as 2.5s."
            : "Use a duration above 0 up to 15 seconds, such as 2.5s."
        check(shutdownTimeout, .shutdownTimeout, stopGraceMessage, &errors) {
            SplashOptionValues.isShutdownTimeout($0)
        }
        // Before Splash 1.9.0 an engine refuses auto, so the message does not offer it.
        // From Splash 1.9.3 it takes at most 3000, and a start with more is refused.
        let queueSizeAuto = derived.build.supportsQueueSizeAuto
        let queueSizeMaximum = derived.build.queueSizeMaximum
        let queueSizeNumbers = queueSizeMaximum.map { "a whole number from 1 to \($0)" } ?? "a whole number greater than 0"
        check(queueSize, .queueSize,
              queueSizeAuto ? "Use auto, or \(queueSizeNumbers)." : "Use \(queueSizeNumbers).",
              &errors) {
            if SplashOptionValues.isAutoQueueSize($0) { return true }
            guard let requests = SplashOptionValues.pythonInteger($0), requests > 0 else { return false }
            return queueSizeMaximum.map { requests <= $0 } ?? true
        }
        let concurrentRange = derived.build.concurrentRequestRange
        check(maxConcurrentRequests, .maxConcurrentRequests, "Use a whole number from \(concurrentRange.lowerBound) to \(concurrentRange.upperBound).", &errors) {
            SplashOptionValues.pythonInteger($0).map(concurrentRange.contains) ?? false
        }
        check(decodeShare, .decodeShare, "Use a number such as 0.5.", &errors) {
            SplashOptionValues.nonnegativeDecimal($0) != nil
        }
        let gapRange = derived.build.decodeGapRange
        check(decodeGap, .decodeGap, "Use whole milliseconds from \(gapRange.lowerBound) to \(gapRange.upperBound).", &errors) {
            SplashOptionValues.pythonInteger($0).map(gapRange.contains) ?? false
        }
        check(gpuShare, .gpuShare, "Use a whole percent from \(SplashOptionValues.gpuShareRange.lowerBound) to \(SplashOptionValues.gpuShareRange.upperBound).", &errors) {
            SplashOptionValues.pythonInteger($0).map(SplashOptionValues.gpuShareRange.contains) ?? false
        }
        // An engine without the option is reported with the other options it lacks.
        if pleFileCache == .auto, derived.build.supports("--ple-file-cache"), !derived.build.supportsPLEFileCacheAuto {
            fail(.pleFileCache, "This engine takes on or off. Update the engine to Splash 1.8.1 or later, or choose another.")
        }
        if strictThinking == .auto || strictThinking == .off, derived.build.supports("--strict-thinking"),
           !derived.build.supportsStrictThinkingValues {
            fail(.strictThinking, "This engine takes the option alone, which holds every request. Update the engine to Splash 1.8.1 or later, or choose Always or Engine default.")
        }

        if SplashOptionValues.isAutoQueueSize(queueSize), derived.build.supports("--queue-size"),
           !derived.build.supportsQueueSizeAuto {
            fail(.queueSize, "This engine takes a number of requests only. Update the engine to Splash 1.9.0 or later, or enter a number such as 32.")
        }

        if SplashOptionValues.isImmediateShutdown(shutdownTimeout), derived.build.supports("--shutdown-timeout"),
           !derived.build.supportsImmediateShutdown {
            fail(.shutdownTimeout, "This engine cannot start with 0 or off. Update the engine to Splash 1.8.2 or later, or use a duration above 0, such as 1.")
        }

        if recalibrateANE, disableANE {
            fail(.recalibrateANE, "The Neural Engine is off, so there is nothing to calibrate. Turn off “Prefill on the GPU alone” or this.")
        }
        for parameter in Self.samplingParameters {
            if let issue = samplingIssue(parameter) { fail(parameter.field, issue) }
        }

        // Diagnostics.
        if logPath.isEmpty || !PathText.isAbsolute(logPath) {
            fail(.logPath, "Choose a folder for the log.")
        }
        if !(ConfigurationLimits.minLogSizeMB...ConfigurationLimits.maxLogSizeMB).contains(logMaxSizeMB) {
            fail(.logMaxSizeMB, "Use a size from \(ConfigurationLimits.minLogSizeMB) to \(ConfigurationLimits.maxLogSizeMB) MB.")
        }

        if let message = EnvironmentText.firstError(in: environment) {
            fail(.environment, message)
        }

        // Options the selected Splash does not take. Only a set option is
        // reported; an option left at Splash's default costs nothing.
        for (field, flag) in setOptions() where !derived.build.supports(flag) {
            fail(field, "This engine has no \(flag) option. Update the engine, or clear this setting.")
        }
        return errors
    }

    /// The first error in the order a launch would meet it, for the message a
    /// refused start shows.
    func firstValidationError(
        derived: SplashDerivedState = .uninspected,
        process: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        let errors = validationErrors(derived: derived, process: process)
        return Field.allCases.lazy.compactMap { errors[$0] }.first
    }

    private func check(
        _ text: String,
        _ field: Field,
        _ message: String,
        _ errors: inout [Field: String],
        accepts: (String) -> Bool
    ) {
        guard !text.isEmpty, !accepts(text), errors[field] == nil else { return }
        errors[field] = message
    }

    /// The options of `serve` this configuration sets, with the field each came
    /// from. Mirrors every variable flag `SplashCommand.arguments` emits so no
    /// option can fall out of the capability check unnoticed.
    func setOptions() -> [(Field, String)] {
        var options: [(Field, String)] = []
        func add(_ field: Field, _ flag: String, when isSet: Bool) {
            if isSet { options.append((field, flag)) }
        }
        func hasText(_ text: String) -> Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        add(.revision, "--revision", when: modelSource == .huggingFace && !revision.isEmpty)
        add(.modelPath, "--model-dir", when: modelSource == .local)
        add(.visionProjectorPath, "--mmproj", when: modelSource == .local && !languageOnly && !visionProjectorPath.isEmpty)
        add(.draftModel, "--draft-model", when: !draftModel.isEmpty)
        add(.draftRevision, "--draft-revision", when: usesDraftRepository && hasText(draftRevision))
        add(.loopAdapterPath, "--loop-adapter", when: !loopAdapterPath.isEmpty)
        add(.loraPath, "--lora", when: !loraPath.isEmpty)
        add(.languageOnly, "--language-only", when: languageOnly)
        add(.offline, "--offline", when: offline)

        add(.allowedHosts, "--allowed-host", when: !SplashOptionValues.items(allowedHosts).isEmpty)
        add(.allowedOrigins, "--allowed-origin", when: !SplashOptionValues.items(allowedOrigins).isEmpty)
        add(.chatPageEnabled, "--no-webui", when: !chatPageEnabled)

        add(.maxMemory, "--max-memory", when: hasText(maxMemory))
        add(.maxContext, "--max-context", when: hasText(maxContext))
        add(.pleMemory, "--ple-memory", when: hasText(pleMemory))
        add(.pleFileCache, "--ple-file-cache", when: pleFileCache != .standard)
        add(.expertMemory, "--expert-memory", when: hasText(expertMemory))
        add(.expertFileCache, "--expert-file-cache", when: expertFileCache != .standard)
        add(.sparseKVMemory, "--sparse-kv-memory", when: hasText(sparseKVMemory))
        add(.weights, "--weights", when: weights != .standard)
        add(.kvFormat, "--kv-format", when: kvFormat != .standard)
        add(.stateFormat, "--state-format", when: stateFormat != .standard)
        add(.cachedStates, "--cached-states", when: cachedStates != .standard)
        add(.idleRelease, "--idle-release", when: hasText(idleRelease))
        add(.disableANE, "--disable-ane", when: disableANE)
        add(.recalibrateANE, "--recalibrate-ane", when: recalibrateANE)
        add(.activations, "--activations", when: activations != .standard)

        add(.maxCacheDisk, "--max-cache-disk", when: hasText(maxCacheDisk))
        add(.maxCacheDiskWrites, "--max-cache-disk-writes", when: usesSSDCache && hasText(maxCacheDiskWrites))
        add(.cacheHistorySpacing, "--cache-history-spacing", when: usesSSDCache && hasText(cacheHistorySpacing))
        add(.persistentCache, "--persistent-cache", when: usesSSDCache && persistentCache)
        add(.cacheDirectory, "--cache-dir", when: usesSSDCache && persistentCache && !cacheDirectory.isEmpty)

        let hasAliases = !SplashOptionValues.items(servedModelNames).isEmpty
        add(.servedModelNames, "--served-model-name", when: hasAliases)
        add(.announceServedName, "--announce-served-name", when: announceServedName && hasAliases)
        add(.reasoningEffort, "--reasoning-effort",
            when: reasoningEffort != .modelDefault && reasoningScope == .everyRequest)
        add(.reasoningEffort, "--default-reasoning-effort",
            when: reasoningEffort != .modelDefault && reasoningScope == .requestsWithoutOne)
        add(.thinkingTokenBudget, "--thinking-token-budget", when: hasText(thinkingTokenBudget))
        add(.thinkingEndText, "--thinking-end-text", when: hasText(thinkingEndText))
        add(.strictThinking, "--strict-thinking", when: strictThinking != .standard)
        add(.chatTemplatePath, "--chat-template-file", when: !chatTemplatePath.isEmpty)
        for parameter in Self.samplingParameters {
            add(parameter.field, "--sampling-default", when: !self[keyPath: parameter.keyPath].isEmpty)
        }

        add(.maxRequestSize, "--max-request-size", when: hasText(maxRequestSize))
        add(.maxImagePixels, "--max-image-pixels", when: hasText(maxImagePixels))
        add(.requestTimeout, "--request-timeout", when: hasText(requestTimeout))
        add(.shutdownTimeout, "--shutdown-timeout", when: hasText(shutdownTimeout))
        add(.queueSize, "--queue-size", when: hasText(queueSize))
        add(.maxConcurrentRequests, "--max-concurrent-requests", when: hasText(maxConcurrentRequests))
        add(.decodeShare, "--decode-share", when: hasText(decodeShare))
        add(.decodeGap, "--decode-gap", when: hasText(decodeGap))
        add(.gpuShare, "--gpu-share", when: hasText(gpuShare))
        add(.verifyRows, "--verify-rows", when: verifyRows != .standard)
        add(.allowIdleSleep, "--allow-idle-sleep", when: allowIdleSleep)
        return options
    }
}


extension ServerConfiguration.Config.Field {
    /// What the field names, for a message about its download.
    var offlineSubject: String {
        switch self {
        case .huggingFaceModel: return "model"
        case .draftModel: return "draft"
        case .loopAdapterPath: return "loop adapter"
        default: return "setting"
        }
    }
}
