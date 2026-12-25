// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

// Shared presentation rows. Draft workflows belong to SettingsEditor.

extension SettingsView {
    // MARK: Panes

    // MARK: Shared rows and helpers

    var splashVersionText: String {
        if isRefreshingDerivedState { return "Checking…" }
        if let version = derived.build.displayVersion { return "Splash \(version)" }
        return draft.hasSplash ? "Unknown" : "Not chosen"
    }

    /// The listening choices Settings offers by name.
    enum HostChoice: Hashable {
        case thisMac
        case allNetworks
        case unixSocket
        case other
    }

    var hostChoiceBinding: Binding<HostChoice> {
        Binding(
            get: {
                switch draft.host {
                case "127.0.0.1": return .thisMac
                case "0.0.0.0": return .allNetworks
                default: return ListenAddress(draft.host).kind == .unixSocket ? .unixSocket : .other
                }
            },
            set: { choice in
                switch choice {
                case .thisMac: draft.host = "127.0.0.1"
                case .allNetworks: draft.host = "0.0.0.0"
                case .unixSocket:
                    if ListenAddress(draft.host).kind != .unixSocket {
                        draft.host = ListenAddress.unixPrefix + Self.suggestedSocketPath
                    }
                case .other:
                    // Start the address field empty so it is the user's to fill.
                    let kind = ListenAddress(draft.host).kind
                    if draft.host == "127.0.0.1" || draft.host == "0.0.0.0" || kind == .unixSocket {
                        draft.host = ""
                    }
                }
            }
        )
    }

    /// Where a socket goes until the user names one.
    static let suggestedSocketPath = "~/splash.sock"

    /// The socket's path as text, without the `unix:` the address carries.
    var socketPathBinding: Binding<String> {
        Binding(
            get: { String(draft.host.dropFirst(ListenAddress.unixPrefix.count)) },
            set: { draft.host = ListenAddress.unixPrefix + $0 }
        )
    }

    /// A port as text. Only digits are kept, and a cleared field reads as no
    /// port, which validation then asks for.
    var portTextBinding: Binding<String> {
        Binding(
            get: { draft.port == 0 ? "" : String(draft.port) },
            set: { draft.port = Int($0.filter { $0.isASCII && $0.isNumber }.prefix(5)) ?? 0 }
        )
    }

    var logSizeTextBinding: Binding<String> {
        Binding(
            get: { draft.logMaxSizeMB == 0 ? "" : String(draft.logMaxSizeMB) },
            set: { draft.logMaxSizeMB = Int($0.filter { $0.isASCII && $0.isNumber }.prefix(6)) ?? 0 }
        )
    }

