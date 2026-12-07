// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Darwin
import Foundation

/// Where Hugging Face models download to, and what it takes to put one there.
///
/// Splash downloads into the Hugging Face cache: `HF_HUB_CACHE`, else `hub`
/// under `HF_HOME`, else `~/.cache/huggingface/hub`. LLMenuBar can set
/// `HF_HUB_CACHE` itself; without that it uses what the user already has
/// configured for Hugging Face.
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
    /// none: `HF_HUB_CACHE`, else `hub` under `HF_HOME`, else under
    /// `XDG_CACHE_HOME`.
    static func location(fromVariables variables: [String: String], home: String = NSHomeDirectory()) -> Location? {
        func value(_ name: String) -> String? {
            variables[name].map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        if let cache = value("HF_HUB_CACHE") {
            return Location(path: absolute(cache, home: home), source: .variable("HF_HUB_CACHE"))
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
        let components = (path as NSString).pathComponents
        if components.count > 2, components[1] == "Volumes",
           !FileManager.default.fileExists(atPath: "/Volumes/" + components[2]) {
            return nil
        }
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

    /// The snapshot folders of `repository` that Splash may read offline:
    /// - A pinned 40-character commit SHA uses only its own snapshot.
    /// - A named branch or tag uses only the commit recorded in `refs/<revision>`.
    /// - The default branch uses `refs/main`; when `allowFallbackSnapshots` is
    ///   true (a GGUF `:VARIANT` selection, matching Splash's `_cached_holding`),
    ///   other cached snapshots of `repository` are also checked if `refs/main`
    ///   exists and lacks the variant.
    private static func cachedSnapshotRoots(
        of repository: String,
        revision: String = "",
        allowFallbackSnapshots: Bool = false,
        in cache: String
    ) -> [String] {
        let trimmed = revision.trimmingCharacters(in: .whitespacesAndNewlines)
        if isCommitHash(trimmed) {
            return snapshotDirectory(of: repository, commit: trimmed, in: cache).map { [$0] } ?? []
        }
        guard let recordedCommit = commit(forRevision: trimmed, of: repository, in: cache),
              let primary = snapshotDirectory(of: repository, commit: recordedCommit, in: cache)
        else { return [] }
        guard trimmed.isEmpty, allowFallbackSnapshots else { return [primary] }
        let snapshots = "\(cache)/\(repositoryFolder(repository))/snapshots"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: snapshots)) ?? []
        var roots = [primary]
        for name in names where isCommitHash(name) && name.lowercased() != recordedCommit {
            if let root = snapshotDirectory(of: repository, commit: name, in: cache) {
                roots.append(root)
            }
        }
        return roots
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

    /// Tensor name prefixes belonging to an MLX vision tower (Splash
    /// `upstream.VISION_TOWER`), omitted when serving `--language-only`.
    private static let visionTowerPrefixes = ["vision_tower.", "model.visual.", "model.vision_tower."]

    /// Whether a cached snapshot holds a complete MLX checkpoint:
    /// `config.json`, the required tokenizer files (`tokenizer.json` and
    /// `tokenizer_config.json` at root, or under `tokenizer-compat/` when the
    /// root has no `tokenizer.json`), and either `model.safetensors` or every
    /// required shard listed in `model.safetensors.index.json`.
    private static func holdsMLXSnapshot(at root: String, files names: Set<String>, languageOnly: Bool) -> Bool {
        guard names.contains("config.json") else { return false }
        let tokenizerPrefix = !names.contains("tokenizer.json") && names.contains("tokenizer-compat/tokenizer.json")
            ? "tokenizer-compat/" : ""
        guard names.contains(tokenizerPrefix + "tokenizer.json"),
              names.contains(tokenizerPrefix + "tokenizer_config.json")
        else { return false }
        if names.contains("model.safetensors.index.json") {
            guard let shards = shardedSafetensorsFiles(
                in: "\(root)/model.safetensors.index.json",
                excludingPrefixes: languageOnly ? visionTowerPrefixes : []
            ), !shards.isEmpty else { return false }
            return shards.allSatisfy(names.contains)
        }
        return names.contains("model.safetensors")
    }

    /// Whether some eligible revision in the cache holds the Hugging Face model
    /// whole, which is what an engine that works offline needs: every part of
    /// the variant's split GGUF, a complete MLX safetensors checkpoint, or a
    /// single root GGUF when no variant was named.
    static func holdsModel(
        _ model: String,
        revision: String = "",
        languageOnly: Bool = false,
        in cache: String
    ) -> Bool {
        guard let parsed = HubModelFiles.parse(model) else { return false }
        let roots = cachedSnapshotRoots(
            of: parsed.repository,
            revision: revision,
            allowFallbackSnapshots: parsed.variant != nil,
            in: cache
        )
        return roots.contains { root in
            let names = files(inSnapshot: root)
            if parsed.variant == nil {
                if names.contains(where: { $0.lowercased().hasSuffix(".safetensors") }) {
                    return holdsMLXSnapshot(at: root, files: Set(names), languageOnly: languageOnly)
                }
                let hubFiles = names.map { HubFile(name: $0, bytes: nil) }
                let needed = HubModelFiles.singleRootGGUF(in: hubFiles)
                return !needed.isEmpty && HubModelFiles.isWhole(needed)
            }
            let hubFiles = names.map { HubFile(name: $0, bytes: nil) }
            let needed = HubModelFiles.needed(from: hubFiles, variant: parsed.variant, languageOnly: true)
            return !needed.isEmpty && HubModelFiles.isWhole(needed)
        }
    }

    /// Whether some eligible revision in the cache holds a draft repository's
    /// files: `config.json`, and either `model.safetensors` or every shard
    /// listed in `model.safetensors.index.json`.
    static func holdsDraft(_ repository: String, revision: String = "", in cache: String) -> Bool {
        let trimmed = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SplashModel.isRepositoryID(trimmed) else { return false }
        return cachedSnapshotRoots(of: trimmed, revision: revision, in: cache).contains { root in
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
        excludingPrefixes: [String] = []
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
    static let names: Set<String> = ["HF_HUB_CACHE", "HF_HOME", "XDG_CACHE_HOME"]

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
