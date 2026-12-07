// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

/// Where a Hugging Face model downloads to and the space there. Whether a model
/// is downloaded, or fits, is said beside the model's own field
/// (`ModelDownloadStatusView`); `showsOutcome` adds it here for a caller with no
/// such field. Shared by the setup window and the Model pane, which add the
/// buttons that change the folder.
struct ModelStorageView: View {
    /// The Hugging Face model in the field.
    let model: String
    let languageOnly: Bool
    /// The folder chosen in LLMenuBar; blank for Hugging Face's own setting.
    let setting: String
    /// The environment setting's lines, which may set the cache too.
    let environmentText: String
    var revision: String = ""
    /// The Hugging Face token, for a private or gated model's listing.
    var token: String = ""
    /// Whether this view says if the model is downloaded or fits. Off where
    /// that is shown beside the model's own field (`ModelDownloadStatusView`).
    var showsOutcome = true

    @State private var result: ModelStorageResult?
    /// The free space, read off the main actor. A reading is for one folder.
    @State private var freeSpace: (path: String, bytes: Int64?)?

    private var location: ModelCache.Location {
        ModelCache.effectiveLocation(setting: setting, environmentText: environmentText)
    }

    private var check: ModelStorageCheck {
        ModelStorageCheck(model: model, languageOnly: languageOnly, location: location, revision: revision,
                          authenticated: !token.isEmpty)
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
            if showsOutcome { outcomeLine }
        }
        .task(id: check) {
            let path = location.path
            let bytes = await Task.detached(priority: .utility) { ModelCache.freeBytes(at: path) }.value
            guard !Task.isCancelled else { return }
            freeSpace = (path, bytes)
            guard showsOutcome else { return }
            // Typing a name, or a folder, passes through many values.
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            let result = await ModelStorageReport.assess(model: model, languageOnly: languageOnly, location: location, revision: revision, token: token)
            guard !Task.isCancelled else { return }
            self.result = ModelStorageResult(check: check, report: result)
        }
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Only a report for what is on screen: one for another folder or model is
    /// out of date for the moment it takes to replace it.
    private var current: ModelStorageReport? {
        result?.report(for: check)
    }

    @ViewBuilder
    private var freeSpaceLine: some View {
        // The reading for this folder, or none yet: nothing here touches the
        // disk, so a slow or stalled volume cannot hold up the window.
        let reading: (bytes: Int64?, known: Bool) = current.map { ($0.freeBytes, true) }
            ?? (freeSpace.flatMap { $0.path == location.path ? ($0.bytes, true) : nil } ?? (nil, false))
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

    @ViewBuilder
    private var outcomeLine: some View {
        if let current, HubModelFiles.parse(model) != nil {
            ModelStorageOutcomeLine(report: current)
        }
    }
}

/// What a storage report says of what it is about: downloaded, or how much
/// more it needs and whether that fits.
struct ModelStorageOutcomeLine: View {
    let report: ModelStorageReport
    var subject: ModelDownloadSubject = .model
    /// Whether the report came from the offline check, which reads the cache
    /// the way Splash does with Work offline on.
    var offline = false

    /// What `.alreadyDownloaded` says. The two checks answer different
    /// questions: online, whether the files the Hub lists are in the cache, so
    /// that nothing is to be fetched; offline, whether Splash can start from
    /// the cache with no network.
    nonisolated static func downloadedText(offline: Bool) -> String {
        offline ? "Ready offline" : "Downloaded"
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    @ViewBuilder
    var body: some View {
        switch report.outcome {
        case .unknown:
            EmptyView()
        case .alreadyDownloaded:
            Label(Self.downloadedText(offline: offline), systemImage: "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(.green)
        case .fits(let bytes):
            Text("Needs about \(Self.size(bytes)) more, and fits.\(subject == .model ? " A draft model is not counted." : "")")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .wontFit(let bytes):
            Label(
                "Needs about \(Self.size(bytes)) more, and only \(Self.size(report.freeBytes ?? 0)) is free in the download location. Choose another location\(subject == .model ? " or a smaller model" : "").",
                systemImage: "exclamationmark.triangle.fill"
            )
            .font(.footnote)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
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
        installedSelection: SplashInstallation.Selection?
    ) -> ModelStorageReport {
        guard offlineChecksMatch else {
            return ModelStorageReport(location: location, freeBytes: nil, outcome: .unknown)
        }
        let free = ModelCache.freeBytes(at: location.path)
        let installationLink = installedSelection?.linkPath()
        let installed = installationLink.map(SplashInstallation.hasVerifiedAssembly(at:)) == true
        let present: Bool
        switch subject {
        case .loopAdapter:
            present = ModelCache.holdsLoopAdapter(model, in: location.path)
        case .draft:
            present = installed
                || ModelCache.holdsDraft(
                    model,
                    revision: revision,
                    installationLink: installationLink,
                    in: location.path
                )
        case .model:
            present = installed
                || ModelCache.holdsModel(
                    model,
                    revision: revision,
                    languageOnly: languageOnly,
                    installationLink: installationLink,
                    in: location.path
                )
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

    @State private var result: ModelStorageResult?

    private var check: ModelStorageCheck {
        let checkOffline = offline && offlineChecksMatch
        return ModelStorageCheck(
            model: model, languageOnly: languageOnly,
            location: ModelCache.effectiveLocation(setting: setting, environmentText: environmentText),
            revision: revision, authenticated: !token.isEmpty, offline: offline,
            offlineChecksMatch: checkOffline,
            installedSelection: checkOffline ? installedSelection : nil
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
                ModelStorageOutcomeLine(report: report, subject: subject, offline: offline)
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
                let location = check.location
                report = await Task.detached(priority: .utility) {
                    ModelStorageReport.assessOffline(
                        model: model,
                        subject: subject,
                        languageOnly: languageOnly,
                        location: location,
                        revision: revision,
                        offlineChecksMatch: offlineChecksMatch,
                        installedSelection: installedSelection
                    )
                }.value
            } else {
                switch subject {
                case .loopAdapter:
                    report = await ModelStorageReport.assessLoopAdapter(model, location: check.location, token: token)
                case .draft:
                    report = await ModelStorageReport.assessDraft(
                        model, location: check.location, revision: revision, token: token)
                case .model:
                    report = await ModelStorageReport.assess(
                        model: model, languageOnly: languageOnly, location: check.location,
                        revision: revision, token: token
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
