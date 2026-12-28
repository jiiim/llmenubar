// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Foundation

/// A file of a Hugging Face repository, as the Hub lists it.
struct HubFile: Equatable, Sendable {
    let name: String
    /// Nil when the Hub did not give a size; that is not zero bytes.
    let bytes: Int64?
    /// What the Hugging Face cache names the file's blob: the SHA-256 of a
    /// large file, or the Git blob ID of a small one. The same bytes keep
    /// the name across revisions. Nil when the Hub did not give one.
    var hash: String? = nil
}

/// Which of a repository's files Splash fetches for a model, so the space it
/// needs can be told before the download starts. This follows Splash's own
/// choice closely, not exactly: Splash prints the real size when it starts.
/// How a split GGUF without its last part chooses among the shared n-gram
/// tables of its repository, which depends on the Splash release.
enum SharedTableRule: Equatable, Sendable {
    /// Splash 1.7.8: the Q8_0 table, else the only one.
    case q8First
    /// Splash 1.8.0 and later: the only table, else the BF16 one, else the
    /// Q8_0 one. `:VARIANT-ngram-TYPE` names another, and an installation
    /// keeps the table it has.
    case bf16First

    /// Whether the engine updates a weight file from an older commit's cached
    /// copy (`install/delta.py`), which Splash 1.8.0 added.
    var updatesCachedCopies: Bool { self == .bf16First }
}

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
    /// root split GGUFs, as the last part of each (Splash 1.7.8 and later).
    private static let sharedTables = "ngram/"

    private static func isGGUF(_ file: HubFile) -> Bool {
        file.name.lowercased().hasSuffix(".gguf")
    }

    private static func isProjector(_ file: HubFile) -> Bool {
        file.name.lowercased().contains("mmproj")
    }

    /// Root GGUF vision projector files (`mmproj*.gguf`), matching Splash's
    /// `select_vision` (`root_ggufs` + `projector_named`).
    static func rootProjectors(in names: [String]) -> [String] {
        names.filter { name in
            !name.contains("/") && name.lowercased().hasSuffix(".gguf") && name.lowercased().contains("mmproj")
        }.sorted()
    }

    /// What can be said of the projector Splash takes of a repository's.
    enum ProjectorChoice: Equatable {
        case takes(HubFile, cached: Bool)
        /// Nothing listed will do, or what the cache holds settles that two
        /// of one precision rank first, which Splash refuses.
        case noneLoads
        /// It turns on the header of a file still on the Hub.
        case uncertain
    }

    /// The root projector Splash takes of `files`, where `cachedPath` finds
    /// those in the cache. `upstream.select_vision` reads each file and takes,
    /// of the family's tower, BF16, else F32, F16, Q8_0 and, for Muse
    /// Glimmer, Q4_1. A cached file is read so, and one of another tower or of
    /// weights the family does not take is passed over. A file still on the
    /// Hub can only go by its name, and is taken to be of the family's tower.
    /// Where more than one is left, a name with no weights in it could rank
    /// anywhere, and one of two that rank first may prove to be another's.
    static func projector(
        among files: [HubFile], tower: ModelFamily.ProjectorTower?, cachedPath: (HubFile) -> String? = { _ in nil }
    ) -> ProjectorChoice {
        func rank(_ precision: SplashModel.GGUFProjectorPrecision) -> Int {
            switch precision {
            case .bf16: return 0
            case .f32: return 1
            case .f16: return 2
            case .q8_0: return 3
            case .q4_1: return 4
            }
        }
        func named(_ name: String) -> SplashModel.GGUFProjectorPrecision? {
            let name = name.lowercased()
            if name.contains("bf16") { return .bf16 }
            if name.contains("f32") { return .f32 }
            if name.contains("f16") { return .f16 }
            if name.contains("q8") { return .q8_0 }
            return name.contains("int4") || name.contains("q4") ? .q4_1 : nil
        }
        let projectors = Set(rootProjectors(in: files.map(\.name)))
        let candidates: [(file: HubFile, precision: SplashModel.GGUFProjectorPrecision?, cached: Bool)] =
            files.compactMap { file in
                guard projectors.contains(file.name) else { return nil }
                if let path = cachedPath(file) {
                    guard let found = SplashModel.ggufProjector(atPath: path),
                          tower.map({ found.type == $0.type && $0.precisions.contains(found.precision) }) ?? true
                    else { return nil }
                    return (file, found.precision, true)
                }
                let precision = named(file.name)
                if let tower, let precision, !tower.precisions.contains(precision) { return nil }
                return (file, precision, false)
            }
        guard let only = candidates.first else { return .noneLoads }
        if candidates.count == 1 { return .takes(only.file, cached: only.cached) }
        let ranked = candidates.compactMap { candidate in
            candidate.precision.map { (file: candidate.file, rank: rank($0), cached: candidate.cached) }
        }
        guard ranked.count == candidates.count else { return .uncertain }
        let best = ranked.map(\.rank).min()
        let first = ranked.filter { $0.rank == best }
        if first.count == 1 { return .takes(first[0].file, cached: first[0].cached) }
        return first.allSatisfy(\.cached) ? .noneLoads : .uncertain
    }

    /// Whether `names` holds any root GGUF vision projector (`mmproj*.gguf`).
    static func hasRootProjector(in names: [String]) -> Bool {
        !rootProjectors(in: names).isEmpty
    }

    /// A file published beside a model, which Splash never fetches: an MTP
    /// head (`mtp-*.gguf`), a DFlash draft (`dflash-*.gguf`, from Splash
    /// 1.9.0) or an importance matrix (`imatrix*.gguf`, `*-imatrix.gguf`,
    /// `*.imatrix.gguf`).
    private static func isCompanion(_ file: HubFile) -> Bool { isCompanionName(file.name) }

    /// Whether a GGUF file name is a companion (`upstream.companion_named`).
    static func isCompanionName(_ name: String) -> Bool {
        let stem = ((name as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()
        return stem.hasPrefix("mtp-") || stem.hasPrefix("dflash-") || stem.hasPrefix("imatrix")
            || stem.hasSuffix(".imatrix") || stem.hasSuffix("-imatrix")
    }

    /// The types of shared table Splash 1.8.0 takes where the folder holds
    /// several, in order (`upstream.TABLE_TYPES`). Splash 1.7.8 took Q8_0
    /// first.
    private static let tableTypes = ["BF16", "Q8_0"]

    /// The names of the shared tables' GGUFs, in name order.
    static func sharedTableNames(in files: [HubFile]) -> [String] {
        sharedTableFiles(in: files).map(\.name)
    }

    /// `files` without the shared tables but `table` (`upstream.with_table`).
    static func keeping(table: String, in files: [HubFile]) -> [HubFile] {
        let others = Set(sharedTableNames(in: files)).subtracting([table])
        return files.filter { !others.contains($0.name) }
    }

    /// The GGUFs of the shared tables' folder, in name order.
    private static func sharedTableFiles(in files: [HubFile]) -> [HubFile] {
        files.filter { file in
            file.name.hasPrefix(sharedTables) && file.name.hasSuffix(".gguf")
                && !file.name.dropFirst(sharedTables.count).contains("/")
        }
        .sorted { $0.name < $1.name }
    }

    /// A shared table's type, the last word of its name: `Q8_0` of
    /// `ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf`.
    private static func tableType(_ table: HubFile) -> String {
        let stem = ((table.name as NSString).lastPathComponent as NSString).deletingPathExtension
        return stem.split(separator: "-", omittingEmptySubsequences: false).last.map(String.init) ?? stem
    }

    /// The table Splash takes, by `rule`.
    private static func sharedTable(in files: [HubFile], rule: SharedTableRule) -> HubFile? {
        let tables = sharedTableFiles(in: files)
        switch rule {
        case .q8First:
            let q8 = tables.filter { $0.name.lowercased().hasSuffix("-q8_0.gguf") }
            if q8.count == 1 { return q8[0] }
            return tables.count == 1 ? tables[0] : nil
        case .bf16First:
            if tables.count == 1 { return tables[0] }
            for kind in tableTypes {
                let typed = tables.filter { tableType($0).uppercased() == kind }
                if typed.count == 1 { return typed[0] }
            }
            return nil
        }
    }

    /// The files `:VARIANT` selects among, and the variant it names among
    /// them (`upstream.table_choice`): where it ends in a shared table's
    /// ending, `-ngram-TYPE`, after a variant of its own, the files without
    /// the other shared tables, so that a split GGUF takes that one, and the
    /// variant without the ending; else both as they are.
    private static func tableChoice(
        _ files: [HubFile], _ variant: String?, rule: SharedTableRule
    ) -> (files: [HubFile], variant: String?) {
        // Splash 1.7.8 has no such ending.
        guard rule == .bf16First, let variant else { return (files, variant) }
        let tables = sharedTableFiles(in: files)
        for table in tables {
            let ending = "-\(sharedTables.dropLast())-\(tableType(table))".lowercased()
            if variant.count > ending.count, variant.lowercased().hasSuffix(ending) {
                return (keeping(table: table.name, in: files), String(variant.dropLast(ending.count)))
            }
        }
        return (files, variant)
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

    /// Whether `files`, chosen by `selectGGUF`, hold one complete GGUF target:
    /// a single whole file, every part of a split GGUF, or for a root split
    /// GGUF all parts but the last with the shared n-gram table in its place.
    static func isWhole(_ files: [HubFile]) -> Bool {
        let hasTable = files.contains { $0.name.hasPrefix(sharedTables) }
        let modelFiles = files.filter { !$0.name.hasPrefix(sharedTables) && !isProjector($0) }
        guard !modelFiles.isEmpty else { return false }
        var groups: [String: (count: Int, parts: Set<Int>)] = [:]
        for file in modelFiles {
            guard let range = file.name.range(of: #"-\d{5}-of-\d{5}\.gguf$"#, options: .regularExpression) else {
                if modelFiles.count > 1 { return false }
                continue
            }
            let numbers = file.name[range].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            guard numbers.count == 2, numbers[0] >= 1, numbers[1] >= 1 else { return false }
            let key = String(file.name[..<range.lowerBound])
            var group = groups[key] ?? (numbers[1], [])
            guard group.count == numbers[1] else { return false }
            group.parts.insert(numbers[0])
            groups[key] = group
        }
        if modelFiles.count > 1, groups.count != 1 { return false }
        return groups.allSatisfy { key, group in
            let isRoot = !key.contains("/")
            return group.parts == Set(1...group.count)
                || (isRoot && hasTable && group.count > 1 && group.parts == Set(1..<group.count))
        }
    }

    private struct GGUFTargetKey: Hashable {
        let name: String
        let isSplit: Bool
    }

    private struct GGUFTarget {
        let name: String
        let isSplit: Bool
        let files: [HubFile]
    }

    private static func rootTargets(in files: [HubFile], rule: SharedTableRule) -> [GGUFTarget] {
        var grouped: [GGUFTargetKey: [HubFile]] = [:]
        for file in files where !file.name.contains("/") && isGGUF(file) && !isProjector(file) && !isCompanion(file) {
            if let suffix = file.name.range(of: #"-\d{5}-of-\d{5}\.gguf$"#, options: .regularExpression) {
                let model = String(file.name[..<suffix.lowerBound])
                grouped[GGUFTargetKey(name: model, isSplit: true), default: []].append(file)
            } else {
                let model = String(file.name.dropLast(5))
                grouped[GGUFTargetKey(name: model, isSplit: false), default: []].append(file)
            }
        }
        let table = sharedTable(in: files, rule: rule)
        return grouped.map { key, groupFiles in
            var sorted = groupFiles.sorted { $0.name < $1.name }
            if key.isSplit, let table, lacksLastPart(sorted) {
                sorted.append(table)
            }
            return GGUFTarget(name: key.name, isSplit: key.isSplit, files: sorted)
        }
        .sorted { ($0.name, $0.isSplit ? 1 : 0) < ($1.name, $1.isSplit ? 1 : 0) }
    }

    private static func folderTargets(in files: [HubFile]) -> [GGUFTarget] {
        var grouped: [String: (name: String, files: [HubFile])] = [:]
        for file in files where !file.name.hasPrefix(sharedTables) && isGGUF(file) && !isProjector(file) && !isCompanion(file) {
            let parts = file.name.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { continue }
            let folder = String(parts[0])
            let key = folder.lowercased()
            var entry = grouped[key] ?? (folder, [])
            entry.files.append(file)
            grouped[key] = entry
        }
        return grouped.values
            .sorted { $0.name < $1.name }
            .map { entry in
                let sorted = entry.files.sorted { $0.name < $1.name }
                let isSplit = sorted.count > 1
                    || sorted[0].name.range(of: #"-\d{5}-of-\d{5}\.gguf$"#, options: .regularExpression) != nil
                return GGUFTarget(name: entry.name, isSplit: isSplit, files: sorted)
            }
    }

    /// Selects the target GGUF files matching Splash 1.8.0 `upstream.select_gguf`
    /// (1.7.8's but for the shared tables):
    /// - `VARIANT-ngram-TYPE` takes `VARIANT`'s files with the shared table of
    ///   `TYPE` (`tableChoice`).
    /// - Without `:VARIANT`: the root targets' single model name (preferring a
    ///   whole file over split parts of the same name).
    /// - With `:VARIANT`:
    ///   1. The single root target whose suffix after the shared `-`-delimited
    ///      prefix of all root targets equals `variant` (`X-Q4_K_M` for
    ///      `Q4_K_M`, not `X-UD-Q4_K_M`).
    ///   2. A folder named `variant` (case-insensitive).
    ///   3. The single root target ending in `-variant`, else `.variant`.
    static func selectGGUF(
        in files: [HubFile], variant: String?, tableRule: SharedTableRule = .bf16First
    ) -> [HubFile] {
        let (files, variant) = tableChoice(files, variant, rule: tableRule)
        let targets = rootTargets(in: files, rule: tableRule)
        let names = Set(targets.map(\.name)).sorted()

        func namedTarget(_ selected: [String]) -> [HubFile]? {
            guard selected.count == 1, let onlyName = selected.first else { return nil }
            if let whole = targets.first(where: { $0.name == onlyName && !$0.isSplit }) {
                return whole.files
            }
            return targets.first(where: { $0.name == onlyName && $0.isSplit })?.files
        }

        guard let variant else {
            return namedTarget(names) ?? []
        }
        let loweredVariant = variant.lowercased()

        if !names.isEmpty {
            let words = names.map { $0.split(separator: "-", omittingEmptySubsequences: false).map(String.init) }
            var shared = words[0].count
            for entry in words.dropFirst() {
                shared = min(shared, entry.count)
                for index in 0..<shared where entry[index] != words[0][index] {
                    shared = index
                    break
                }
            }
            let exact = zip(names, words).compactMap { name, own in
                own.dropFirst(shared).joined(separator: "-").lowercased() == loweredVariant ? name : nil
            }
            if let selected = namedTarget(exact) { return selected }
        }

        if let folder = folderTargets(in: files).first(where: { $0.name.lowercased() == loweredVariant }) {
            return folder.files
        }

        var ending = names.filter { $0.lowercased().hasSuffix("-" + loweredVariant) }
        if ending.isEmpty {
            ending = names.filter { $0.lowercased().hasSuffix("." + loweredVariant) }
        }
        return namedTarget(ending) ?? []
    }

    /// The single root GGUF target Splash selects when a repository has no
    /// safetensors checkpoint and no `:VARIANT` was named.
    static func singleRootGGUF(in files: [HubFile], tableRule: SharedTableRule = .bf16First) -> [HubFile] {
        selectGGUF(in: files, variant: nil, tableRule: tableRule)
    }

    /// The files a start fetches. A GGUF variant is the GGUF file or the shards
    /// Splash selects for it, plus the root vision projector it takes, by name
    /// (`projector(among:)`), unless the model is served as text only; a
    /// repository with no variant is its safetensors weights and
    /// configuration, or its single root GGUF target when it holds no
    /// safetensors checkpoint.
    static func needed(
        from files: [HubFile], variant: String?, languageOnly: Bool, tableRule: SharedTableRule = .bf16First
    ) -> [HubFile] {
        if variant == nil, files.contains(where: { $0.name.lowercased().hasSuffix(".safetensors") }) {
            return files.filter { file in
                let ext = (file.name as NSString).pathExtension.lowercased()
                return !isGGUF(file) && !ignored.contains(ext) && !file.name.hasPrefix(".")
            }
        }
        let weights = selectGGUF(in: files, variant: variant, tableRule: tableRule)
        guard !weights.isEmpty else { return [] }
        guard !languageOnly else { return weights }
        guard case .takes(let projector, _) = projector(among: files, tower: nil) else { return weights }
        return weights + [projector]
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
        guard let (data, response) = await boundedData(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let files = decode(data),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let commit = object["sha"] as? String,
              !commit.isEmpty, commit.allSatisfy({ $0.isHexDigit }) else { return nil }
        return (files, commit)
    }

    /// The most a listing may be: a repository's listing is a few kilobytes
    /// to a few hundred, so a response over this is not one, and is no verdict.
    static let maximumListingBytes = 4 * 1_024 * 1_024

    /// Whether a response of this length is a listing worth reading. A length
    /// the server did not give (-1) is allowed here and counted as it arrives.
    static func isWithinListingCap(declaredLength: Int64) -> Bool {
        declaredLength <= Int64(maximumListingBytes)
    }

    /// The response body, read until it ends or passes the cap. Nil past the
    /// cap, and when the request fails, so the caller gives no verdict, as for
    /// a missing size.
    static func boundedData(for request: URLRequest, using session: URLSession = session) async -> (Data, URLResponse)? {
        guard let (bytes, response) = try? await session.bytes(for: request),
              isWithinListingCap(declaredLength: response.expectedContentLength) else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count > maximumListingBytes { return nil }
            }
        } catch {
            return nil
        }
        return (data, response)
    }

    static func decode(_ data: Data) -> [HubFile]? {
        struct Listing: Decodable {
            struct Sibling: Decodable {
                struct LFS: Decodable { let sha256: String? }
                let rfilename: String
                let size: Int64?
                let blobId: String?
                let lfs: LFS?
            }
            let siblings: [Sibling]?
        }
        guard let siblings = (try? JSONDecoder().decode(Listing.self, from: data))?.siblings else { return nil }
        return siblings.map {
            HubFile(name: $0.rfilename, bytes: $0.size, hash: ($0.lfs?.sha256 ?? $0.blobId)?.lowercased())
        }
    }

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        // The request's own timeout is for silence between bytes. This one is
        // for the whole listing, so a server that trickles one cannot hold it.
        configuration.timeoutIntervalForResource = 20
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
    /// Whether a weight file still to fetch has an older copy in the cache that
    /// Splash 1.8.0 may update in place, fetching only what changed: what it
    /// fetches, and on APFS what it needs room for, can then be much less than
    /// `outcome` counts, the whole file.
    var mayReuseCachedCopy = false

    /// Room left over for what else a download writes: a draft, the
    /// installation's own files and the volume's working space.
    static let slackBytes: Int64 = 1_000_000_000

    /// Overflow-safe sum of file sizes, clamped to `Int64.max`.
    static func clampedSum(_ sizes: [Int64]) -> Int64 {
        sizes.reduce(Int64(0)) { total, size in
            let (sum, overflow) = total.addingReportingOverflow(max(0, size))
            return overflow ? .max : sum
        }
    }

    /// With no free-space reading (the volume is not mounted) nothing can be said
    /// about fitting; the view says the disk is not connected.
    static func outcome(neededBytes: Int64, freeBytes: Int64?) -> Outcome {
        guard let freeBytes else { return .unknown }
        let (required, overflow) = neededBytes.addingReportingOverflow(slackBytes)
        if overflow { return .wontFit(bytes: neededBytes) }
        return freeBytes >= required ? .fits(bytes: neededBytes) : .wontFit(bytes: neededBytes)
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
        token: String = "",
        installationLink: String? = nil,
        tableRule: SharedTableRule = .bf16First,
        records: AssemblyRecords = .withTowerSources,
        projectors: [SplashModel.GGUFProjectorPrecision] = SplashBuild.newestProjectorPrecisions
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
        // An installation keeps the shared table it has, whatever Splash would
        // choose now: nothing else is fetched for it.
        var selectable = files
        if tableRule == .bf16First, let installationLink,
           let kept = SplashInstallation.keptTable(
            at: installationLink, among: HubModelFiles.sharedTableNames(in: files), records: records) {
            selectable = HubModelFiles.keeping(table: kept, in: files)
        }
        var needed = HubModelFiles.needed(
            from: selectable, variant: parsed.variant, languageOnly: languageOnly, tableRule: tableRule)
        guard !needed.isEmpty else {
            return ModelStorageReport(location: location, freeBytes: free, outcome: .unknown)
        }
        func cachedPath(_ file: HubFile) -> String? {
            ModelCache.path(of: file, in: parsed.repository, cache: location.path, commit: commit)
        }
        // Which projector Splash takes depends on the family and on what each
        // file holds, so a cached one spares a download only as that one.
        let rootProjectors = Set(HubModelFiles.rootProjectors(in: files.map(\.name)))
        if !languageOnly, needed.contains(where: { $0.name.lowercased().hasSuffix(".gguf") }) {
            needed.removeAll { rootProjectors.contains($0.name) }
            let architecture = needed.first.flatMap(cachedPath).flatMap(SplashModel.ggufArchitecture(atPath:))
            let tower = ModelFamily.projectorTower(
                architecture: architecture, huggingFaceModel: model, qwenPrecisions: projectors)
            switch HubModelFiles.projector(among: files, tower: tower, cachedPath: cachedPath) {
            case .takes(let projector, let cached):
                if !cached { needed.append(projector) }
            case .noneLoads where !(tower?.required ?? !rootProjectors.isEmpty):
                break  // A family with a text fallback starts without one.
            case .noneLoads, .uncertain:
                return ModelStorageReport(location: location, freeBytes: free, outcome: .unknown)
            }
        }
        let missing = needed.filter { cachedPath($0) == nil }
        return report(missing: missing, location: location, freeBytes: free,
                      mayReuseCachedCopy: tableRule.updatesCachedCopies && missing.contains {
                          ModelCache.mayUpdateFromAnotherCommit($0, of: parsed.repository, in: location.path, besides: commit)
                      })
    }

    /// What is left to fetch of `missing`, which is none when it is empty.
    private static func report(
        missing: [HubFile], location: ModelCache.Location, freeBytes free: Int64?, mayReuseCachedCopy: Bool = false
    ) -> ModelStorageReport {
        if missing.isEmpty {
            return ModelStorageReport(location: location, freeBytes: free, outcome: .alreadyDownloaded)
        }
        // A file whose size the Hub left out cannot be added up; claiming a
        // total would claim a fit that nothing supports.
        let sizes = missing.compactMap(\.bytes)
        guard sizes.count == missing.count else {
            return ModelStorageReport(location: location, freeBytes: free, outcome: .unknown)
        }
        let bytes = clampedSum(sizes)
        return ModelStorageReport(location: location, freeBytes: free, outcome: outcome(neededBytes: bytes, freeBytes: free),
                                  mayReuseCachedCopy: mayReuseCachedCopy)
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
        token: String = "",
        tableRule: SharedTableRule = .bf16First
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
            !ModelCache.holds($0, of: trimmed, in: location.path, commit: commit)
        }
        return report(missing: missing, location: location, freeBytes: free,
                      mayReuseCachedCopy: tableRule.updatesCachedCopies && missing.contains {
                          ModelCache.mayUpdateFromAnotherCommit($0, of: trimmed, in: location.path, besides: commit)
                      })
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
            !ModelCache.holds($0, of: parsed.repository, in: location.path, commit: commit)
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
    /// The installed models a start with a local draft or a LoRA adapter is served from.
    var installedBases: [SplashInstallation.Base] = []
    /// How the selected engine chooses a shared n-gram table.
    var tableRule: SharedTableRule = .bf16First
    /// What the selected engine's file records hold.
    var records: AssemblyRecords = .withTowerSources
    /// The weights of a GGUF vision projector the selected engine takes.
    var projectors: [SplashModel.GGUFProjectorPrecision] = SplashBuild.newestProjectorPrecisions
}

struct ModelStorageResult {
    let check: ModelStorageCheck
    let report: ModelStorageReport
    func report(for current: ModelStorageCheck) -> ModelStorageReport? {
        check == current ? report : nil
    }
}
