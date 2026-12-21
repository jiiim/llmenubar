// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import CryptoKit
import Darwin
import Foundation

// MARK: - Splash installed assemblies

/// What a file record in an assembly's `model.json` holds, which the Splash
/// release decides (`install/assembly.py`).
enum AssemblyRecords: Equatable, Sendable {
    /// Splash 1.7.8 through 1.8.2: a change time beside the modification
    /// time, and verifying compares both.
    case withChangeTime
    /// Splash 1.9.0 and later: no change time. Its reading drops the one an
    /// earlier release recorded (`FORMER_FILE_KEYS`) and compares the
    /// modification time alone.
    case withoutChangeTime
}

/// Models Splash has already prepared as verified assemblies under its models
/// directory (`SPLASH_DATA_DIR/models`, a source checkout's `install/models`, or
/// `~/Library/Application Support/Splash/models`). Offline starts reuse an
/// intact assembly directly, even if `HF_HUB_CACHE` later points elsewhere.
enum SplashInstallation {
    /// Identifies a Hub model selection without touching the disk. Resolving
    /// `splashPath`, any local draft path, or the assembly itself happens only
    /// when `linkPath(home:)` or `hasVerifiedAssembly(home:)` is called off the
    /// main thread.
    struct Selection: Hashable, Sendable {
        let splashPath: String
        let dataDirectory: String
        let model: String
        let revision: String
        let languageOnly: Bool
        let draftModel: String
        let draftRevision: String

        /// The selection link path for this configuration. Touches the disk to
        /// inspect `splashPath` (and any local draft path); call off the main
        /// thread.
        func linkPath(home: String = NSHomeDirectory()) -> String? {
            guard let modelsDirectory = SplashInstallation.modelsDirectory(
                splashPath: splashPath,
                dataDirectory: dataDirectory,
                home: home
            ) else { return nil }
            return SplashInstallation.selectionLink(
                modelsDirectory: modelsDirectory,
                model: model,
                revision: revision,
                languageOnly: languageOnly,
                draftModel: draftModel,
                draftRevision: draftRevision
            )
        }

        /// Whether this selection has a verified Splash assembly on disk,
        /// leaving out the files under `skipping`. Touches the disk; call off
        /// the main thread.
        func hasVerifiedAssembly(
            records: AssemblyRecords, skipping prefixes: [String] = [], home: String = NSHomeDirectory()
        ) -> Bool {
            guard let linkPath = linkPath(home: home) else { return false }
            return SplashInstallation.hasVerifiedAssembly(at: linkPath, records: records, skipping: prefixes)
        }
    }

