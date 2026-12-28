// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

/// Where a Hugging Face model downloads to and the space there. Whether a model
/// is downloaded, or fits, is said beside the model's own field
/// (`ModelDownloadStatusView`). Shared by the setup window and the Model pane,
/// which add the buttons that change the folder.
struct ModelStorageView: View {
    /// The Hugging Face model in the field: a change reads the free space again,
    /// as its download status is checked again.
    let model: String
    /// The folder chosen in LLMenuBar; blank for Hugging Face's own setting.
    let setting: String
    /// The environment setting's lines, which may set the cache too.
    let environmentText: String

    /// The free space, read off the main actor. A reading is for one folder.
    @State private var freeSpace: (path: String, bytes: Int64?)?

    private var location: ModelCache.Location {
        ModelCache.effectiveLocation(setting: setting, environmentText: environmentText)
    }

    var body: some View {
        let location = location
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "folder")
                    .foregroundStyle(.secondary)
                    .imageScale(.small)
                Text(PathText.presenting(location.path))
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(location.path)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel("Download location")
            .accessibilityValue(location.path)

            Text("\(location.source.caption) Models download here. Existing downloads stay where they are, and models already in this folder are used, not downloaded again.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            freeSpaceLine
        }
        .task(id: [location.path, model]) {
            let path = location.path
            let bytes = await Task.detached(priority: .utility) { ModelCache.freeBytes(at: path) }.value
            guard !Task.isCancelled else { return }
            freeSpace = (path, bytes)
        }
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    @ViewBuilder
    private var freeSpaceLine: some View {
        // The reading for this folder, or none yet: nothing here touches the
        // disk, so a slow or stalled volume cannot hold up the window.
        let reading: (bytes: Int64?, known: Bool) =
            freeSpace.flatMap { $0.path == location.path ? ($0.bytes, true) : nil } ?? (nil, false)
        if reading.known {
            if let free = reading.bytes {
                Text("Free space here: \(Self.size(free))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Label("That folder's disk is not connected.", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
    }
}

/// What a storage report says of what it is about: downloaded, or how much
/// more it needs and whether that fits.
struct ModelStorageOutcomeLine: View {
    let report: ModelStorageReport
    var subject: ModelDownloadSubject = .model

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    @ViewBuilder
    var body: some View {
        switch report.outcome {
        case .unknown:
            EmptyView()
        case .alreadyDownloaded:
            Label("Downloaded", systemImage: "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(.green)
        case .fits:
            if let text = Self.message(for: report, subject: subject) {
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .wontFit:
            if let text = Self.message(for: report, subject: subject) {
                Label(text, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// What the line says of a download that is still to come: how much data
    /// it fetches that the cache lacks, and how much room the download
    /// location has for it. Nil where the report has no such download.
    static func message(for report: ModelStorageReport, subject: ModelDownloadSubject) -> String? {
        let noun: String
        switch subject {
        case .model: noun = "model"
        case .draft: noun = "draft"
        case .loopAdapter: noun = "adapter"
        }
        let amount = report.mayReuseCachedCopy ? "up to " : "about "
        switch report.outcome {
        case .fits(let bytes):
            var text = "Downloads \(amount)\(size(bytes)) of \(noun) data not on this Mac yet."
            if let free = report.freeBytes { text += " \(size(free)) is available in the download location." }
            if subject == .model { text += " A draft model is not counted." }
            return text
        case .wontFit(let bytes):
            // A download also keeps `slackBytes` free for a draft and working
            // files, so it can fail to fit with room for the data itself.
            let (required, overflow) = bytes.addingReportingOverflow(ModelStorageReport.slackBytes)
            let head = "Downloads \(amount)\(size(bytes)) of \(noun) data not on this Mac yet. "
                + "With the \(size(ModelStorageReport.slackBytes)) it keeps free for \(subject == .model ? "a draft and " : "")working files it needs "
                + "\(size(overflow ? .max : required)), and only \(size(report.freeBytes ?? 0)) is available in the download location."
            return report.mayReuseCachedCopy
                ? head + " Splash may update an older copy in the cache and need less space."
                : head + " Choose another location\(subject == .model ? " or a smaller model" : "")."
        case .unknown, .alreadyDownloaded:
            return nil
        }
    }
}

/// What a download status line is about.
enum ModelDownloadSubject: Equatable, Sendable {
    /// A model's variant, with its projector.
    case model
    /// A draft repository, in full.
    case draft
    /// A loop adapter's folder, `OWNER/REPO:FOLDER`.
    case loopAdapter
}

extension ModelStorageReport {
    /// Offline download status for `subject`. Stays `.unknown` when the selected
    /// Splash build does not match the offline rules and assembly layout read
    /// here (`SplashBuild.offlineChecksMatch`). Touches the disk; call off the
    /// main thread.
    static func assessOffline(
        model: String,
        subject: ModelDownloadSubject,
        languageOnly: Bool,
        location: ModelCache.Location,
        revision: String,
        offlineChecksMatch: Bool,
        installedSelection: SplashInstallation.Selection?,
        installedBases: [SplashInstallation.Base] = [],
        tableRule: SharedTableRule = .bf16First,
        records: AssemblyRecords = .withTowerSources,
        projectors: [SplashModel.GGUFProjectorPrecision] = SplashBuild.newestProjectorPrecisions
    ) -> ModelStorageReport {
        guard offlineChecksMatch else {
            return ModelStorageReport(location: location, freeBytes: nil, outcome: .unknown)
        }
        let free = ModelCache.freeBytes(at: location.path)
        let installationLink = installedSelection?.linkPath()
        // A model served as installed for a local draft or a LoRA adapter.
        var installed = installationLink.map { SplashInstallation.hasVerifiedAssembly(at: $0, records: records) } == true
        let base = SplashInstallation.reusedBase(among: installedBases, records: records)
        if case .verified = base { installed = true }
        // A base Splash finds is the one it serves or sets up again, whether
        // or not the selection itself is installed.
        if base.repairLink != nil { installed = false }
        // A base Splash sets up again comes from the cache by its own pins
        // and recorded commits, as the text-only or full installation it is.
        let cacheLink = base.repairLink ?? installationLink
        let cacheLanguageOnly = base.repairsLanguageOnly ?? languageOnly
        let cacheModel = base.repairsModel ?? model
        let present: Bool
        switch subject {
        case .loopAdapter:
            present = ModelCache.holdsLoopAdapter(model, in: location.path)
        case .draft:
            present = installed
                || ModelCache.holdsDraft(
                    model,
                    revision: revision,
                    installationLink: cacheLink,
                    records: records,
                    in: location.path
                )
        case .model:
            present = installed
                || ModelCache.holdsModel(
                    cacheModel,
                    revision: revision,
                    languageOnly: cacheLanguageOnly,
                    installationLink: cacheLink,
                    tableRule: tableRule,
                    records: records,
                    projectors: projectors,
                    in: location.path
                )
                && base.missingRepairDraft(
                    for: installedSelection, usesBase: !installedBases.isEmpty, records: records, in: location.path) == nil
        }
        return ModelStorageReport(location: location, freeBytes: free, outcome: present ? .alreadyDownloaded : .unknown)
    }
}

/// Whether what Splash downloads from Hugging Face is in the cache, or what
/// it still needs, for the line under the field that names it: the download
/// location is further down.
struct ModelDownloadStatusView: View {
    /// The model or draft ID, or the adapter, as the field holds it.
    let model: String
    var subject: ModelDownloadSubject = .model
    var languageOnly = false
    let setting: String
    let environmentText: String
    var revision: String = ""
    var token: String = ""
    var offline = false
    var offlineChecksMatch = false
    var installedSelection: SplashInstallation.Selection? = nil
    /// The installed models a start with a local draft or a LoRA adapter is served from.
    var installedBases: [SplashInstallation.Base] = []
    /// How the selected engine chooses a shared n-gram table.
    var tableRule: SharedTableRule = .bf16First
    /// What the selected engine's file records hold.
    var records: AssemblyRecords = .withTowerSources
    /// The weights of a GGUF vision projector the selected engine takes.
    var projectors: [SplashModel.GGUFProjectorPrecision] = SplashBuild.newestProjectorPrecisions

    @State private var result: ModelStorageResult?

    private var check: ModelStorageCheck {
        let checkOffline = offline && offlineChecksMatch
        return ModelStorageCheck(
            model: model, languageOnly: languageOnly,
            location: ModelCache.effectiveLocation(setting: setting, environmentText: environmentText),
            revision: revision, authenticated: !token.isEmpty, offline: offline,
            offlineChecksMatch: checkOffline,
            // Offline, the installation counts as the download; online, a
            // model's installation says which shared table it keeps.
            installedSelection: offline ? (checkOffline ? installedSelection : nil)
                : (subject == .model ? installedSelection : nil),
            installedBases: offline && checkOffline ? installedBases : [],
            tableRule: tableRule,
            records: records,
            projectors: projectors
        )
    }

    private var isNamed: Bool {
        switch subject {
        case .loopAdapter: return SplashOptionValues.isHubLoopAdapter(model)
        case .draft: return SplashModel.isRepositoryID(model.trimmingCharacters(in: .whitespacesAndNewlines))
        case .model: return HubModelFiles.parse(model) != nil
        }
    }

    var body: some View {
        let check = check
        ZStack(alignment: .leading) {
            // Keeps the view in the layout, and its task running, while there
            // is nothing to say.
            Color.clear.frame(height: 0)
            if isNamed, !offline || offlineChecksMatch, let report = result?.report(for: check) {
                ModelStorageOutcomeLine(report: report, subject: subject)
            }
        }
        .task(id: check) {
            guard !offline || offlineChecksMatch else { return }
            // Typing a name passes through many values.
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, isNamed else { return }
            let report: ModelStorageReport
            if offline {
                let subject = subject
                let model = model
                let revision = revision
                let languageOnly = languageOnly
                let offlineChecksMatch = check.offlineChecksMatch
                let installedSelection = check.installedSelection
                let installedBases = check.installedBases
                let tableRule = check.tableRule
                let records = check.records
                let projectors = check.projectors
                let location = check.location
                report = await Task.detached(priority: .utility) {
                    ModelStorageReport.assessOffline(
                        model: model,
                        subject: subject,
                        languageOnly: languageOnly,
                        location: location,
                        revision: revision,
                        offlineChecksMatch: offlineChecksMatch,
                        installedSelection: installedSelection,
                        installedBases: installedBases,
                        tableRule: tableRule,
                        records: records,
                        projectors: projectors
                    )
                }.value
            } else {
                switch subject {
                case .loopAdapter:
                    report = await ModelStorageReport.assessLoopAdapter(model, location: check.location, token: token)
                case .draft:
                    report = await ModelStorageReport.assessDraft(
                        model, location: check.location, revision: revision, token: token,
                        tableRule: check.tableRule)
                case .model:
                    let selection = check.installedSelection
                    // Resolving the link reads the disk.
                    let link = await Task.detached(priority: .utility) { selection?.linkPath() }.value
                    report = await ModelStorageReport.assess(
                        model: model, languageOnly: languageOnly, location: check.location,
                        revision: revision, token: token, installationLink: link,
                        tableRule: check.tableRule, records: check.records, projectors: check.projectors
                    )
                }
            }
            guard !Task.isCancelled else { return }
            result = ModelStorageResult(check: check, report: report)
        }
    }
}

/// The folder panel for the download location, shared by both windows.
enum ModelCacheFolderPanel {
    @MainActor
    static func choose(startingAt path: String) -> String? {
        let panel = NSOpenPanel()
        panel.title = "Choose Download Location"
        panel.message = "Choose the folder Hugging Face models download to."
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        var start = path
        while !start.isEmpty, start != "/", !FileManager.default.fileExists(atPath: start) {
            start = (start as NSString).deletingLastPathComponent
        }
        panel.directoryURL = URL(fileURLWithPath: start.isEmpty ? NSHomeDirectory() : start)
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return PathText.storingAbsolute(url.path)
    }
}
