// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Darwin
import Foundation

/// Where Hugging Face models download to, and what it takes to put one there.
///
/// Splash downloads into the Hugging Face cache: `HF_HUB_CACHE`, else
/// `HUGGINGFACE_HUB_CACHE`, else `hub` under `HF_HOME`, else
/// `~/.cache/huggingface/hub`. LLMenuBar can set `HF_HUB_CACHE` itself;
/// without that it uses what the user already has configured for Hugging Face.
enum ModelCache {
    /// What decided the location.
    enum Source: Hashable, Sendable {
        /// The folder chosen in LLMenuBar.
        case llmenubar
        /// A Hugging Face variable, set in LLMenuBar's environment setting, in
        /// the login session or in the user's shell.
        case variable(String)
        case huggingFaceDefault

        /// `HF_HOME`, for a location a variable named.
        var variableName: String? {
            if case .variable(let name) = self { return name }
            return nil
        }

        var caption: String {
            switch self {
            case .llmenubar: return "Set in LLMenuBar."
            case .variable(let name): return "From your Hugging Face setting, \(name)."
            case .huggingFaceDefault: return "The Hugging Face default."
            }
        }
    }

    struct Location: Hashable, Sendable {
        /// An absolute path.
        let path: String
        let source: Source
    }

    /// The cache Splash will download into. `environmentText` is the
    /// environment setting's lines and `process` is what the app inherited,
    /// which Splash inherits too. The user's shell profile is not consulted
    /// here: it is read once, at setup, and saved as the setting.
    static func effectiveLocation(
        setting: String,
        environmentText: String,
        process: [String: String] = ProcessInfo.processInfo.environment,
        home: String = NSHomeDirectory()
    ) -> Location {
        let chosen = setting.trimmingCharacters(in: .whitespacesAndNewlines)
        if !chosen.isEmpty {
            return Location(path: absolute(chosen, home: home), source: .llmenubar)
        }
        // The environment setting is merged over what the app inherited.
        var variables = process
        for assignment in EnvironmentText.parse(environmentText) { variables[assignment.name] = assignment.value }
        return location(fromVariables: variables, home: home)
            ?? Location(path: home + "/.cache/huggingface/hub", source: .huggingFaceDefault)
    }