    /// The key clients send. It is a made-up secret for this Mac's own server,
    /// kept in the keychain, and shown as text that can be copied into the
    /// clients that need it.
    var apiKeyRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent("API key") {
                HStack(spacing: 8) {
                    TextField("", text: $editor.draft.apiKey, prompt: Text("None"))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .frame(minWidth: 180, maxWidth: 300)
                        .accessibilityLabel("API key")
                    CopyButton(help: "Copy key") { AddressActions.copySecret(draft.apiKey) }
                        .disabled(draft.apiKey.isEmpty)
                    Button("Generate") { draft.apiKey = APIKeyGenerator.make() }
                }
            }
            Text("Clients must send this key, as a bearer token or an x-api-key header. LLMenuBar gives it to the engine through the SPLASH_API_KEY variable, so it never appears in the command line. The browser chat page asks for it in its sidebar.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let error = validationErrors[.apiKey] {
                validationLabel(error, for: .apiKey)
            }
        }
    }

    /// A switch with what it does written beneath it.
    @ViewBuilder
    /// `problem` is what is wrong with the switch's setting, said here, beside
    /// it, as well as where the refused field is.
    func toggleRow(_ title: String, isOn: Binding<Bool>, problem: String? = nil, note: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(title, isOn: isOn)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(note).font(.footnote).foregroundStyle(.secondary)
        }
    }

    /// The browser chat page: its switch, a warning that nothing protects it,
    /// and its address, which opens when the page is on.
    var chatPageRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Browser chat page", isOn: $editor.draft.chatPageEnabled)
            if let error = validationErrors[.chatPageEnabled] {
                validationLabel(error, for: .chatPageEnabled)
            }
            Text("Without an API key, anyone who can reach the address can use the page.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if SplashEndpoints(draft.normalized()).socketPath != nil {
                Text("A browser cannot open a UNIX socket, so there is no chat page address to open.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                addressRow(
                    "Chat page",
                    url: SplashEndpoints(draft.normalized()).chatPage,
                    opens: true,
                    enabled: draft.chatPageEnabled
                )
            }
        }
    }

    /// An address in a filled monospaced field, like the paths. `opens` makes a
    /// click open it in the browser; right-click copies it. A row that is not
    /// `enabled` is grayed out and does neither.
    @ViewBuilder
    func addressRow(_ title: String, url: URL?, opens: Bool, enabled: Bool) -> some View {
        LabeledContent(title) {
            AddressField(url: url, opens: opens, enabled: enabled)
        }
    }

    /// The socket a server listens on, in the same filled field as an address.
    @ViewBuilder
    func socketRow(_ title: String, path: String) -> some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                Text(path)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel(path)
                CopyButton(help: "Copy path") { AddressActions.copy(path) }
            }
        }
    }

    @ViewBuilder
    func paneIntro(_ title: String, _ description: String) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.title2.weight(.semibold))
                Text(description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    func textRow(
        _ title: String,
        text: Binding<String>,
        field: ServerConfiguration.Config.Field,
        prompt: String,
        note: String?,
        monospaced: Bool = false,
        fullWidth: Bool = false,
        status: (() -> AnyView)? = nil,
        trailing: (() -> AnyView)? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if fullWidth {
                // A model or adapter ID has to be read whole: its quantization
                // or its number of passes is at the end. The field takes the
                // row's width, on a line below the label and its buttons.
                LabeledContent(title) {
                    if let trailing { trailing() }
                }
                // Without `labelsHidden`, the Form gives the empty label a
                // column of its own: the field is pushed right and its text
                // is right-aligned.
                TextField("", text: text, prompt: Text(prompt))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                    .font(monospaced ? .system(.body, design: .monospaced) : .body)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(title)
            } else {
                LabeledContent(title) {
                    HStack(spacing: 8) {
                        TextField("", text: text, prompt: Text(prompt))
                            .textFieldStyle(.roundedBorder)
                            .font(monospaced ? .system(.body, design: .monospaced) : .body)
                            .frame(minWidth: 180, maxWidth: monospaced ? 340 : 260)
                            .accessibilityLabel(title)
                        if let trailing { trailing() }
                    }
                }
            }
            // What is true of the value, beside the field it is about.
            if let status { status() }
            if let note {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
            if let error = validationErrors[field] {
                validationLabel(error, for: field)
            }
        }
    }

    /// A secret typed as dots, which the app keeps in the keychain.
    func secretRow(
        _ title: String,
        text: Binding<String>,
        field: ServerConfiguration.Config.Field,
        prompt: String,
        note: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                SecureField("", text: text, prompt: Text(prompt))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(minWidth: 180, maxWidth: 340)
                    .accessibilityLabel(title)
            }
            Text(note).font(.footnote).foregroundStyle(.secondary)
            if let error = validationErrors[field] {
                validationLabel(error, for: field)
            }
        }
    }

    func pathRow(
        _ title: String,
        field: SettingsPathField,
        errorKey: ServerConfiguration.Config.Field? = nil,
        help: String
    ) -> some View {
        let path = presentedPath(for: field)
        let directory = field.choosesDirectory
        return VStack(alignment: .leading, spacing: 4) {
            // The path sits on its own line rather than in the value slot: a
            // row that has to divide its width between a label, a path, and a
            // button gives the path whatever is left, which for the first row
            // of a section is nothing at all. On its own line it gets the full
            // width, which these paths need anyway.
            LabeledContent(title) {
                HStack(spacing: 8) {
                    if field == .splash { installedSplashMenu }
                    recentPathsMenu(title, field: field)
                    Button(directory ? "Choose Folder…" : field.choosesFileOrDirectory ? "Choose File or Folder…" : "Choose…") {
                        choosePath(field: field)
                    }
                    .accessibilityLabel(
                        directory ? "Choose folder for \(title)" : "Choose file for \(title)"
                    )
                }
            }
            // A filled monospaced field, like the command preview in General:
            // plain text on the card reads as more label, and a path has to be
            // scannable as the row's value. The leading glyph separates a row
            // that picks a folder from one that picks a file.
            HStack(spacing: 6) {
                Image(systemName: directory ? "folder" : "doc")
                    .foregroundStyle(.secondary)
                    .imageScale(.small)
                Text(path.isEmpty ? "None selected" : path)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(path.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if !path.isEmpty {
                    CopyButton(help: "Copy path") { copyPath(for: field) }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            .help(path)
            .accessibilityLabel("\(title) path")
            .accessibilityValue(path.isEmpty ? "None selected" : path)
            .contextMenu {
                if !path.isEmpty {
                    Button("Copy Path") { copyPath(for: field) }
                }
            }
            Text(help).font(.footnote).foregroundStyle(.secondary)
            if let errorKey, let error = validationErrors[errorKey] {
                validationLabel(error, for: errorKey)
            }
        }
    }

    /// The name half of the log file, which the app creates. Paired with the
    /// folder row above it, which is a panel like every other path.
    @ViewBuilder
    func fileNameRow(_ title: String, help: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                TextField("", text: Binding(
                    get: { logNameText },
                    set: { newValue in
                        logNameText = newValue
                        logNameDidChange()
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .frame(minWidth: 260, maxWidth: 420)
                .accessibilityLabel(title)
            }
            Text(help).font(.footnote).foregroundStyle(.secondary)
            if let error = validationErrors[.logPath] {
                validationLabel(error, for: .logPath)
            }
        }
    }

    /// A validation message under the row it is about. Every message sits in
    /// its row's VStack, so the height it adds is its own plus that stack's
    /// spacing, and it reports that height so the window is fitted without
    /// it; see `fitted(_:)`.
    @ViewBuilder
    func validationLabel(
        _ message: String,
        for key: ServerConfiguration.Config.Field
    ) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote)
            .foregroundStyle(.red)
            .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.size.height
            } action: { height in
                validationMessages.heights[key] = height + SettingsValidationMessages.rowSpacing
            }
            .onAppear { validationMessages.shown.insert(key) }
            .onDisappear { validationMessages.shown.remove(key) }
    }

    /// What a row shows for its selection: `~` for the home directory.
    func presentedPath(for field: SettingsPathField) -> String {
        PathText.presenting(storedPath(for: field))
    }

    // MARK: Recent paths

    /// Recently applied paths for a row, when there is another one to switch
    /// to. Entries are shown the way the row shows its value, so two downloads
    /// with the same name stay apart. A file gone from a mounted disk is not
    /// offered; one on an unmounted volume is listed disabled.
    @ViewBuilder
    func recentPathsMenu(_ title: String, field: SettingsPathField) -> some View {
        let alternatives = recentPathAlternatives(for: field)
        let family = field.isFamilySpecific ? ModelFamily.key(of: draft) : nil
        if let recentField = field.recentField, !alternatives.isEmpty {
            Menu {
                ForEach(alternatives, id: \.path) { entry in
                    Button {
                        applyPickedPath(field, path: entry.path)
                    } label: {
                        Text(entry.availability == .available
                             ? PathText.presenting(entry.path)
                             : "\(PathText.presenting(entry.path)) — volume not mounted")
                    }
                    .disabled(entry.availability != .available)
                }
                Divider()
                Button("Clear Menu") {
                    server.clearRecentSelections(field: recentField, family: family)
                }
            } label: {
                Image(systemName: "clock.arrow.circlepath")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(isRefreshingDerivedState)
            .help(field.isFamilySpecific ? "Previously used with this model" : "Previously used paths")
            .accessibilityLabel("Previously used paths for \(title)")
        }
    }

    /// The Hugging Face models applied before, other than the one in the
    /// field. Separate from the suggestions: those are the app's own list,
    /// these are the user's history.
    @ViewBuilder
    var recentModelsMenu: some View {
        let current = draft.huggingFaceModel.trimmingCharacters(in: .whitespaces)
        let models = server.recentSelections.recentPaths(for: .huggingFaceModel).filter { $0 != current }
        if !models.isEmpty {
            Menu {
                ForEach(models, id: \.self) { model in
                    Button(model) { draft.huggingFaceModel = model }
                }
                Divider()
                Button("Clear Menu") {
                    server.clearRecentSelections(field: .huggingFaceModel)
                }
            } label: {
                Image(systemName: "clock.arrow.circlepath")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Previously used models")
            .accessibilityLabel("Previously used Hugging Face models")
        }
    }

    /// The Splash installs found on this Mac, other than the one chosen.
    @ViewBuilder
    var installedSplashMenu: some View {
        let current = ServerConfiguration.recentFileKey(draft.splashPath)
        let found = SplashLauncher.installedPaths().filter { ServerConfiguration.recentFileKey($0) != current }
        if !found.isEmpty {
            Menu {
                ForEach(found, id: \.self) { path in
                    Button(SplashLauncher.description(ofPath: path)) {
                        applyPickedPath(.splash, path: path)
                    }
                }
            } label: {
                Image(systemName: "sparkle.magnifyingglass")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Splash installs found on this Mac")
            .accessibilityLabel("Splash installs found on this Mac")
        }
    }

    struct RecentPathEntry {
        let path: String
        let availability: ServerConfiguration.PathAvailability
    }

    func recentPathAlternatives(for field: SettingsPathField) -> [RecentPathEntry] {
        guard let recentField = field.recentField else { return [] }
        let family = field.isFamilySpecific ? ModelFamily.key(of: draft) : nil
        // A projector or draft is offered only once the model says whose it is.
        if field.isFamilySpecific, family == nil { return [] }
        let current = ServerConfiguration.recentFileKey(storedPath(for: field))
        return server.recentSelections.recentPaths(for: recentField, family: family).compactMap { path in
            guard ServerConfiguration.recentFileKey(path) != current else { return nil }
            let availability = ServerConfiguration.recentPathAvailability(path)
            return availability == .missing ? nil : RecentPathEntry(path: path, availability: availability)
        }
    }
}

// MARK: - Choice titles

extension ServerConfiguration.KVFormat {
    var title: String {
        switch self {
        case .standard: return "Engine default (8-bit)"
        case .int8: return "8-bit (INT8)"
        case .bf16: return "16-bit (BF16)"
        case .nvfp4: return "4-bit (NVFP4)"
        case .q4gs32zpf16: return "4-bit (INT4)"
        }
    }
}

extension ServerConfiguration.ExpertFileCache {
    var title: String {
        switch self {
        case .standard: return "Engine default (off)"
        case .on: return "On"
        case .off: return "Off"
        }
    }
}

extension ServerConfiguration.PLEFileCache {
    var title: String {
        switch self {
        case .standard: return "Engine default"
        case .auto: return "Auto"
        case .on: return "On"
        case .off: return "Off"
        }
    }
}

extension ServerConfiguration.StateFormat {
    var title: String {
        switch self {
        case .standard: return "Engine default (32-bit)"
        case .fp32: return "32-bit (FP32)"
        case .bf16: return "16-bit (BF16)"
        }
    }
}

extension ServerConfiguration.CachedStates {
    /// An engine without the option keeps cached states as the Recurrent state
    /// is set, so it has no 8-bit default to name.
    func title(engineHasOption: Bool) -> String {
        guard self == .standard, !engineHasOption else { return title }
        return "Engine default (as Recurrent state)"
    }

    var title: String {
        switch self {
        case .standard: return "Engine default (8-bit)"
        case .int8: return "8-bit (INT8)"
        case .exact: return "Exact"
        }
    }
}

extension ServerConfiguration.Weights {
    /// An engine without the option chooses by the kind of file, so it has no
    /// original default to name.
    func title(engineHasOption: Bool) -> String {
        guard self == .standard, !engineHasOption else { return title }
        return "Engine default"
    }

    var title: String {
        switch self {
        case .standard: return "Engine default (original)"
        case .auto: return "Auto"
        }
    }
}

extension ServerConfiguration.Activations {
    var title: String {
        switch self {
        case .standard: return "Model default"
        case .auto: return "Auto"
        case .bf16: return "16-bit (BF16)"
        }
    }

    /// The release that made Auto the default of Qwen4-35B-A3B and Muse
    /// Glimmer too, as of every model but Inkling-2.
    static let autoForEveryModelButInklingRelease = SplashVersion(1, 9, 2)

    /// What Settings says of the model default. An engine whose release is
    /// not known is given the newest release's.
    static func note(for build: SplashBuild) -> String {
        let rounding = "Auto rounds activations to 8 bits where the GPU multiplies them twice as fast (M5 and later) and keeps them 16-bit elsewhere. 16-bit keeps every activation 16-bit, for evaluations and parity."
        if build.version == nil || build.isAtLeast(autoForEveryModelButInklingRelease) {
            return "The model default is Auto, except for Inkling-2, where it is 16-bit. \(rounding)"
        }
        return "The model default is Auto, except for Inkling-2 on Splash 1.7.4 and later, Qwen4-35B-A3B on 1.7.6 to 1.9.1 and Muse Glimmer on 1.9.0 and 1.9.1, where it is 16-bit. \(rounding)"
    }
}

extension ServerConfiguration.ReasoningEffort {
    var title: String {
        switch self {
        case .modelDefault: return "Model default"
        case .off: return "Off"
        case .minimal: return "Minimal"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .xhigh: return "Extra high"
        case .max: return "Maximum"
        }
    }
}

extension ServerConfiguration.ReasoningScope {
    var title: String {
        switch self {
        case .requestsWithoutOne: return "Requests that set none"
        case .everyRequest: return "Every request"
        }
    }
}

extension ServerConfiguration.StrictThinking {
    var title: String {
        switch self {
        case .standard: return "Engine default"
        case .off: return "Off"
        case .auto: return "When tools are available"
        case .on: return "Always"
        }
    }
}

extension ServerConfiguration.VerifyRows {
    var title: String {
        switch self {
        case .standard: return "Engine default"
        case .auto: return "Auto"
        case .all: return "All rows"
        }
    }
}

/// An address shown as text. It opens on a click when `opens`, copies from the
/// context menu, and is grayed out when it is not `enabled`.
struct AddressField: View {
    let url: URL?
    let opens: Bool
    let enabled: Bool
    var body: some View {
        let text = url?.absoluteString ?? "Not a valid address"
        HStack(spacing: 6) {
            Group {
                if opens, enabled, let url {
                    Button { AddressActions.open(url) } label: { label(text, color: .accentColor) }
                        .buttonStyle(.plain)
                        .help("Open \(text)")
                } else {
                    label(text, color: enabled ? .primary : .secondary)
                }
            }
            .contextMenu {
                if enabled, let url {
                    Button("Copy Address") { AddressActions.copy(url) }
                }
            }
            .accessibilityLabel(text)
            if enabled, let url {
                CopyButton(help: "Copy address") { AddressActions.copy(url) }
            }
        }
    }

    private func label(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(.callout, design: .monospaced))
            .foregroundStyle(color)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.disabled)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            .opacity(enabled ? 1 : 0.5)
    }
}

/// The copy icon beside a value: one click copies it, and the icon shows a
/// check mark for a moment so the click is seen to have worked.
struct CopyButton: View {
    let help: String
    let action: () -> Void
    @State private var copied = false

    var body: some View {
        Button {
            action()
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            // Both marks stay in the layout and one is shown, so the button
            // keeps the size of the larger and the row never changes height.
            ZStack {
                Image(systemName: "square.on.square").opacity(copied ? 0 : 1)
                Image(systemName: "checkmark").opacity(copied ? 1 : 0)
            }
            .frame(width: 18)
            .accessibilityHidden(true)
        }
        .buttonStyle(.borderless)
        .help(help)
        .accessibilityLabel(help)
    }
}
