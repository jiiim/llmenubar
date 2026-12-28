// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import CryptoKit
import Darwin
import Foundation

// MARK: - Splash installed assemblies

/// What an assembly's `model.json` holds, and how Splash names the pins of
/// an installation, which the Splash release decides (`install/assembly.py`,
/// `install/hub.py`).
enum AssemblyRecords: Equatable, Sendable {
    /// Splash 1.7.8 through 1.8.2: a change time beside the modification
    /// time, and verifying compares both.
    case withChangeTime
    /// Splash 1.9.0 and 1.9.1: no change time. Its reading drops the one an
    /// earlier release recorded (`FORMER_FILE_KEYS`) and compares the
    /// modification time alone.
    case withoutChangeTime
    /// Splash 1.9.2 and later: no change time, as 1.9.0. A record may also
    /// hold `tower_sources`, the towers the release that wrote it looked
    /// for, which an earlier release discards the record for. The pins of a
    /// model on a disk that has been mounted under another name in
    /// `/Volumes` are found by the disk's recorded UUID (`hub.pin_owners`).
    case withTowerSources

    /// Whether a file record holds a change time.
    var recordsChangeTime: Bool { self == .withChangeTime }

    /// Whether a record may hold `tower_sources`.
    var recordsTowerSources: Bool { self == .withTowerSources }

    /// Whether the pins of a disk's earlier names are the model's own.
    var namesPinsByVolume: Bool { self == .withTowerSources }

    /// Whether a start links again, by a path from its own folder, a
    /// selection that an earlier release linked by the folder's absolute
    /// path (`assembly.relink`).
    var relinksSelections: Bool { self == .withTowerSources }

    /// Whether an offline start with a LoRA adapter or a local draft sets up
    /// again a base that is installed but damaged, as it does one that is not
    /// installed, instead of failing to verify it.
    var repairsDamagedBase: Bool { self == .withTowerSources }

    /// Whether recorded source repositories in `model.json` are matched
    /// case-insensitively (`hub._cached_commits`).
    var matchesRecordedRepositoryCaseInsensitively: Bool { self == .withTowerSources }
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
            let exactFolder = SplashInstallation.assemblyFolder(of: exact, records: records)
            if fileManager.fileExists(atPath: (exactFolder as NSString).appendingPathComponent("model.json")) { return .found(exact) }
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
                      let data = fileManager.contents(
                        atPath: (SplashInstallation.assemblyFolder(of: other, records: records) as NSString)
                            .appendingPathComponent("model.json")),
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
        /// changed, and Splash serves that one, failing to verify it, without
        /// going on to another base (through 1.9.1).
        case damaged
        /// The same from 1.9.2, when a file the start takes of it is gone, as
        /// a file a snapshot of the Hub cache no longer holds: that release
        /// sets the base up again, as it does one that is not installed, and
        /// succeeds when the cache holds a complete snapshot of it. The
        /// cache decides, by the pins and recorded commits of this link, and
        /// by what this installation holds, text only or in full, and under
        /// the spelling of the model it was installed with, which a cache on a
        /// case-sensitive volume keeps apart from another capitalization. A
        /// file that is there and has changed is `damaged`.
        case repairable(String, languageOnly: Bool, model: String?)

        /// The link of the installation served, when one verifies.
        var link: String? {
            if case .verified(let link) = self { return link }
            return nil
        }

        /// The link of the installation Splash sets up again, when it does.
        var repairLink: String? {
            if case .repairable(let link, _, _) = self { return link }
            return nil
        }

        /// Whether the installation Splash sets up again is the text-only
        /// one, which the cache must then hold; nil when it sets none up.
        var repairsLanguageOnly: Bool? {
            if case .repairable(_, let languageOnly, _) = self { return languageOnly }
            return nil
        }

        /// The model as the installation Splash sets up again was installed,
        /// which names its repository in the cache; nil when its record does
        /// not say.
        var repairsModel: String? {
            if case .repairable(_, _, let model) = self { return model }
            return nil
        }