    /// The cache a set of Hugging Face variables names, or nil when they name
    /// none: `HF_HUB_CACHE`, else `HUGGINGFACE_HUB_CACHE`, else `hub` under
    /// `HF_HOME`, else under `XDG_CACHE_HOME`.
    static func location(fromVariables variables: [String: String], home: String = NSHomeDirectory()) -> Location? {
        func value(_ name: String) -> String? {
            variables[name].map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        if let cache = value("HF_HUB_CACHE") {
            return Location(path: absolute(cache, home: home), source: .variable("HF_HUB_CACHE"))
        }
        if let legacyCache = value("HUGGINGFACE_HUB_CACHE") {
            return Location(path: absolute(legacyCache, home: home), source: .variable("HUGGINGFACE_HUB_CACHE"))
        }
        if let hfHome = value("HF_HOME") {
            return Location(path: absolute(hfHome, home: home) + "/hub", source: .variable("HF_HOME"))
        }
        if let xdg = value("XDG_CACHE_HOME") {
            return Location(path: absolute(xdg, home: home) + "/huggingface/hub", source: .variable("XDG_CACHE_HOME"))
        }
        return nil
    }

    static func absolute(_ path: String, home: String) -> String {
        var expanded = path
        if expanded == "~" { expanded = home } else if expanded.hasPrefix("~/") { expanded = home + expanded.dropFirst() }
        return (expanded as NSString).standardizingPath
    }

    // MARK: Disk

    /// The bytes free on the volume that holds `path`, or nil when its volume is
    /// not mounted. A folder not made yet is judged by the nearest one that
    /// exists.
    static func freeBytes(at path: String) -> Int64? {
        var candidate = path
        while !candidate.isEmpty, !FileManager.default.fileExists(atPath: candidate) {
            let parent = (candidate as NSString).deletingLastPathComponent
            if parent == candidate { return nil }
            candidate = parent
        }
        guard !candidate.isEmpty else { return nil }
        // Under /Volumes, a volume that is not mounted must not read as the
        // boot disk's space.
        if PathText.unmountedVolume(of: path) != nil { return nil }
        // "Important usage" counts space macOS could purge; a download cannot
        // use that, and `df` does not show it. Take the smaller of the two.
        let values = try? URL(fileURLWithPath: candidate).resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ])
        let readings = [
            values?.volumeAvailableCapacityForImportantUsage,
            values?.volumeAvailableCapacity.map(Int64.init),
        ].compactMap { $0 }
        return readings.min()
    }

    /// `models--owner--repo`, how the cache names a repository's folder.
    static func repositoryFolder(_ repository: String) -> String {
        "models--" + repository.replacingOccurrences(of: "/", with: "--")
    }

    /// Whether `text` is a full 40-character hexadecimal Git commit SHA.
    static func isCommitHash(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count == 40 && trimmed.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    /// Whether `file` of `repository` is already in the cache, under any
    /// revision.
    static func holds(_ file: String, of repository: String, in cache: String, commit: String? = nil) -> Bool {
        let snapshots = "\(cache)/\(repositoryFolder(repository))/snapshots"
        if let commit {
            guard !commit.isEmpty, commit.allSatisfy({ $0.isHexDigit }) else { return false }
            return FileManager.default.fileExists(atPath: "\(snapshots)/\(commit)/\(file)")
        }
        guard let revisions = try? FileManager.default.contentsOfDirectory(atPath: snapshots) else { return false }
        return revisions.contains { FileManager.default.fileExists(atPath: "\(snapshots)/\($0)/\(file)") }
    }

    /// Whether Splash 1.8.0 may update `file` of `repository` from an older
    /// commit's copy, fetching only what changed (`install/delta.py:update`):
    /// a weight file (`.gguf`, `.safetensors`) stored in LFS (the Hub gives its
    /// SHA-256), which a snapshot of another commit holds. Whether it does depends
    /// on how much of the file changed, and on the disk.
    static func mayUpdateFromAnotherCommit(
        _ file: HubFile, of repository: String, in cache: String, besides commit: String?
    ) -> Bool {
        guard file.name.hasSuffix(".gguf") || file.name.hasSuffix(".safetensors"),
              let hash = file.hash, hash.count == 64, hash.allSatisfy({ $0.isASCII && $0.isHexDigit })
        else { return false }
        let snapshots = "\(cache)/\(repositoryFolder(repository))/snapshots"
        guard let revisions = try? FileManager.default.contentsOfDirectory(atPath: snapshots) else { return false }
        return revisions.contains { revision in
            var isDirectory: ObjCBool = false
            return isCommitHash(revision) && revision.lowercased() != commit?.lowercased()
                && FileManager.default.fileExists(atPath: "\(snapshots)/\(revision)/\(file.name)", isDirectory: &isDirectory)
                && !isDirectory.boolValue
        }
    }

    /// Whether the cache already holds `file` of `repository`: its blob, by the
    /// name the Hub gives it, with the size the Hub gives it, or else the file
    /// at the revision named. The same bytes stay in one blob when a repository
    /// moves to a new revision that does not change them, and Splash reuses
    /// that blob rather than fetching it again; a new revision's folder says
    /// nothing of whether the bytes are here.
    static func holds(_ file: HubFile, of repository: String, in cache: String, commit: String? = nil) -> Bool {
        path(of: file, in: repository, cache: cache, commit: commit) != nil
    }

    /// Where the cache holds `file` of `repository`, as `holds` finds it.
    static func path(of file: HubFile, in repository: String, cache: String, commit: String? = nil) -> String? {
        if let hash = file.hash, !hash.isEmpty, hash.allSatisfy({ $0.isHexDigit }) {
            let blob = "\(cache)/\(repositoryFolder(repository))/blobs/\(hash)"
            var status = stat()
            if stat(blob, &status) == 0, (status.st_mode & S_IFMT) == S_IFREG,
               file.bytes.map({ Int64(status.st_size) == $0 }) ?? true {
                return blob
            }
        }
        let snapshots = "\(cache)/\(repositoryFolder(repository))/snapshots"
        let revisions: [String]
        if let commit {
            guard !commit.isEmpty, commit.allSatisfy({ $0.isHexDigit }) else { return nil }
            revisions = [commit]
        } else {
            revisions = (try? FileManager.default.contentsOfDirectory(atPath: snapshots)) ?? []
        }
        return revisions.lazy.map { "\(snapshots)/\($0)/\(file.name)" }
            .first { FileManager.default.fileExists(atPath: $0) }
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasSuffix("/"),
              !path.contains("\\"),
              path.unicodeScalars.allSatisfy({ $0.value >= 32 })
        else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return components.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// The commit recorded under `refs/<revision>` (or `refs/main` when
    /// `revision` is blank) in `cache`, or nil when none is recorded.
    static func commit(forRevision revision: String, of repository: String, in cache: String) -> String? {
        let trimmed = revision.trimmingCharacters(in: .whitespacesAndNewlines)
        let refName = trimmed.isEmpty ? "main" : trimmed
        guard isSafeRelativePath(refName) else { return nil }
        let reference = "\(cache)/\(repositoryFolder(repository))/refs/\(refName)"
        guard let text = try? String(contentsOfFile: reference, encoding: .utf8) else { return nil }
        let commit = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return isCommitHash(commit) ? commit.lowercased() : nil
    }

    /// The revision the cache records for `repository`'s default branch, which
    /// is what an engine that works offline starts from. Nil when it records
    /// none.
    static func defaultBranchCommit(of repository: String, in cache: String) -> String? {
        commit(forRevision: "", of: repository, in: cache)
    }

    /// Whether the cache holds both files of the loop adapter
    /// `OWNER/REPO:FOLDER` at its repository's default branch.
    static func holdsLoopAdapter(_ adapter: String, in cache: String) -> Bool {
        guard let parsed = SplashOptionValues.hubLoopAdapter(adapter),
              let commit = defaultBranchCommit(of: parsed.repository, in: cache)
        else { return false }
        return SplashOptionValues.loopAdapterFiles.allSatisfy {
            holds("\(parsed.folder)/\($0)", of: parsed.repository, in: cache, commit: commit)
        }
    }

    private static func snapshotDirectory(of repository: String, commit: String, in cache: String) -> String? {
        guard isCommitHash(commit) else { return nil }
        let root = "\(cache)/\(repositoryFolder(repository))/snapshots/\(commit.lowercased())"
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: root, isDirectory: &isDirectory) && isDirectory.boolValue
            ? root : nil
    }

    /// Commits of `repository` pinned in `cache` for `installationLink`, matching
    /// Splash 1.7.8 `install/hub.py:_cached_commits`: commits recorded in
    /// `installationLink/model.json`, followed by `refs/splash/<owner>/<commit>`
    /// newest first.
    private static func pinnedCommits(
        of repository: String, installationLink: String, records: AssemblyRecords, in cache: String
    ) -> [String] {
        var commits = SplashInstallation.recordedSourceCommits(of: repository, at: installationLink, records: records)
        var refs: [(commit: String, seconds: Int, nanoseconds: Int)] = []
        let splashRefs = "\(cache)/\(repositoryFolder(repository))/refs/splash"
        for owner in SplashInstallation.pinOwners(for: installationLink, records: records) {
            let folder = "\(splashRefs)/\(owner)"
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { continue }
            for name in names where isCommitHash(name) {
                let path = "\(folder)/\(name)"
                var fileStat = stat()
                guard stat(path, &fileStat) == 0 else { continue }
                refs.append((name.lowercased(), Int(fileStat.st_mtimespec.tv_sec), Int(fileStat.st_mtimespec.tv_nsec)))
            }
        }
        refs.sort { ($0.seconds, $0.nanoseconds) > ($1.seconds, $1.nanoseconds) }
        for ref in refs where !commits.contains(ref.commit) {
            commits.append(ref.commit)
        }
        return commits
    }

    /// The snapshot folders of `repository` that Splash may read offline:
    /// - A pinned 40-character commit SHA uses only its own snapshot.
    /// - Otherwise checks the installation's recorded source commits and
    ///   `refs/splash/<owner>/<commit>` pins (when `installationLink` is given),
    ///   then `refs/<revision or "main">`, picking the first with a cached
    ///   snapshot directory.
    /// - For the default branch with `allowFallbackSnapshots` (a GGUF `:VARIANT`
    ///   selection, matching Splash's `_cached_holding`), other cached snapshots
    ///   of `repository` are also checked if the primary snapshot lacks it.
    private static func cachedSnapshotRoots(
        of repository: String,
        revision: String = "",
        installationLink: String? = nil,
        allowFallbackSnapshots: Bool = false,
        records: AssemblyRecords = .withTowerSources,
        in cache: String
    ) -> [String] {
        let trimmed = revision.trimmingCharacters(in: .whitespacesAndNewlines)
        if isCommitHash(trimmed) {
            return snapshotDirectory(of: repository, commit: trimmed, in: cache).map { [$0] } ?? []
        }
        var candidates: [String] = []
        if let installationLink {
            candidates.append(contentsOf: pinnedCommits(
                of: repository, installationLink: installationLink, records: records, in: cache))
        }
        if let refCommit = commit(forRevision: trimmed, of: repository, in: cache), !candidates.contains(refCommit) {
            candidates.append(refCommit)
        }
        var primaryCommit: String?
        var primaryRoot: String?
        for candidate in candidates {
            if let root = snapshotDirectory(of: repository, commit: candidate, in: cache) {
                primaryCommit = candidate
                primaryRoot = root
                break
            }
        }
        guard let primaryCommit, let primaryRoot else { return [] }
        guard trimmed.isEmpty, allowFallbackSnapshots else { return [primaryRoot] }
        let snapshots = "\(cache)/\(repositoryFolder(repository))/snapshots"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: snapshots)) ?? []
        var roots = [primaryRoot]
        for name in names where isCommitHash(name) && name.lowercased() != primaryCommit {
            if let root = snapshotDirectory(of: repository, commit: name, in: cache) {
                roots.append(root)
            }
        }
        return roots
    }

    /// The path of `file` in the cached snapshot of `repository` at `revision`
    /// (the commit a hash names, else the one `refs/<revision>` records), or
    /// nil when the cache holds no such file. With `installationLink`, the
    /// commits the installation recorded come before `refs/<revision>`, as
    /// Splash reads them offline.
    static func cachedFile(
        _ file: String, of repository: String, revision: String = "", installationLink: String? = nil,
        records: AssemblyRecords = .withTowerSources, in cache: String
    ) -> String? {
        cachedSnapshotRoots(
            of: repository, revision: revision, installationLink: installationLink, records: records, in: cache)
            .map { "\($0)/\(file)" }
            .first { FileManager.default.fileExists(atPath: $0) }
    }

    private static func files(inSnapshot root: String) -> [String] {
        let names = FileManager.default.enumerator(atPath: root)?.compactMap { $0 as? String } ?? []
        return names.filter { name in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: "\(root)/\(name)", isDirectory: &isDirectory) && !isDirectory.boolValue
        }
    }

    /// The files of each eligible revision of `repository` in the cache, as
    /// names under the revision. A link to a file that is not there is not a
    /// file.
    static func cachedRevisions(of repository: String, revision: String = "", in cache: String) -> [[String]] {
        cachedSnapshotRoots(of: repository, revision: revision, in: cache).map(files(inSnapshot:))
    }

    /// Tensor name prefixes belonging to an MLX vision tower (Splash's
    /// `kCheckpointPrefixes`, which added `visual.` in 1.8.1, in 1.9.0
    /// the adapter and the projection into the text model that Muse Glimmer's
    /// checkpoints keep beside the tower, and in 1.9.3 the projector of
    /// Mistral 5 Nano's, `multi_modal_projector.`; before, the installer's
    /// `upstream.VISION_TOWER` lacked them), omitted when serving
    /// `--language-only`. An earlier engine refuses a checkpoint with the
    /// last of them as no model it serves, so the longer list is the same
    /// check for it.
    private static let visionTowerPrefixes = [
        "vision_tower.", "model.visual.", "model.vision_tower.", "visual.",
        "model.vision_adapter.", "model.vision_projection.", "vision_adapter.", "vision_projection.",
        "multi_modal_projector.", "model.multi_modal_projector.",
    ]

    /// Whether an MLX snapshot supplies an image processor configuration
    /// (`preprocessor_config.json`, or `processor_config.json` containing an
    /// `image_processor` object, matching Splash `upstream._image_processor`).
    private static func hasImageProcessorConfig(at root: String, files names: Set<String>) -> Bool {
        if names.contains("preprocessor_config.json") { return true }
        guard names.contains("processor_config.json"),
              let data = FileManager.default.contents(atPath: "\(root)/processor_config.json"),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["image_processor"] is [String: Any]
        else { return false }
        return true
    }

    /// The tensor names recorded in a `.safetensors` file's header (8-byte
    /// little-endian length followed by a JSON object, excluding `__metadata__`),
    /// matching Splash 1.7.8 `upstream._safetensors_tensors`.
    private static func safetensorsTensorNames(atPath path: String) -> Set<String>? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let sizeData = try? handle.read(upToCount: 8), sizeData.count == 8 else { return nil }
        var rawSize: UInt64 = 0
        for (index, byte) in sizeData.enumerated() {
            rawSize |= UInt64(byte) << (UInt64(index) * 8)
        }
        guard rawSize >= 2, rawSize <= 100_000_000 else { return nil }
        let headerSize = Int(rawSize)
        guard let headerData = try? handle.read(upToCount: headerSize),
              headerData.count == headerSize,
              let header = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any]
        else { return nil }
        var tensors = Set(header.keys)
        tensors.remove("__metadata__")
        return tensors
    }

    /// Whether a cached snapshot holds a complete MLX checkpoint:
    /// `config.json`, the required tokenizer files (`tokenizer.json` and
    /// `tokenizer_config.json` at root, or under `tokenizer-compat/` when the
    /// root has no `tokenizer.json`), an image processor file when the family
    /// requires vision (Qwen families with `languageOnly == false`), and either
    /// `model.safetensors` (with vision tower tensors when vision is required)
    /// or every required shard listed in `model.safetensors.index.json`
    /// (excluding vision-only shards when `languageOnly` is true or for
    /// Flint/Inkling, whose vision tower is absent or falls back to text).
    private static func holdsMLXSnapshot(
        at root: String,
        files names: Set<String>,
        model: String,
        languageOnly: Bool
    ) -> Bool {
        guard names.contains("config.json") else { return false }
        let tokenizerPrefix = !names.contains("tokenizer.json") && names.contains("tokenizer-compat/tokenizer.json")
            ? "tokenizer-compat/" : ""
        guard names.contains(tokenizerPrefix + "tokenizer.json"),
              names.contains(tokenizerPrefix + "tokenizer_config.json")
        else { return false }

        let visionRequirement = ModelFamily.mlxVisionRequirement(
            configAtPath: "\(root)/config.json",
            huggingFaceModel: model
        )
        let checkVisionShards = !languageOnly && visionRequirement != .optional
        if !languageOnly, visionRequirement == .required,
           !hasImageProcessorConfig(at: root, files: names) {
            return false
        }

        if names.contains("model.safetensors.index.json") {
            let indexPath = "\(root)/model.safetensors.index.json"
            guard let textShards = shardedSafetensorsFiles(
                in: indexPath,
                excludingPrefixes: visionTowerPrefixes
            ), !textShards.isEmpty else { return false }
            guard textShards.allSatisfy(names.contains) else { return false }
            if checkVisionShards {
                guard let allShards = shardedSafetensorsFiles(in: indexPath),
                      !allShards.isEmpty,
                      allShards.allSatisfy(names.contains)
                else { return false }
                if visionRequirement == .required {
                    guard let visionShards = shardedSafetensorsFiles(
                        in: indexPath,
                        onlyPrefixes: visionTowerPrefixes
                    ), !visionShards.isEmpty else { return false }
                }
            }
            return true
        }
        guard names.contains("model.safetensors") else { return false }
        if !languageOnly, visionRequirement == .required {
            guard let tensors = safetensorsTensorNames(atPath: "\(root)/model.safetensors"),
                  tensors.contains(where: { tensor in
                      visionTowerPrefixes.contains(where: { tensor.hasPrefix($0) })
                  })
            else { return false }
        }
        return true
    }

    /// Whether `root` holds a single unambiguous root GGUF vision projector
    /// accepted by Splash `upstream.select_vision` for Qwen families: of the
    /// `precisions` in order (`ModelFamily.projectors`: `BF16`, `F32`, `F16`
    /// and, from Splash 1.9.3, `Q8_0`), the first that any projector has,
    /// refusing two projectors of that precision. Only a projector of the Qwen
    /// towers' type counts (`upstream.projector_fit`).
    private static func holdsSelectableVisionProjector(
        in root: String, files names: [String], precisions: [SplashModel.GGUFProjectorPrecision]
    ) -> Bool {
        let projectors = HubModelFiles.rootProjectors(in: names)
        guard !projectors.isEmpty else { return false }
        var counts: [SplashModel.GGUFProjectorPrecision: Int] = [:]
        for name in projectors {
            if let projector = SplashModel.ggufProjector(atPath: "\(root)/\(name)"),
               projector.type == ModelFamily.qwenProjectorType {
                counts[projector.precision, default: 0] += 1
            }
        }
        for precision in precisions {
            let count = counts[precision, default: 0]
            if count == 1 { return true }
            if count > 1 { return false }
        }
        return false
    }

    private static func holdsGGUFSnapshot(
        at root: String,
        files names: [String],
        model: String,
        variant: String?,
        languageOnly: Bool,
        tableRule: SharedTableRule,
        projectors: [SplashModel.GGUFProjectorPrecision]
    ) -> Bool {
        let hubFiles = names.map { HubFile(name: $0, bytes: nil) }
        let weights = HubModelFiles.selectGGUF(in: hubFiles, variant: variant, tableRule: tableRule)
        guard !weights.isEmpty, HubModelFiles.isWhole(weights) else { return false }
        guard !languageOnly else { return true }
        let needsProjector: Bool
        if let architecture = SplashModel.ggufArchitecture(atPath: "\(root)/\(weights[0].name)") {
            needsProjector = ModelFamily.ggufArchitectureRequiresVisionProjector(architecture)
        } else {
            needsProjector = ModelFamily.requiresVisionProjector(huggingFaceModel: model)
        }
        return !needsProjector || holdsSelectableVisionProjector(in: root, files: names, precisions: projectors)
    }

    /// Whether some eligible revision in the cache holds the Hugging Face model
    /// whole, which is what an engine that works offline needs: every part of
    /// the selected GGUF (and its vision projector when the family requires one
    /// and `languageOnly` is false), or a complete MLX safetensors checkpoint.
    static func holdsModel(
        _ model: String,
        revision: String = "",
        languageOnly: Bool = false,
        installationLink: String? = nil,
        tableRule: SharedTableRule = .bf16First,
        records: AssemblyRecords = .withTowerSources,
        projectors: [SplashModel.GGUFProjectorPrecision] = SplashBuild.newestProjectorPrecisions,
        in cache: String
    ) -> Bool {
        guard let parsed = HubModelFiles.parse(model) else { return false }
        let roots = cachedSnapshotRoots(
            of: parsed.repository,
            revision: revision,
            installationLink: installationLink,
            allowFallbackSnapshots: parsed.variant != nil,
            records: records,
            in: cache
        )
        return roots.contains { root in
            let names = files(inSnapshot: root)
            if parsed.variant == nil, names.contains(where: { $0.lowercased().hasSuffix(".safetensors") }) {
                return holdsMLXSnapshot(
                    at: root,
                    files: Set(names),
                    model: model,
                    languageOnly: languageOnly
                )
            }
            return holdsGGUFSnapshot(
                at: root,
                files: names,
                model: model,
                variant: parsed.variant,
                languageOnly: languageOnly,
                tableRule: tableRule,
                projectors: projectors
            )
        }
    }

    /// Whether some eligible revision in the cache holds a draft repository's
    /// files: `config.json`, and either `model.safetensors` or every shard
    /// listed in `model.safetensors.index.json`.
    static func holdsDraft(
        _ repository: String,
        revision: String = "",
        installationLink: String? = nil,
        records: AssemblyRecords = .withTowerSources,
        in cache: String
    ) -> Bool {
        let trimmed = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SplashModel.isRepositoryID(trimmed) else { return false }
        return cachedSnapshotRoots(
            of: trimmed,
            revision: revision,
            installationLink: installationLink,
            records: records,
            in: cache
        ).contains { root in
            let names = Set(files(inSnapshot: root))
            guard names.contains("config.json") else { return false }
            if names.contains("model.safetensors.index.json") {
                guard let shards = shardedSafetensorsFiles(in: "\(root)/model.safetensors.index.json"),
                      !shards.isEmpty
                else { return false }
                return shards.allSatisfy(names.contains)
            }
            return names.contains("model.safetensors")
        }
    }

    private static func shardedSafetensorsFiles(
        in indexPath: String,
        excludingPrefixes: [String] = [],
        onlyPrefixes: [String]? = nil
    ) -> Set<String>? {
        guard let data = FileManager.default.contents(atPath: indexPath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let weightMap = json["weight_map"] as? [String: Any],
              !weightMap.isEmpty
        else { return nil }
        var shards: Set<String> = []
        for (tensor, value) in weightMap {
            guard let name = value as? String, !name.isEmpty else { return nil }
            if excludingPrefixes.contains(where: { tensor.hasPrefix($0) }) { continue }
            if let onlyPrefixes, !onlyPrefixes.contains(where: { tensor.hasPrefix($0) }) { continue }
            guard !name.contains("/"), name.hasSuffix(".safetensors") else { return nil }
            shards.insert(name)
        }
        return shards
    }

    // MARK: Progress

    /// The bytes a download has written since `since`: the partial files in the
    /// repository's blobs folder, and the blobs that finished after it began.
    /// Hugging Face's Xet transport can hold a file's bytes in memory for
    /// minutes before writing them, so this can lag the network.
    static func receivedBytes(repository: String, in cache: String, since: Date) -> Int64 {
        let blobs = "\(cache)/\(repositoryFolder(repository))/blobs"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: blobs) else { return 0 }
        // A little before the start, for clocks and for a file created as the
        // launch began.
        let cutoff = since.addingTimeInterval(-5)
        var total: Int64 = 0
        for name in names {
            let url = URL(fileURLWithPath: "\(blobs)/\(name)")
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true,
                  let modified = values.contentModificationDate, modified >= cutoff
            else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }
}

