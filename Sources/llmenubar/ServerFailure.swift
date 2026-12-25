// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Foundation

/// Why a launch was attempted. This decides how a failure reaches the user:
/// a manual start gets a modal alert; a start when the app opens, an
/// internal relaunch and a start from a script get a notification, since the
/// app may have opened at login or in the background and a script has no one
/// to click an alert.
enum ServerLaunchSource: Equatable {
    case manual
    /// The start-at-launch preference, when the app finishes launching.
    case atLaunch
    case restart
    /// A start asked for by a script, which reads the failure from the status.
    case scripted
}

enum ServerSettingsDestination: String, Equatable {
    case general
    case model
    case server
    case memory
    case cache
    case api
    case requests
    case diagnostics
}

@MainActor
enum SettingsNavigation {
    static let pendingPaneKey = "llmenubar.pendingSettingsPane"
    static let destinationNotification = Notification.Name("llmenubar.settingsDestination")
    private static var openSettingsAction: (() -> Void)?
    private static var openGeneration = 0

    static func install(openSettings: @escaping () -> Void) {
        openSettingsAction = openSettings
    }

    static func request(_ destination: ServerSettingsDestination) {
        UserDefaults.standard.set(destination.rawValue, forKey: pendingPaneKey)
    }

    static func open(_ destination: ServerSettingsDestination? = nil) {
        openGeneration &+= 1
        let generation = openGeneration
        guard let destination else {
            // Ordinary Settings opens the pane the user last selected.
            UserDefaults.standard.removeObject(forKey: pendingPaneKey)
            openSettingsAction?()
            return
        }
        request(destination)
        openSettingsAction?()
        // Opening a Settings scene is asynchronous. Give SwiftUI a turn to
        // install the view's notification subscription before delivering the
        // requested pane; the persisted request remains as an onAppear fallback.
        DispatchQueue.main.async {
            guard generation == openGeneration else { return }
            NotificationCenter.default.post(
                name: destinationNotification,
                object: destination.rawValue
            )
        }
    }

    static func consumePendingPane() -> ServerSettingsDestination? {
        guard let rawValue = UserDefaults.standard.string(forKey: pendingPaneKey),
              let destination = ServerSettingsDestination(rawValue: rawValue)
        else { return nil }
        UserDefaults.standard.removeObject(forKey: pendingPaneKey)
        return destination
    }
}

struct ServerLaunchFailure: Equatable, Identifiable {
    let id: UUID
    let message: String
    let source: ServerLaunchSource
    let settingsDestination: ServerSettingsDestination

    init(
        message: String,
        source: ServerLaunchSource,
        settingsDestination: ServerSettingsDestination? = nil,
        id: UUID = UUID()
    ) {
        self.id = id
        self.message = message
        self.source = source
        self.settingsDestination = settingsDestination ?? Self.destination(for: message)
    }

    var notificationTitle: String {
        source == .restart ? "The engine could not restart" : "The engine could not start"
    }

    var notificationBody: String {
        let limit = 240
        guard message.count > limit else { return message }
        return String(message.prefix(limit - 1)) + "…"
    }

    /// The pane a failure message is about, judged by what it names.
    private static func destination(for message: String) -> ServerSettingsDestination {
        let lowercased = message.lowercased()
        // What only one pane sets is named first, so a message that also says
        // "model" in passing still opens the pane that can fix it.
        if lowercased.contains("socket") { return .server }
        if lowercased.contains("api key") { return .api }
        if lowercased.contains("log's volume") || lowercased.contains("server log") { return .diagnostics }
        if lowercased.contains("--lora") || lowercased.contains("lora adapter") || lowercased.contains("peft") {
            return .model
        }
        // A tower Splash refuses ends "use --language-only to serve text only",
        // which Text only in the Model pane does.
        if lowercased.contains("--language-only") || lowercased.contains("vision tower") {
            return .model
        }
        if lowercased.contains("chat template") || lowercased.contains("loop adapter")
            || lowercased.contains("--loop-adapter") || lowercased.contains("loop_adapter_mlx") {
            return .model
        }
        if lowercased.contains("--cache-history-spacing") || lowercased.contains("--max-cache-disk")
            || lowercased.contains("--persistent-cache") || lowercased.contains("--cache-dir")
            || lowercased.contains("ssd cache") {
            return .cache
        }
        // The flags, not the words: a bad weights file is about the model.
        // This app's own checks say "KV cache" where Splash's name the flag.
        if lowercased.contains("cached") || lowercased.contains("--weights")
            || lowercased.contains("--activations") || lowercased.contains("--kv-format")
            || lowercased.contains("--ple-file-cache") || lowercased.contains("--expert-file-cache")
            || lowercased.contains("kv cache") {
            return .memory
        }
        if lowercased.contains("reasoning") || lowercased.contains("thinking")
            || lowercased.contains("sampling") || lowercased.contains("concurrent")
            || lowercased.contains("--shutdown-timeout") || lowercased.contains("--gpu-share") || lowercased.contains("--decode-gap")
            || lowercased.contains("--queue-size") {
            return .requests
        }
        if lowercased.contains("neural engine") || lowercased.contains("calibrat") { return .memory }
        if lowercased.contains("model") || lowercased.contains("projector")
            || lowercased.contains("draft") || lowercased.contains("cannot resolve") {
            return .model
        }
        if lowercased.contains("port") || lowercased.contains("address already in use") {
            return .server
        }
        if lowercased.contains("memory") || lowercased.contains("context") {
            return .memory
        }
        return .general
    }
}

enum ServerNotification {
    static let openSettingsAction = "llmenubar.openSettings"
    static let launchFailureCategory = "llmenubar.launchFailure"
    static let settingsPaneKey = "settingsPane"
}