        /// The draft Splash 1.9.2 needs from the cache to set an installation
        /// up again, when the cache lacks it. That is the base a start with a
        /// LoRA adapter or a local draft reuses, or, for a start with neither
        /// (`usesBase` false), the selection's own installation when it no
        /// longer verifies. It is set up without a draft of the start's: a
        /// local draft is applied to it afterwards, and a start without a
        /// draft names none, so Splash takes the family's own. A draft
        /// repository is the draft field's to check, and a revision of the
        /// family's draft is left to Splash. An intact installation needs none.
        func missingRepairDraft(
            for selection: Selection?, usesBase: Bool, records: AssemblyRecords, in cache: String
        ) -> String? {
            guard let selection else { return nil }
            let link: String
            if let repair = repairLink {
                link = repair
            } else if !usesBase, records.repairsDamagedBase, let own = selection.linkPath(),
                      !SplashInstallation.hasVerifiedAssembly(at: own, records: records) {
                link = own
            } else {
                return nil
            }
            let draft = selection.draftModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let withoutOwnDraft = draft.isEmpty
                ? selection.draftRevision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                : PathText.isAbsolute(draft)
            guard withoutOwnDraft,
                  let record = assemblyRecord(at: link, records: records),
                  let family = record["family"] as? String
            else { return nil }

            // install/families.py and install/upstream.py:family_draft. A complete
            // former draft also suffices offline. Leave unknown families to Splash.
            let repositories: [String]
            switch family {
            case "Qwen4-35B-A3B":
                repositories = ["incoai/Qwen4-35B-A3B-DFlash2", "RadixArk/Qwen4-35B-A3B-Dflash2"]
            case "Qwen3.5-122B-A10B":
                repositories = ["incoai/Ornith-1.5-122B-DFlash2"]
            case "Muse-Glimmer-1.5-30B":
                repositories = ["meta-models/Muse-Glimmer-1.5-30B-assistant"]
            case "NemoChonk-Nano-95B-A7B":
                repositories = ["tlwu/NemoChonk-Nano-95B-A7B-DFlash2"]
            case "Qwen3.8-27B", "Qwen3.6-35B-A3B", "Qwen3.8-Flash-Next", "Flint", "Inkling-2-Mini":
                repositories = ["incoai/\(family)-DFlash2"]
            default:
                return nil
            }
            for repository in repositories {
                if ModelCache.holdsDraft(repository, installationLink: link, records: records, in: cache) { return nil }
            }
            return repositories.first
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
                if hasVerifiedAssembly(at: link, records: records, skipping: base.skipping, acceptingRetimed: true) {
                    return .verified(link)
                }
                // Splash sets a base up again when a file it takes is gone
                // (`cached.present`), and serves it, failing to verify it,
                // when each is there.
                return records.repairsDamagedBase && !holdsRecordedFiles(at: link, records: records, skipping: base.skipping)
                    ? .repairable(
                        link, languageOnly: base.selection.languageOnly,
                        model: assemblyRecord(at: link, records: records)?["model"] as? String)
                    : .damaged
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

    /// What `pin_owners` reads of the Mac to find the names a disk had: the
    /// disks in `/Volumes`, the UUID of the volume that holds a path, and the
    /// records of whose each pin is (`PIN_OWNERS`, the `pin-owners` folder of
    /// Splash's Application Support folder).
    struct PinOwnerProbe: Sendable {
        /// The UUID of the volume that holds `path`, or its nearest folder
        /// that is there.
        var volume: @Sendable (String) -> String?
        /// The paths of the disks in `/Volumes`.
        var disks: @Sendable () -> [String]
        /// The owner, link and volume each record names.
        var records: @Sendable () -> [(owner: String, link: String, volume: String)]

        static func system(home: String = NSHomeDirectory()) -> PinOwnerProbe {
            PinOwnerProbe(
                volume: { path in
                    var folder = path
                    while !FileManager.default.fileExists(atPath: folder) {
                        let parent = (folder as NSString).deletingLastPathComponent
                        if parent == folder { return nil }
                        folder = parent
                    }
                    return try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.volumeUUIDStringKey])
                        .volumeUUIDString
                },
                disks: {
                    ((try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? [])
                        .sorted().map { "/Volumes/" + $0 }
                },
                records: {
                    let folder = home + "/Library/Application Support/Splash/pin-owners"
                    return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted().compactMap { name in
                        guard let data = FileManager.default.contents(atPath: folder + "/" + name),
                              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let link = record["link"] as? String, let volume = record["volume"] as? String
                        else { return nil }
                        return (name, link, volume)
                    }
                }
            )
        }
    }

