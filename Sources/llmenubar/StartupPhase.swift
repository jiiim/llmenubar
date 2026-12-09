// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Foundation

/// What a starting engine is doing, as far as its output says. A first start
/// of a Hugging Face model downloads it before anything loads, which can take
/// hours, and "Starting…" says nothing of that.
enum StartupPhase: Equatable, Sendable {
    /// Anything that is not a download: preparing, loading the model, warming up.
    case starting
    /// Splash is fetching the model's files.
    case downloading(Download)

    /// What a download reports, from Splash's output and the cache folder.
    struct Download: Equatable, Sendable {
        /// The repository being fetched, as `owner/repo`.
        var repository: String?
        /// The size Splash reported for what it has to fetch.
        var totalBytes: Int64?
        /// What has arrived: Splash's own count where it logs one (1.7.6
        /// and later), else what the cache folder holds; nil until known.
        var receivedBytes: Int64?
        /// The percentage Splash logged, which its gigabyte figures, rounded
        /// to two decimals, can give a point off.
        var loggedPercent: Int?
        /// Whether the repository is the configured loop adapter's, a download
        /// of some 24 MB that is not the model. Set where the configuration is
        /// at hand (`StartupProgressMonitor.sample`); the log names only the
        /// repository.
        var isLoopAdapter = false

        /// What the status line calls what is being fetched.
        var subject: String { isLoopAdapter ? "loop adapter" : "model" }

        /// 1 to 100, once some of it has arrived.
        var percent: Int? {
            // Splash's own figure stands even where its gigabytes round to 0.
            // A logged 0% is no progress, whatever the rounded figures say.
            if let loggedPercent { return loggedPercent > 0 ? min(100, loggedPercent) : nil }
            guard let totalBytes, totalBytes > 0, let receivedBytes, receivedBytes > 0 else { return nil }
            return min(100, Int(Double(receivedBytes) / Double(totalBytes) * 100))
        }
    }

    var download: Download? {
        if case .downloading(let download) = self { return download }
        return nil
    }

    var isDownloading: Bool { download != nil }

    /// `Downloading model: 41% (9 of 22 GB)…` (`loop adapter` for the adapter's
    /// repository), or nil for a phase with no
    /// wording of its own.
    var statusText: String? {
        guard let download else { return nil }
        func gigabytes(_ bytes: Int64) -> String {
            let value = Double(bytes) / 1e9
            return value >= 10 ? String(Int(value.rounded())) : String(format: "%.1f", value)
        }
        let subject = download.subject
        guard let total = download.totalBytes else { return "Downloading \(subject)…" }
        if let percent = download.percent {
            // Under 0.05 GB the sizes read 0.0 of 0.0.
            if let received = download.receivedBytes, total >= 50_000_000 {
                return "Downloading \(subject): \(percent)% (\(gigabytes(received)) of \(gigabytes(total)) GB)…"
            }
            return "Downloading \(subject): \(percent)%…"
        }
        return "Downloading \(subject) (\(gigabytes(total)) GB)…"
    }

    private static let launchMarker = "=== llmenubar launch"

    // The Hub download prints `Fetching 1 file(s), 21.98 GB, from …` when
    // there is something to fetch, then a progress bar that redraws one line
    // with carriage returns: `Fetching 2 files:  50%|█████     | 1/2 …`.
    private static let introPattern = try! NSRegularExpression(
        pattern: #"^Fetching \d+ file\(s\), ([0-9.]+) GB, from ([^@\s]+)"#
    )
    private static let barPattern = try! NSRegularExpression(
        pattern: #"^Fetching \d+ files?:\s+(\d{1,3})%"#
    )
    // Splash 1.7.6 reports each repository's download as lines of its own:
    // `Downloading unsloth/Qwen4-35B-A3B-GGUF: 10.00 of 36.09 GB (27%)`.
    private static let progressPattern = try! NSRegularExpression(
        pattern: #"^Downloading ([^:\s]+): ([0-9.]+) of ([0-9.]+) GB \((\d{1,3})%\)"#
    )

    // Splash 1.8.0 updates a weight file from an earlier commit's cached copy
    // and says so before it fetches the changed bytes:
    // `Updating model.gguf from 85a51187d937's copy: 2.10 GB of its 21.98 GB changed.`
    private static let updatePattern = try! NSRegularExpression(
        pattern: #"^Updating \S+ from \w+'s copy: ([0-9.]+) GB of its [0-9.]+ GB changed"#
    )

    /// The phase the end of an engine's output shows. `logTail` is the last
    /// part of the log; only the current launch counts. The latest line wins:
    /// a download whose bar is the last thing written is under way, and any
    /// later output, or a bar that reached 100%, means it is over.
    /// Gigabytes read from a log line as bytes. A malformed figure (huge,
    /// infinite or not a number) is no size at all, not a trap.
    static func bytes(gigabytes: Double) -> Int64? {
        guard gigabytes.isFinite, gigabytes >= 0, gigabytes < 9e9 else { return nil }
        return Int64(gigabytes * 1e9)
    }

    static func detect(logTail: String) -> StartupPhase {
        var text = Substring(logTail)
        if let marker = logTail.range(of: launchMarker, options: .backwards) {
            text = logTail[marker.lowerBound...]
        }
        let segments = text
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let last = segments.last else { return .starting }

        func firstMatch(_ expression: NSRegularExpression, in line: String) -> NSTextCheckingResult? {
            expression.firstMatch(in: line, range: NSRange(line.startIndex..., in: line))
        }
        func number(_ match: NSTextCheckingResult, in line: String, at group: Int = 1) -> String? {
            Range(match.range(at: group), in: line).map { String(line[$0]) }
        }
        func fetch(in line: String) -> Download? {
            guard let match = firstMatch(introPattern, in: line),
                  let size = number(match, in: line).flatMap(Double.init)
            else { return nil }
            let repository = Range(match.range(at: 2), in: line).map { String(line[$0]) }
            return Download(repository: repository, totalBytes: Self.bytes(gigabytes: size))
        }
        let latestFetch = segments.reversed().lazy.compactMap(fetch(in:)).first

        if let download = fetch(in: last) { return .downloading(download) }
        if let match = firstMatch(updatePattern, in: last),
           let size = number(match, in: last).flatMap(Double.init) {
            return .downloading(Download(totalBytes: Self.bytes(gigabytes: size)))
        }
        if let match = firstMatch(progressPattern, in: last),
           let percent = number(match, in: last, at: 4).flatMap(Int.init), percent < 100 {
            let repository = number(match, in: last, at: 1)
            let received = number(match, in: last, at: 2).flatMap(Double.init).flatMap(Self.bytes(gigabytes:))
            let total = number(match, in: last, at: 3).flatMap(Double.init).flatMap(Self.bytes(gigabytes:))
            return .downloading(Download(repository: repository, totalBytes: total, receivedBytes: received,
                                         loggedPercent: percent))
        }
        if let match = firstMatch(barPattern, in: last),
           let percent = number(match, in: last).flatMap(Int.init), percent < 100 {
            return .downloading(latestFetch ?? Download())
        }
        return .starting
    }
}
