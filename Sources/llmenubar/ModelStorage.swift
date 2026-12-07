// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Foundation

/// A file of a Hugging Face repository, as the Hub lists it.
struct HubFile: Equatable, Sendable {
    let name: String
    /// Nil when the Hub did not give a size; that is not zero bytes.
    let bytes: Int64?
}

/// Which of a repository's files Splash fetches for a model, so the space it
/// needs can be told before the download starts. This follows Splash's own
/// choice closely, not exactly: Splash prints the real size when it starts.
enum HubModelFiles {
    /// `owner/repo` and the variant after a colon, or nil for text that is
    /// not a model ID yet.
    static func parse(_ model: String) -> (repository: String, variant: String?)? {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SplashModel.isModelID(trimmed) else { return nil }
        let parts = trimmed.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: true)
        guard let repository = parts.first else { return nil }
        return (String(repository), parts.count == 2 ? String(parts[1]) : nil)
    }

    private static let ignored: Set<String> = ["md", "gitattributes", "png", "jpg", "jpeg", "gif", "svg", "txt"]

    /// The folder of the n-gram table a repository stores once for all of its
    /// root split GGUFs, as the last part of each (Splash 1.7.8).
    private static let sharedTables = "ngram/"

    private static func isGGUF(_ file: HubFile) -> Bool {
        file.name.lowercased().hasSuffix(".gguf")
    }

    private static func isProjector(_ file: HubFile) -> Bool {
        file.name.lowercased().contains("mmproj")
    }

    /// A file published beside a model, which Splash never fetches: an MTP
    /// head (`mtp-*.gguf`) or an importance matrix (`imatrix*.gguf`,
    /// `*-imatrix.gguf`, `*.imatrix.gguf`).
    private static func isCompanion(_ file: HubFile) -> Bool {
        let stem = ((file.name as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        return stem.hasPrefix("mtp-") || stem.hasPrefix("imatrix")
            || stem.hasSuffix(".imatrix") || stem.hasSuffix("-imatrix")
    }

    /// The table Splash takes: the Q8_0 one, else the only one.
    private static func sharedTable(in files: [HubFile]) -> HubFile? {
        let tables = files.filter { file in
            file.name.hasPrefix(sharedTables) && file.name.hasSuffix(".gguf")
                && !file.name.dropFirst(sharedTables.count).contains("/")
        }
        let q8 = tables.filter { $0.name.lowercased().hasSuffix("-q8_0.gguf") }
        if q8.count == 1 { return q8[0] }
        return tables.count == 1 ? tables[0] : nil
    }

    /// Whether any root split GGUF in `files` holds parts 1 to N - 1 of N parts
    /// (so its last part is the repository's shared n-gram table).
    private static func lacksLastPart(_ files: [HubFile]) -> Bool {
        var groups: [String: (count: Int, parts: Set<Int>, valid: Bool)] = [:]
        for file in files where !file.name.contains("/") {
            guard let suffix = file.name.range(of: #"-\d{5}-of-\d{5}\.gguf$"#, options: .regularExpression)
            else { continue }
            let numbers = file.name[suffix].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            guard numbers.count == 2, numbers[1] > 1 else { continue }
            let key = String(file.name[..<suffix.lowerBound])
            var group = groups[key] ?? (numbers[1], [], true)
            if group.count != numbers[1] {
                group.valid = false
            } else {
                group.parts.insert(numbers[0])
            }
            groups[key] = group
        }
        return groups.values.contains { $0.valid && $0.parts == Set(1..<$0.count) }
    }

    /// Whether `files`, chosen by `needed`, hold every part of each split GGUF:
    /// all of its parts, or for a root split GGUF all but the last with the
    /// shared n-gram table in its place.
    static func isWhole(_ files: [HubFile]) -> Bool {
        let hasTable = files.contains { $0.name.hasPrefix(sharedTables) }
        var groups: [String: (count: Int, parts: Set<Int>)] = [:]
        for file in files where !file.name.hasPrefix(sharedTables) {
            guard let range = file.name.range(of: #"-\d{5}-of-\d{5}\.gguf$"#, options: .regularExpression) else { continue }
            let numbers = file.name[range].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            guard numbers.count == 2, numbers[0] >= 1, numbers[1] >= 1 else { return false }
            let key = String(file.name[..<range.lowerBound])
            var group = groups[key] ?? (numbers[1], [])
            guard group.count == numbers[1] else { return false }
            group.parts.insert(numbers[0])
            groups[key] = group
        }
        return groups.allSatisfy { key, group in
            let isRoot = !key.contains("/")
            return group.parts == Set(1...group.count)
                || (isRoot && hasTable && group.count > 1 && group.parts == Set(1..<group.count))
        }
    }

    private struct RootGGUFTargetKey: Hashable {
        let model: String
        let isSplit: Bool
    }

    /// The single root GGUF target Splash selects when a repository has no
    /// safetensors checkpoint and no `:VARIANT` was named: the root targets'
    /// only model name (preferring a whole file over split parts of the same
    /// name), with the shared n-gram table when a split target lacks only its
    /// last part. Empty when there are none or several root model names.
    static func singleRootGGUF(in files: [HubFile]) -> [HubFile] {
        var targets: [RootGGUFTargetKey: [HubFile]] = [:]
        for file in files where !file.name.contains("/") && isGGUF(file) && !isProjector(file) && !isCompanion(file) {
            if let suffix = file.name.range(of: #"-\d{5}-of-\d{5}\.gguf$"#, options: .regularExpression) {
                let model = String(file.name[..<suffix.lowerBound])
                targets[RootGGUFTargetKey(model: model, isSplit: true), default: []].append(file)
            } else {
                let model = String(file.name.dropLast(5))
                targets[RootGGUFTargetKey(model: model, isSplit: false), default: []].append(file)
            }
        }
        let names = Set(targets.keys.map(\.model))
        guard names.count == 1, let onlyName = names.first else { return [] }
        if let whole = targets[RootGGUFTargetKey(model: onlyName, isSplit: false)] {
            return whole
        }
        guard var parts = targets[RootGGUFTargetKey(model: onlyName, isSplit: true)] else { return [] }
        if lacksLastPart(parts), let table = sharedTable(in: files) {
            parts.append(table)
        }
        return parts
    }

    /// The files a start fetches. A GGUF variant is the GGUF file or the shards
    /// whose name carries it, plus the vision projector unless the model is
    /// served as text only; a repository with no variant is its safetensors
    /// weights and configuration, or its single root GGUF target when it holds
    /// no safetensors checkpoint.
    static func needed(from files: [HubFile], variant: String?, languageOnly: Bool) -> [HubFile] {
        guard let variant else {
            if files.contains(where: { $0.name.lowercased().hasSuffix(".safetensors") }) {
                return files.filter { file in
                    let ext = (file.name as NSString).pathExtension.lowercased()
                    return !isGGUF(file) && !ignored.contains(ext) && !file.name.hasPrefix(".")
                }
            }
            let weights = singleRootGGUF(in: files)
            guard !weights.isEmpty else { return [] }
            guard !languageOnly else { return weights }
            let projector = files.filter(isProjector).min { ($0.bytes ?? .max) < ($1.bytes ?? .max) }
            return weights + (projector.map { [$0] } ?? [])
        }
        let escaped = NSRegularExpression.escapedPattern(for: variant.lowercased())
        let pattern = try? NSRegularExpression(pattern: "(^|[-./])\(escaped)([-./]|$)")
        var weights = files.filter { file in
            guard isGGUF(file), !isProjector(file), !isCompanion(file), !file.name.hasPrefix(sharedTables) else { return false }
            let name = file.name.lowercased()
            return pattern?.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
        }
        if lacksLastPart(weights), let table = sharedTable(in: files) {
            weights.append(table)
        }
        guard !languageOnly else { return weights }
        let projector = files.filter(isProjector).min { ($0.bytes ?? .max) < ($1.bytes ?? .max) }
        return weights + (projector.map { [$0] } ?? [])
    }

    /// The files of `repository`, from the Hub. Nil when it does not answer.
    static func listingURL(repository: String, revision: String) -> URL? {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard let encoded = (revision.isEmpty ? "main" : revision).addingPercentEncoding(withAllowedCharacters: safe) else { return nil }
        return URL(string: "https://huggingface.co/api/models/\(repository)/revision/\(encoded)?blobs=true")
    }

    /// The listing request. A token goes in the `Authorization` header, for a
    /// private or gated repository, and only to huggingface.co.
    static func listingRequest(repository: String, revision: String, token: String = "") -> URLRequest? {
        guard let url = listingURL(repository: repository, revision: revision) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 8)
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if HubTokenCheck.isSendable(token), url.host == "huggingface.co" {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    static func fetch(repository: String, revision: String = "", token: String = "") async -> [HubFile]? {
        await fetchListing(repository: repository, revision: revision, token: token)?.files
    }

    static func fetchListing(repository: String, revision: String, token: String = "") async -> (files: [HubFile], commit: String)? {
        guard let request = listingRequest(repository: repository, revision: revision, token: token) else { return nil }
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let files = decode(data),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let commit = object["sha"] as? String,
              !commit.isEmpty, commit.allSatisfy({ $0.isHexDigit }) else { return nil }
        return (files, commit)
    }

    static func decode(_ data: Data) -> [HubFile]? {
        struct Listing: Decodable {
            struct Sibling: Decodable {
                let rfilename: String
                let size: Int64?
            }
            let siblings: [Sibling]?
        }
        guard let siblings = (try? JSONDecoder().decode(Listing.self, from: data))?.siblings else { return nil }
        return siblings.map { HubFile(name: $0.rfilename, bytes: $0.size) }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: TokenRedirectGuard(), delegateQueue: nil)
    }()
}

/// Drops the token from a redirect that leaves huggingface.co, so it never
/// reaches another host.
final class TokenRedirectGuard: NSObject, URLSessionTaskDelegate {
    static func redirected(_ request: URLRequest) -> URLRequest {
        guard request.url?.host != "huggingface.co" else { return request }
        var request = request
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        return request
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Self.redirected(request))
    }
}

/// Whether a model fits where it would download.
struct ModelStorageReport: Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        /// The Hub did not say, or the text is no model ID.
        case unknown
        /// Every file is in the cache already.
        case alreadyDownloaded
        /// `bytes` still to fetch, and there is room.
        case fits(bytes: Int64)
        case wontFit(bytes: Int64)
    }

    let location: ModelCache.Location
    /// Free bytes on the cache's volume; nil when the volume is not mounted.
    let freeBytes: Int64?
    let outcome: Outcome

    /// Room left over for what else a download writes: a draft, the
    /// installation's own files and the volume's working space.
    static let slackBytes: Int64 = 1_000_000_000

    /// With no free-space reading (the volume is not mounted) nothing can be said
    /// about fitting; the view says the disk is not connected.
    static func outcome(neededBytes: Int64, freeBytes: Int64?) -> Outcome {
        guard let freeBytes else { return .unknown }
        return freeBytes >= neededBytes + slackBytes ? .fits(bytes: neededBytes) : .wontFit(bytes: neededBytes)
    }

    /// Work out what `model` needs beyond what the cache at `location` holds.
    /// `listing` is the repository's files, which `assess` fetches when it is
    /// nil.
    static func assess(
        model: String,
        languageOnly: Bool,
        location: ModelCache.Location,
        listing: [HubFile]? = nil,
        revision: String = "",
        resolvedCommit: String? = nil,
        token: String = ""
    ) async -> ModelStorageReport {
        let free = ModelCache.freeBytes(at: location.path)
        guard let parsed = HubModelFiles.parse(model) else {
            return ModelStorageReport(location: location, freeBytes: free, outcome: .unknown)
        }
        let files: [HubFile]
        var commit = resolvedCommit
        if let listing {
            files = listing
        } else if let fetched = await HubModelFiles.fetchListing(repository: parsed.repository, revision: revision, token: token) {
            files = fetched.files
            commit = fetched.commit
        } else {
            return ModelStorageReport(location: location, freeBytes: free, outcome: .unknown)
        }
        let needed = HubModelFiles.needed(from: files, variant: parsed.variant, languageOnly: languageOnly)
        guard !needed.isEmpty else {
            return ModelStorageReport(location: location, freeBytes: free, outcome: .unknown)
        }
        // Splash chooses among a repository's projectors by content, so any
        // projector already in the cache means the model's vision is there.
        let projectors = files.filter { $0.name.lowercased().contains("mmproj") }
        let hasProjector = projectors.contains { ModelCache.holds($0.name, of: parsed.repository, in: location.path, commit: commit) }
        let missing = needed.filter { file in
            if file.name.lowercased().contains("mmproj"), hasProjector { return false }
            return !ModelCache.holds(file.name, of: parsed.repository, in: location.path, commit: commit)
        }
        return report(missing: missing, location: location, freeBytes: free)
    }

    /// What is left to fetch of `missing`, which is none when it is empty.
    private static func report(missing: [HubFile], location: ModelCache.Location, freeBytes free: Int64?) -> ModelStorageReport {
        if missing.isEmpty {
            return ModelStorageReport(location: location, freeBytes: free, outcome: .alreadyDownloaded)
        }
        // A file whose size the Hub left out cannot be added up; claiming a
        // total would claim a fit that nothing supports.
        let sizes = missing.compactMap(\.bytes)
        guard sizes.count == missing.count else {
            return ModelStorageReport(location: location, freeBytes: free, outcome: .unknown)
        }
        let bytes = sizes.reduce(0, +)
        return ModelStorageReport(location: location, freeBytes: free, outcome: outcome(neededBytes: bytes, freeBytes: free))
    }

    static let draftConfigFile = "config.json"
    static let draftWeightsFile = "model.safetensors"
    static let draftIndexFile = "model.safetensors.index.json"
    static let draftMaskEmbeddingFile = "mask_embedding.safetensors"

    /// The files of a draft repository Splash fetches: `config.json`, either
    /// `model.safetensors` or a sharded `model.safetensors.index.json` with
    /// its root safetensors shards, and `mask_embedding.safetensors` when present.
    static func neededDraftFiles(from files: [HubFile]) -> [HubFile]? {
        guard let config = files.first(where: { $0.name == draftConfigFile }) else { return nil }
        var needed = [config]
        if let index = files.first(where: { $0.name == draftIndexFile }) {
            let shards = files.filter {
                !$0.name.contains("/")
                    && $0.name.hasSuffix(".safetensors")
                    && $0.name != draftMaskEmbeddingFile
            }
            guard !shards.isEmpty else { return nil }
            needed.append(index)
            needed.append(contentsOf: shards)
        } else if let weights = files.first(where: { $0.name == draftWeightsFile }) {
            needed.append(weights)
        } else {
            return nil
        }
        if let mask = files.first(where: { $0.name == draftMaskEmbeddingFile }) {
            needed.append(mask)
        }
        return needed
    }

    /// Work out what a DFlash2 draft repository needs beyond the cache: its
    /// configuration and weights, from the revision chosen.
    static func assessDraft(
        _ repository: String,
        location: ModelCache.Location,
        listing: [HubFile]? = nil,
        revision: String = "",
        resolvedCommit: String? = nil,
        token: String = ""
    ) async -> ModelStorageReport {
        let free = ModelCache.freeBytes(at: location.path)
        let unknown = ModelStorageReport(location: location, freeBytes: free, outcome: .unknown)
        let trimmed = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SplashModel.isRepositoryID(trimmed) else { return unknown }
        let files: [HubFile]
        var commit = resolvedCommit
        if let listing {
            files = listing
        } else if let fetched = await HubModelFiles.fetchListing(repository: trimmed, revision: revision, token: token) {
            files = fetched.files
            commit = fetched.commit
        } else {
            return unknown
        }
        guard let needed = neededDraftFiles(from: files) else { return unknown }
        let missing = needed.filter {
            !ModelCache.holds($0.name, of: trimmed, in: location.path, commit: commit)
        }
        return report(missing: missing, location: location, freeBytes: free)
    }

    /// Work out what a loop adapter named `OWNER/REPO:FOLDER` needs beyond the
    /// cache: its two files, from the repository's current revision.
    static func assessLoopAdapter(
        _ adapter: String,
        location: ModelCache.Location,
        listing: [HubFile]? = nil,
        resolvedCommit: String? = nil,
        token: String = ""
    ) async -> ModelStorageReport {
        let free = ModelCache.freeBytes(at: location.path)
        let unknown = ModelStorageReport(location: location, freeBytes: free, outcome: .unknown)
        guard let parsed = SplashOptionValues.hubLoopAdapter(adapter) else { return unknown }
        let files: [HubFile]
        var commit = resolvedCommit
        if let listing {
            files = listing
        } else if let fetched = await HubModelFiles.fetchListing(repository: parsed.repository, revision: "", token: token) {
            files = fetched.files
            commit = fetched.commit
        } else {
            return unknown
        }
        let names = SplashOptionValues.loopAdapterFiles.map { "\(parsed.folder)/\($0)" }
        let needed = files.filter { names.contains($0.name) }
        guard needed.count == names.count else { return unknown }
        let missing = needed.filter {
            !ModelCache.holds($0.name, of: parsed.repository, in: location.path, commit: commit)
        }
        return report(missing: missing, location: location, freeBytes: free)
    }
}

/// Assessment identity is stored with its result, not just used to launch a task.
struct ModelStorageCheck: Hashable {
    let model: String
    let languageOnly: Bool
    let location: ModelCache.Location
    let revision: String
    /// Whether a token goes with the request. The token is not kept here, but
    /// adding or removing one is a different check.
    var authenticated = false
    /// When on, status is read from the cache alone without contacting the Hub.
    var offline = false
    /// Whether the selected Splash release matches the offline rules and layout
    /// checked locally; when false while offline, status stays silent.
    var offlineChecksMatch = false
    /// The Splash installation selection checked beside the Hub cache when offline.
    var installedSelection: SplashInstallation.Selection? = nil
}

struct ModelStorageResult {
    let check: ModelStorageCheck
    let report: ModelStorageReport
    func report(for current: ModelStorageCheck) -> ModelStorageReport? {
        check == current ? report : nil
    }
}