    /// The `refs/splash/<owner>` folder names Splash uses for pins of
    /// `installationLink` (`install/hub.py:pin_owners`): the SHA-256 of the
    /// resolved path with each component spelled as its parent directory lists
    /// it, plus the SHA-256 of the resolved parent with the link's own name.
    /// From Splash 1.9.2 (`records`) the parent is the path the kernel gives
    /// it, and a link on a disk in `/Volumes` also has the owners that
    /// recorded a name the disk had before, found by the UUID of its volume.
    static func pinOwners(
        for installationLink: String,
        records: AssemblyRecords = .withTowerSources,
        probe: PinOwnerProbe = .system()
    ) -> [String] {
        let (rawParent, name) = splitParentAndName(installationLink)
        let parent = resolvePath(rawParent)
        let earlier = parent == "/" ? "/\(name)" : "\(parent)/\(name)"
        let named = records.namesPinsByVolume ? joined(kernelPath(of: parent), name) : earlier

        var listed = "/"
        for component in named.split(separator: "/", omittingEmptySubsequences: true).map(String.init) {
            let entry = listedEntry(in: listed, named: component)
            listed = listed == "/" ? "/\(entry)" : "\(listed)/\(entry)"
        }

        var owners = [sha256Hex(listed)]
        let earlierHash = sha256Hex(earlier)
        if !owners.contains(earlierHash) { owners.append(earlierHash) }
        guard records.namesPinsByVolume, isOnVolumes(listed),
              let volume = probe.volume(splitParentAndName(listed).parent)
        else { return owners }
        for record in probe.records() where record.volume == volume && !owners.contains(record.owner) {
            if onVolume(record.link, volume, probe: probe) == listed { owners.append(record.owner) }
        }
        return owners
    }

    private static func joined(_ parent: String, _ name: String) -> String {
        parent == "/" ? "/\(name)" : "\(parent)/\(name)"
    }

    /// Whether `path` is `/Volumes` or lies in it (`path.is_relative_to(VOLUMES)`).
    private static func isOnVolumes(_ path: String) -> Bool {
        path == "/Volumes" || path.hasPrefix("/Volumes/")
    }

    /// `path`, there or not, on the disk of UUID `volume` by the name it has
    /// now; nil while that disk is not mounted (`install/hub.py:_on_volume`).
    /// A path outside `/Volumes` stays as it is.
    static func onVolume(_ path: String, _ volume: String, probe: PinOwnerProbe) -> String? {
        let normalized = "/" + path.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
        guard isOnVolumes(normalized), probe.volume(normalized) != volume else { return normalized }
        let rest = normalized.split(separator: "/", omittingEmptySubsequences: true).dropFirst(2).map(String.init)
        for disk in probe.disks() where probe.volume(disk) == volume {
            return ([disk] + rest).joined(separator: "/")
        }
        return nil
    }