// MARK: - The login shell's environment

/// The Hugging Face variables the user's shell sets. A person who moved their
/// Hugging Face cache did it in a shell profile, which an app started from the
/// Dock never reads. Setup asks a login shell once, so the folder they meant
/// can be offered and saved; nothing reads the shell after that.
enum LoginShellEnvironment {
    static let names: Set<String> = ["HF_HUB_CACHE", "HUGGINGFACE_HUB_CACHE", "HF_HOME", "XDG_CACHE_HOME"]

    private static let begin = "__LLMENUBAR_ENV_BEGIN__"
    private static let end = "__LLMENUBAR_ENV_END__"

    /// The wanted variables in `output`, which a shell may surround with
    /// banners and warnings of its own: only the lines between the markers count.
    static func parse(_ output: String) -> [String: String] {
        guard let start = output.range(of: begin + "\n"),
              let stop = output.range(of: "\n" + end, range: start.upperBound..<output.endIndex)
        else { return [:] }
        var found: [String: String] = [:]
        for line in output[start.upperBound..<stop.lowerBound].split(separator: "\n") {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let name = String(line[..<equals])
            if names.contains(name) { found[name] = String(line[line.index(after: equals)...]) }
        }
        return found
    }

    /// Ask the login shell, as Terminal starts one. Blocks for up to `timeout`
    /// seconds; call it off the main thread.
    static func probe(timeout: TimeInterval = 5) -> [String: String] {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let script = "echo \(begin); /usr/bin/env; echo \(end)"
        guard let result = SplashBuild.run(shell, ["-i", "-l", "-c", script], timeout: timeout) else { return [:] }
        return parse(result.output)
    }

    /// The cache the shell sets, when the app did not inherit one: an
    /// inherited setting is already in Splash's environment and needs no copy.
    static func cacheLocation(
        inheriting inherited: [String: String] = ProcessInfo.processInfo.environment
    ) -> ModelCache.Location? {
        guard names.allSatisfy({ inherited[$0] == nil }) else { return nil }
        return ModelCache.location(fromVariables: probe())
    }
}