    /// The `SPLASH_DATA_DIR` setting from `environmentText` or `process`.
    /// Pure string parsing; never touches the disk.
    static func configuredDataDirectory(
        environmentText: String,
        process: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        var value = process["SPLASH_DATA_DIR"]
        for assignment in EnvironmentText.parse(environmentText) where assignment.name == "SPLASH_DATA_DIR" {
            value = assignment.value
        }
        return value?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    /// Where Splash keeps its prepared model assemblies (`install/paths.py`).
    /// Nil when `SPLASH_DATA_DIR` is set to a relative path (which Splash refuses).
    /// Touches the disk to inspect `splashPath`; call off the main thread.
    static func modelsDirectory(
        splashPath: String,
        environmentText: String,
        process: [String: String] = ProcessInfo.processInfo.environment,
        home: String = NSHomeDirectory()
    ) -> String? {
        modelsDirectory(
            splashPath: splashPath,
            dataDirectory: configuredDataDirectory(environmentText: environmentText, process: process),
            home: home
        )
    }

    private static func modelsDirectory(
        splashPath: String,
        dataDirectory: String,
        home: String
    ) -> String? {
        if !dataDirectory.isEmpty {
            let expanded = ModelCache.absolute(dataDirectory, home: home)
            guard expanded.hasPrefix("/") else { return nil }
            return expanded + "/models"
        }
        let trimmedSplash = splashPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSplash.isEmpty, !trimmedSplash.lowercased().hasSuffix(".app") {
            let expanded = ModelCache.absolute(trimmedSplash, home: home)
            if expanded.hasPrefix("/") {
                let resolved = resolvePath(expanded)
                let root = splitParentAndName(resolved).parent
                let launcherPath = root == "/" ? "/install/launcher.py" : "\(root)/install/launcher.py"
                let releasePath = root == "/" ? "/release.json" : "\(root)/release.json"
                let hasLauncher = FileManager.default.fileExists(atPath: launcherPath)
                let isPackaged = FileManager.default.fileExists(atPath: releasePath)
                if hasLauncher, !isPackaged {
                    return root == "/" ? "/install/models" : "\(root)/install/models"
                }
            }
        }
        return home + "/Library/Application Support/Splash/models"
    }

    /// The Hub model selection `config` runs with, or nil for a local model.
    /// Does not touch the disk; safe to call on the main thread.
    static func selection(
        for config: ServerConfiguration.Config,
        process: [String: String] = ProcessInfo.processInfo.environment
    ) -> Selection? {
        guard config.modelSource == .huggingFace else { return nil }
        return Selection(
            splashPath: config.splashPath,
            dataDirectory: configuredDataDirectory(environmentText: config.environment, process: process),
            model: config.huggingFaceModel,
            revision: config.revision,
            languageOnly: config.languageOnly,
            draftModel: config.draftModel,
            draftRevision: config.usesDraftRepository ? config.draftRevision : ""
        )
    }

    /// An installed selection a start is served from, and the files of it that
    /// the start leaves unchecked.
    struct Base: Hashable, Sendable {
        let selection: Selection
        let skipping: [String]

        /// Touches the disk; call off the main thread.
        func hasVerifiedAssembly(records: AssemblyRecords) -> Bool {
            guard case .found(let link) = lookup(records: records) else { return false }
            return SplashInstallation.hasVerifiedAssembly(
                at: link, records: records, skipping: skipping, acceptingRetimed: true
            )
        }

        /// What looking for this base finds.
        enum Lookup: Equatable, Sendable {
            case found(String)
            case missing
            /// Several installations differ from the model's ID only in
            /// capitalization. Splash refuses the start.
            case ambiguous
        }

        /// The link of the installation this base is: its own selection's,
        /// else, as Splash looks on a miss (`launcher._installed_base`), the
        /// one installation of the model under another capitalization of its
        /// ID whose selection, with the same options, is that link. The
        /// installed spelling is kept in the hash. Several such installations
        /// are ambiguous: Splash refuses the start. Touches the disk; call off
        /// the main thread.
        func lookup(records: AssemblyRecords, home: String = NSHomeDirectory()) -> Lookup {
            guard let exact = selection.linkPath(home: home) else { return .missing }
            let fileManager = FileManager.default
            if fileManager.fileExists(atPath: (exact as NSString).appendingPathComponent("model.json")) { return .found(exact) }
            // A link that exists without an assembly is not searched past.
            let selections = (exact as NSString).deletingLastPathComponent
            guard (selections as NSString).lastPathComponent == ".selections",
                  (try? fileManager.destinationOfSymbolicLink(atPath: exact)) == nil,
                  let names = try? fileManager.contentsOfDirectory(atPath: selections)
            else { return .missing }
            let model = selection.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var found: String?
            for name in names.sorted() where name.count == 64 && name.allSatisfy({ $0.isASCII && $0.isHexDigit }) {
                let other = (selections as NSString).appendingPathComponent(name)
                guard (try? fileManager.destinationOfSymbolicLink(atPath: other)) != nil,
                      let data = fileManager.contents(atPath: (other as NSString).appendingPathComponent("model.json")),
                      let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      SplashInstallation.isWellFormedRecord(record, records: records),
                      let installed = record["model"] as? String, installed.lowercased() == model,
                      let sources = record["sources"] as? [String: Any],
                      let target = sources["target"] as? [String: Any], !(target["revision"] is NSNull),
                      SplashInstallation.selectionLink(
                        modelsDirectory: (selections as NSString).deletingLastPathComponent,
                        model: installed,
                        revision: selection.revision,
                        languageOnly: selection.languageOnly,
                        draftModel: selection.draftModel,
                        draftRevision: selection.draftRevision
                      ) == other
                else { continue }
                if found != nil { return .ambiguous }
                found = other
            }
            return found.map(Lookup.found) ?? .missing
        }
    }

    /// Which installation a start with a LoRA adapter or a local draft is
    /// served from, offline.
    enum ReusedBase: Equatable, Sendable {
        /// The link of the first base that verifies.
        case verified(String)
        case missing
        /// A base Splash looks for first matches several installations, and it
        /// refuses the start without looking further.
        case ambiguous
        /// The first base found is installed but a file of it is missing or
        /// changed. Splash serves that one and fails verifying it; it does not
        /// go on to another base.
        case damaged

        /// The link of the installation served, when one verifies.
        var link: String? {
            if case .verified(let link) = self { return link }
            return nil
        }
    }

    /// The base `config`'s start reuses, for a build that reuses one.
    static func reusedBase(for config: ServerConfiguration.Config, build: SplashBuild) -> ReusedBase {
        guard build.reusesInstalledBaseOffline else { return .missing }
        return reusedBase(among: installedBases(for: config), records: build.assemblyRecords)
    }

    /// `bases` in the order Splash tries them. The first one found is the one
    /// served, whether it verifies or not, and an ambiguous one ends the
    /// search.
    static func reusedBase(among bases: [Base], records: AssemblyRecords) -> ReusedBase {
        for base in bases {
            switch base.lookup(records: records) {
            case .ambiguous:
                return .ambiguous
            case .missing:
                continue
            case .found(let link):
                return hasVerifiedAssembly(at: link, records: records, skipping: base.skipping, acceptingRetimed: true)
                    ? .verified(link) : .damaged
            }
        }
        return .missing
    }

    /// The installed Hub selections Splash 1.8.1 starts offline from when the
    /// start brings a local draft or a LoRA adapter (`launcher._installed_base`):
    /// the model as installed without them, the text-only one first where
    /// `config` serves text only. A Hub draft is part of the selection. With
    /// each goes what Splash leaves unchecked in it, the files of a draft the
    /// start replaces and of a vision tower it does not use. Empty where the
    /// start brings neither. Does not touch the disk.
    static func installedBases(
        for config: ServerConfiguration.Config,
        process: [String: String] = ProcessInfo.processInfo.environment
    ) -> [Base] {
        guard config.modelSource == .huggingFace else { return [] }
        let draft = config.draftModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let localDraft = PathText.isAbsolute(draft)
        let lora = config.loraPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard localDraft || !lora.isEmpty else { return [] }
        let skipping = (localDraft ? ["draft/"] : []) + (config.languageOnly ? ["vision/"] : [])
        return (config.languageOnly ? [true, false] : [false]).map { languageOnly in
            Base(
                selection: Selection(
                    splashPath: config.splashPath,
                    dataDirectory: configuredDataDirectory(environmentText: config.environment, process: process),
                    model: config.huggingFaceModel,
                    revision: config.revision,
                    languageOnly: languageOnly,
                    draftModel: localDraft ? "" : config.draftModel,
                    draftRevision: config.usesDraftRepository ? config.draftRevision : ""
                ),
                skipping: skipping
            )
        }
    }

    /// The selection link path Splash uses for a Hub model (`install/models.py:selection_link`).
    static func selectionLink(
        modelsDirectory: String,
        model: String,
        revision: String = "",
        languageOnly: Bool = false,
        draftModel: String = "",
        draftRevision: String = ""
    ) -> String? {
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SplashModel.isModelID(trimmedModel) else { return nil }
        let trimmedRevision = revision.trimmingCharacters(in: .whitespacesAndNewlines)
        let rev: String? = trimmedRevision.isEmpty ? nil : trimmedRevision

        let trimmedDraft = draftModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDraftRev = draftRevision.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft: String?
        let draftRev: String?
        if trimmedDraft.isEmpty {
            // A revision of the family's own draft is part of the selection.
            draft = nil
            draftRev = trimmedDraftRev.isEmpty ? nil : trimmedDraftRev
        } else if PathText.isAbsolute(trimmedDraft) {
            let expanded = PathText.expandingTilde(trimmedDraft)
            draft = resolvePath(expanded)
            draftRev = nil
        } else {
            draft = trimmedDraft
            draftRev = trimmedDraftRev.isEmpty ? nil : trimmedDraftRev
        }

        if rev == nil, !languageOnly, draft == nil, draftRev == nil {
            return "\(modelsDirectory)/\(trimmedModel)"
        }
        var items = [
            pythonJSON(trimmedModel),
            pythonJSON(rev),
            languageOnly ? "true" : "false",
            pythonJSON(draft),
        ]
        if let draftRev {
            items.append(pythonJSON(draftRev))
        }
        let encoded = "[\(items.joined(separator: ","))]"
        return "\(modelsDirectory)/.selections/\(sha256Hex(encoded))"
    }

    private static func splitParentAndName(_ path: String) -> (parent: String, name: String) {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let name = parts.last else { return ("/", "") }
        let parent = parts.count > 1 ? "/" + parts.dropLast().joined(separator: "/") : "/"
        return (parent, name)
    }

    private static func readSymlinkDestination(atPath path: String) -> String? {
        var capacity = 1024
        for _ in 0..<6 {
            var buffer = [CChar](repeating: 0, count: capacity)
            let length = path.withCString { readlink($0, &buffer, capacity) }
            if length < 0 { return nil }
            if length < capacity {
                let bytes = buffer[0..<length].map { UInt8(bitPattern: $0) }
                return String(decoding: bytes, as: UTF8.self)
            }
            capacity *= 2
        }
        return nil
    }

    private static func readDirectoryEntries(atPath folder: String) -> [String]? {
        guard let directory = folder.withCString({ opendir($0) }) else { return nil }
        defer { closedir(directory) }
        var entries: [String] = []
        while let entry = readdir(directory) {
            let nameLength = Int(entry.pointee.d_namlen)
            let name: String = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: UInt8.self, capacity: nameLength) { bytes in
                    String(decoding: UnsafeBufferPointer(start: bytes, count: nameLength), as: UTF8.self)
                }
            }
            if name != ".", name != ".." {
                entries.append(name)
            }
        }
        return entries
    }

    /// Resolves symlinks along `path` the way Python's `Path(path).resolve()`
    /// does, including existing parent prefixes (such as `/tmp` -> `/private/tmp`)
    /// when later components do not exist yet. Unlike `URL.resolvingSymlinksInPath`,
    /// this preserves `/private` on `/private/tmp` and `/private/var` and keeps
    /// exact UTF-8 byte spellings without normalizing Unicode.
    static func resolvePath(_ path: String) -> String {
        let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var resolvedParts: [String] = []
        var pending = Array(components.reversed())
        var symlinksFollowed = 0

        while let part = pending.popLast() {
            if part == "." { continue }
            if part == ".." {
                if !resolvedParts.isEmpty { resolvedParts.removeLast() }
                continue
            }
            let candidate = "/" + (resolvedParts + [part]).joined(separator: "/")
            var linkStat = stat()
            if lstat(candidate, &linkStat) == 0, (linkStat.st_mode & S_IFMT) == S_IFLNK {
                symlinksFollowed += 1
                if symlinksFollowed > 40 {
                    resolvedParts.append(part)
                    continue
                }
                if let destination = readSymlinkDestination(atPath: candidate) {
                    if destination.hasPrefix("/") {
                        resolvedParts.removeAll()
                    }
                    let targetParts = destination.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
                    pending.append(contentsOf: targetParts.reversed())
                    continue
                }
            }
            resolvedParts.append(part)
        }
        return "/" + resolvedParts.joined(separator: "/")
    }

    /// The `refs/splash/<owner>` folder names Splash 1.7.8 uses for pins of
    /// `installationLink` (`install/hub.py:pin_owners`): the SHA-256 of the
    /// resolved path with each component spelled as its parent directory lists
    /// it, plus the SHA-256 of the resolved parent with the link's own name.
    static func pinOwners(for installationLink: String) -> [String] {
        let (rawParent, name) = splitParentAndName(installationLink)
        let parent = resolvePath(rawParent)
        let earlier = parent == "/" ? "/\(name)" : "\(parent)/\(name)"

        var listed = "/"
        for component in earlier.split(separator: "/", omittingEmptySubsequences: true).map(String.init) {
            let entry = listedEntry(in: listed, named: component)
            listed = listed == "/" ? "/\(entry)" : "\(listed)/\(entry)"
        }

        let primaryHash = sha256Hex(listed)
        let earlierHash = sha256Hex(earlier)
        return primaryHash == earlierHash ? [primaryHash] : [primaryHash, earlierHash]
    }

    private static func listedEntry(in folder: String, named name: String) -> String {
        guard let names = readDirectoryEntries(atPath: folder) else { return name }
        // Compare exact UTF-8 bytes (matching Python's `name in os.listdir(folder)`),
        // not Swift's Unicode-canonical String equality, so NFC/NFD spellings fall
        // through to the inode match and adopt the directory's listed spelling.
        if names.contains(where: { $0.utf8.elementsEqual(name.utf8) }) { return name }
        let targetPath = folder == "/" ? "/\(name)" : "\(folder)/\(name)"
        var targetStat = stat()
        guard lstat(targetPath, &targetStat) == 0 else { return name }
        for candidate in names {
            let candidatePath = folder == "/" ? "/\(candidate)" : "\(folder)/\(candidate)"
            var candidateStat = stat()
            if lstat(candidatePath, &candidateStat) == 0,
               candidateStat.st_dev == targetStat.st_dev,
               candidateStat.st_ino == targetStat.st_ino {
                return candidate
            }
        }
        return name
    }

    /// Commits of `repository` recorded in `<installationLink>/model.json`
    /// (`sources.target` / `sources.draft`), read even when the assembly itself
    /// is damaged so Splash can rebuild it offline (`install/hub.py:_cached_commits`).
    static func recordedSourceCommits(of repository: String, at installationLink: String) -> [String] {
        let manifestPath = (installationLink as NSString).appendingPathComponent("model.json")
        guard let data = FileManager.default.contents(atPath: manifestPath),
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sources = record["sources"] as? [String: Any]
        else { return [] }
        var commits: [String] = []
        for key in ["target", "draft"] {
            if let source = sources[key] as? [String: Any],
               (source["repo"] as? String) == repository,
               let revision = source["revision"] as? String,
               ModelCache.isCommitHash(revision) {
                let lowered = revision.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !commits.contains(lowered) { commits.append(lowered) }
            }
        }
        return commits
    }

    /// The shared n-gram table, one of `tables` (names in the repository), that
    /// the installation at `installationLink` links as its target's last part.
    /// Splash 1.8.0 keeps it for the installation's next start whatever its own
    /// choice is (`install/upstream.py:_keeping_table`), read from the record
    /// whether or not the assembly still verifies. A record Splash would
    /// discard (`isWellFormedRecord`) keeps nothing.
    static func keptTable(at installationLink: String, among tables: [String], records: AssemblyRecords) -> String? {
        let manifestPath = (installationLink as NSString).appendingPathComponent("model.json")
        guard !tables.isEmpty,
              let data = FileManager.default.contents(atPath: manifestPath),
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              isWellFormedRecord(record, records: records),
              let files = record["files"] as? [String: Any]
        else { return nil }
        for name in files.keys.sorted() where name.hasPrefix("target/") {
            guard let entry = files[name] as? [String: Any], let path = entry["path"] as? String,
                  let table = pathInSnapshot(path), tables.contains(table)
            else { continue }
            return table
        }
        return nil
    }

    /// Whether `record`, a parsed `model.json`, is of the shape Splash builds
    /// (`install/assembly.py:_well_formed`); Splash discards any other.
    static func isWellFormedRecord(_ record: [String: Any], records: AssemblyRecords) -> Bool {
        func isInt(_ value: Any?) -> Bool {
            guard let number = value as? NSNumber else { return false }
            return CFGetTypeID(number) != CFBooleanGetTypeID() && CFNumberIsFloatType(number) == false
        }
        func isBool(_ value: Any?) -> Bool {
            guard let number = value as? NSNumber else { return false }
            return CFGetTypeID(number) == CFBooleanGetTypeID()
        }
        func isHex(_ value: Any?, _ lengths: Set<Int>) -> Bool {
            guard let text = value as? String, lengths.contains(text.count) else { return false }
            return text.allSatisfy { $0.isASCII && $0.isHexDigit }
        }
        func isSafePath(_ name: String) -> Bool {
            let parts = name.split(separator: "/", omittingEmptySubsequences: false)
            return !name.isEmpty && !name.hasPrefix("/") && !name.hasSuffix("/")
                && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
                && !name.contains(where: { "\\*?[]".contains($0) })
                && name.unicodeScalars.allSatisfy { $0.value >= 32 }
        }
        let optional: Set<String> = ["vision_unavailable", "quantizable_weights", "reasoning"]
        let required: Set<String> = ["version", "model", "family", "target_format", "vision_format", "sources", "files"]
        let isGGUF = (record["target_format"] as? String) == "gguf"
        guard Set(record.keys).subtracting(optional) == required.union(isGGUF ? ["metadata"] : []),
              record["vision_unavailable"] == nil || record["vision_unavailable"] is String,
              record["quantizable_weights"] == nil || record["quantizable_weights"] is NSNull
                  || isBool(record["quantizable_weights"]),
              record["reasoning"] == nil || record["reasoning"] is NSNull || record["reasoning"] is [String: Any],
              record["vision_unavailable"] == nil || (record["vision_format"] as? String) == "none",
              isInt(record["version"]), (record["version"] as? Int) == 1,
              record["model"] is String, record["family"] is String,
              let targetFormat = record["target_format"] as? String, ["mlx-affine", "gguf"].contains(targetFormat),
              let visionFormat = record["vision_format"] as? String, ["none", "safetensors", "gguf"].contains(visionFormat),
              !isGGUF || isHex(record["metadata"], [64]),
              // Splash 1.8.1 adds a third source, the release whose tokenizer
              // serves a Qwen4 checkpoint that keeps only a tiktoken one.
              let sources = record["sources"] as? [String: Any],
              Set(sources.keys).subtracting(["tokenizer"]) == ["target", "draft"],
              let files = record["files"] as? [String: Any]
        else { return false }
        for source in sources.values {
            guard let source = source as? [String: Any], Set(source.keys) == ["repo", "revision"],
                  source["repo"] is String,
                  source["revision"] is NSNull || isHex(source["revision"], [40])
            else { return false }
        }
        for (name, entry) in files {
            guard isSafePath(name), let entry = entry as? [String: Any],
                  Set(entry.keys).subtracting(records == .withoutChangeTime ? ["ctime_ns"] : [])
                      == Set(["path", "bytes", "mtime_ns", "digest"] + (records == .withChangeTime ? ["ctime_ns"] : [])),
                  entry["path"] is String,
                  isInt(entry["bytes"]), isInt(entry["mtime_ns"]),
                  records == .withoutChangeTime || isInt(entry["ctime_ns"]),
                  isHex(entry["digest"], [40, 64])
            else { return false }
        }
        return true
    }

    /// `path` below the Hub snapshot folder it lies in, `ngram/X.gguf` for
    /// `.../snapshots/<commit>/ngram/X.gguf` (`install/hub.py:snapshot_of`); nil
    /// for a path outside any snapshot.
    static func pathInSnapshot(_ path: String) -> String? {
        let parts = (path as NSString).pathComponents
        var index = parts.count - 2
        while index >= 1 {
            if parts[index - 1] == "snapshots" {
                return parts[(index + 1)...].joined(separator: "/")
            }
            index -= 1
        }
        return nil
    }

    /// Whether `link` resolves to a Splash assembly that verifies
    /// (`install/assembly.py:verify`): its `model.json` is well-formed, and each
    /// assembly path still links the file it records, with the recorded size
    /// and times: the change time too before Splash 1.9.0, which records none
    /// (`records`). The content digest is not recomputed. The files under
    /// `prefixes` are left out, as Splash leaves out those a start does not
    /// use.
    static func hasVerifiedAssembly(at link: String, records: AssemblyRecords) -> Bool {
        hasVerifiedAssembly(at: link, records: records, skipping: [])
    }

    ///
    /// With `acceptingRetimed`, a file whose times differ from its record's is
    /// accepted when its content has the recorded digest, as Splash accepts
    /// the files of an assembly it derives from an installation (from 1.8.1:
    /// a start with a LoRA adapter or a local draft). Reading the file takes
    /// time, so call it off the main thread.
    static func hasVerifiedAssembly(
        at link: String, records: AssemblyRecords, skipping prefixes: [String], acceptingRetimed: Bool = false
    ) -> Bool {
        let manifestPath = (link as NSString).appendingPathComponent("model.json")
        guard let data = FileManager.default.contents(atPath: manifestPath),
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              isWellFormedRecord(record, records: records),
              let files = record["files"] as? [String: [String: Any]],
              !files.isEmpty
        else { return false }

        func nanoseconds(_ time: timespec) -> Int64 {
            Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec)
        }
        let checked = files.filter { name, _ in !prefixes.contains { name.hasPrefix($0) } }
        guard !checked.isEmpty else { return false }
        for (name, entry) in checked {
            let linkPath = (link as NSString).appendingPathComponent(name)
            guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: linkPath),
                  destination == (entry["path"] as? String)
            else { return false }
            var fileStat = stat()
            guard stat(linkPath, &fileStat) == 0,
                  Int64(fileStat.st_size) == (entry["bytes"] as? NSNumber)?.int64Value
            else { return false }
            let sameTimes = nanoseconds(fileStat.st_mtimespec) == (entry["mtime_ns"] as? NSNumber)?.int64Value
                && (records == .withoutChangeTime
                    || nanoseconds(fileStat.st_ctimespec) == (entry["ctime_ns"] as? NSNumber)?.int64Value)
            if !sameTimes {
                guard acceptingRetimed, let digest = entry["digest"] as? String,
                      contentDigest(atPath: linkPath, as: digest) == digest
                else { return false }
            }
        }
        return true
    }

    /// The digest of the file's content in the scheme of `recorded`
    /// (`install/assembly.py:_digest_of`): the SHA-256 for 64 hexadecimal
    /// digits, else the Git blob SHA-1. Nil when the file cannot be read.
    static func contentDigest(atPath path: String, as recorded: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        func read<H: HashFunction>(_ hasher: inout H) -> Bool {
            do {
                // `read` answers nil, not empty data, at the end of the file.
                while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
                return true
            } catch {
                return false
            }
        }
        if recorded.count == 64 {
            var hasher = SHA256()
            return read(&hasher) ? hasher.finalize().map { String(format: "%02x", $0) }.joined() : nil
        }
        // `stat` follows a link to the file; `attributesOfItem` would size the link.
        var fileStat = stat()
        guard stat(path, &fileStat) == 0 else { return nil }
        var hasher = Insecure.SHA1()
        hasher.update(data: Data("blob \(fileStat.st_size)\0".utf8))
        return read(&hasher) ? hasher.finalize().map { String(format: "%02x", $0) }.joined() : nil
    }

    private static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Encodes a string or nil the way Python's `json.dumps(..., separators=(",", ":"))`
    /// does (`ensure_ascii=True`, without escaping `/`).
    private static func pythonJSON(_ value: String?) -> String {
        guard let value else { return "null" }
        var out = "\""
        for unit in value.utf16 {
            switch unit {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x20...0x7E:
                out.append(Character(UnicodeScalar(unit)!))
            default:
                out += String(format: "\\u%04x", unit)
            }
        }
        out += "\""
        return out
    }
}