    /// `folder` as the kernel names it, by the nearest folder of it that
    /// opens (`install/hub.py:_kernel_path`): a path through
    /// `/System/Volumes/Data` is the one without it.
    static func kernelPath(of folder: String) -> String {
        var there = folder
        var rest: [String] = []
        while true {
            let descriptor = open(there, O_RDONLY | O_DIRECTORY)
            if descriptor >= 0 {
                defer { close(descriptor) }
                var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
                if fcntl(descriptor, F_GETPATH, &buffer) == 0 {
                    let base = String(cString: buffer)
                    return rest.reversed().reduce(base) { joined($0, $1) }
                }
            }
            guard there != "/" else { return folder }
            let (parent, name) = splitParentAndName(there)
            rest.append(name)
            there = parent
        }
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
    /// Splash 1.9.2+ matches recorded repository IDs case-insensitively; earlier
    /// releases compare them exactly.
    static func recordedSourceCommits(
        of repository: String, at installationLink: String, records: AssemblyRecords
    ) -> [String] {
        let manifestPath = (assemblyFolder(of: installationLink, records: records) as NSString)
            .appendingPathComponent("model.json")
        guard let data = FileManager.default.contents(atPath: manifestPath),
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sources = record["sources"] as? [String: Any]
        else { return [] }
        let caseInsensitive = records.matchesRecordedRepositoryCaseInsensitively
        let target = caseInsensitive ? repository.lowercased() : repository
        var commits: [String] = []
        for key in ["target", "draft"] {
            if let source = sources[key] as? [String: Any],
               let repo = source["repo"] as? String,
               (caseInsensitive ? repo.lowercased() : repo) == target,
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
        guard !tables.isEmpty,
              let record = assemblyRecord(at: installationLink, records: records),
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
        // Splash 1.9.2 adds `tower_sources`, an int, to a record that says why
        // it has no tower or that holds an affine-quantized one; a record
        // without a tower to explain keeps no such count.
        var optional: Set<String> = ["vision_unavailable", "quantizable_weights", "reasoning"]
        if records.recordsTowerSources { optional.insert("tower_sources") }
        let required: Set<String> = ["version", "model", "family", "target_format", "vision_format", "sources", "files"]
        let isGGUF = (record["target_format"] as? String) == "gguf"
        guard Set(record.keys).subtracting(optional) == required.union(isGGUF ? ["metadata"] : []),
              record["tower_sources"] == nil || isInt(record["tower_sources"]),
              record["tower_sources"] == nil || record["vision_unavailable"] != nil
                  || (record["vision_format"] as? String) != "none",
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
                  Set(entry.keys).subtracting(records.recordsChangeTime ? [] : ["ctime_ns"])
                      == Set(["path", "bytes", "mtime_ns", "digest"] + (records.recordsChangeTime ? ["ctime_ns"] : [])),
                  entry["path"] is String,
                  isInt(entry["bytes"]), isInt(entry["mtime_ns"]),
                  !records.recordsChangeTime || isInt(entry["ctime_ns"]),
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

    /// The folder of the assembly the selection `link` names. From Splash 1.9.2
    /// a start first links again, by a path from its own folder, each selection
    /// an earlier release linked by the absolute path of the models folder,
    /// which a rename of that folder leaves pointing nowhere
    /// (`install/assembly.py:relink`): the assembly is the folder of that name
    /// in the models folder's `.resolved`, when it is there. Any other link
    /// is its own folder.
    static func assemblyFolder(of link: String, records: AssemblyRecords) -> String {
        guard records.relinksSelections,
              let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: link),
              destination.hasPrefix("/")
        else { return link }
        let models = ((link as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        let resolved = (models as NSString)
            .appendingPathComponent(".resolved/" + (destination as NSString).lastPathComponent)
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: resolved, isDirectory: &isFolder) && isFolder.boolValue
            ? resolved : link
    }

    /// Whether the record of the assembly `link` names is one Splash reads and
    /// each file it records, besides those under `prefixes` and the LoRA
    /// adapter's, is there in the Hub cache (`install/cached.py:present`). The
    /// files are looked for by the path the record gives; their content and
    /// times are not compared.
    static func holdsRecordedFiles(at link: String, records: AssemblyRecords, skipping prefixes: [String]) -> Bool {
        guard let record = assemblyRecord(at: link, records: records),
              let files = record["files"] as? [String: [String: Any]]
        else { return false }
        return files.allSatisfy { name, entry in
            if name.hasPrefix("lora/") || prefixes.contains(where: { name.hasPrefix($0) }) { return true }
            guard let path = entry["path"] as? String else { return false }
            return FileManager.default.fileExists(atPath: path)
        }
    }

    /// The assembly's well-formed record, even if some of its files are gone.
    private static func assemblyRecord(at link: String, records: AssemblyRecords) -> [String: Any]? {
        let manifestPath = (assemblyFolder(of: link, records: records) as NSString).appendingPathComponent("model.json")
        guard let data = FileManager.default.contents(atPath: manifestPath),
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              isWellFormedRecord(record, records: records)
        else { return nil }
        return record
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
        at selection: String, records: AssemblyRecords, skipping prefixes: [String], acceptingRetimed: Bool = false
    ) -> Bool {
        let link = assemblyFolder(of: selection, records: records)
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
                && (!records.recordsChangeTime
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
