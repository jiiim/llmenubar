// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import CryptoKit
import Darwin
import Foundation

// MARK: - Splash installed assemblies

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

        /// Whether this selection has a verified Splash assembly on disk.
        /// Touches the disk; call off the main thread.
        func hasVerifiedAssembly(home: String = NSHomeDirectory()) -> Bool {
            guard let linkPath = linkPath(home: home) else { return false }
            return SplashInstallation.hasVerifiedAssembly(at: linkPath)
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
        let draft: String?
        let draftRev: String?
        if trimmedDraft.isEmpty {
            draft = nil
            draftRev = nil
        } else if PathText.isAbsolute(trimmedDraft) {
            let expanded = PathText.expandingTilde(trimmedDraft)
            draft = resolvePath(expanded)
            draftRev = nil
        } else {
            draft = trimmedDraft
            let trimmedDraftRev = draftRevision.trimmingCharacters(in: .whitespacesAndNewlines)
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

    /// Whether `link` resolves to a Splash assembly whose `model.json` is
    /// well-formed and every linked file still exists with its recorded size.
    static func hasVerifiedAssembly(at link: String) -> Bool {
        let manifestPath = (link as NSString).appendingPathComponent("model.json")
        guard let data = FileManager.default.contents(atPath: manifestPath),
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (record["version"] as? Int) == 1,
              let sources = record["sources"] as? [String: Any],
              sources["target"] is [String: Any],
              sources["draft"] is [String: Any],
              let files = record["files"] as? [String: [String: Any]],
              !files.isEmpty
        else { return false }

        for (name, entry) in files {
            guard !name.isEmpty, !name.hasPrefix("/"),
                  !name.split(separator: "/").contains(".."),
                  let targetPath = entry["path"] as? String, !targetPath.isEmpty
            else { return false }
            let linkPath = (link as NSString).appendingPathComponent(name)
            guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: linkPath),
                  destination == targetPath
            else { return false }
            var fileStat = stat()
            guard stat(linkPath, &fileStat) == 0 else { return false }
            if let recordedBytes = (entry["bytes"] as? NSNumber)?.int64Value,
               Int64(fileStat.st_size) != recordedBytes {
                return false
            }
        }
        return true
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
