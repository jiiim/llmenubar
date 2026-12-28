// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import AppKit
import Foundation

/// The addresses a configured server answers at, as reached from this Mac.
/// What Settings and the menu show, open and copy.
struct SplashEndpoints: Equatable, Sendable {
    /// The browser chat page.
    let chatPage: URL?
    /// The base URL OpenAI SDKs and clients take.
    let openAIBase: URL?
    /// The base URL Anthropic SDKs and clients take.
    let anthropicBase: URL?
    /// The path of the socket, when the server listens on one. No URL reaches
    /// it, so the three above are nil then.
    let socketPath: String?

    init(host: String, port: Int) {
        let address = ListenAddress(host)
        chatPage = address.url(port: port, path: "/")
        openAIBase = address.url(port: port, path: "/v1")
        anthropicBase = address.url(port: port, path: "")
        socketPath = address.socketPath
    }

    /// Whether the menu's address line opens the chat page: the server is
    /// running and serves one.
    static func opensChatPage(status: ServerStatus, chatPageEnabled: Bool) -> Bool {
        guard chatPageEnabled else { return false }
        if case .running = status { return true }
        return false
    }

    init(_ configuration: ServerConfiguration.Config) {
        self.init(host: configuration.host, port: configuration.port)
    }
}

/// The context window the Qwen families are built with, in tokens: 256K,
/// where K is 1024. Splash serves up to it without YaRN. Inkling-2-Mini has
/// a window of its own, `inklingTokens`, and so have Qwen4, `qwen4Tokens`,
/// Muse Glimmer, `museGlimmerTokens`, and Mistral 5 Nano, `mistral5Tokens`.
enum NativeContextWindow {
    static let tokens = 262_144
    /// Inkling-2-Mini's native window, 1024K, and the most Splash serves of
    /// it. Separate facts from `SplashOptionValues.maximumContextTokens` and
    /// `previousMaximumContextTokens` that currently match them; tested
    /// together so a change to one prompts checking the other.
    static let inklingTokens = 1_048_576
    static let inklingServedTokens = 1_010_000
    /// Qwen4's native window, 1024K. Splash 1.7.6 added Qwen4-35B-A3B and
    /// raised `SplashOptionValues.maximumContextTokens` to match it.
    static let qwen4Tokens = 1_048_576
    /// Muse Glimmer's native window, 1024K. Its full layers have no RoPE to
    /// stretch, so there is no YaRN past it.
    static let museGlimmerTokens = 1_048_576
    /// Mistral 5 Nano's native window, 1024K, which Splash 1.9.3 serves whole.
    /// Its layers rotate nothing by position, so there is no YaRN past it.
    static let mistral5Tokens = 1_048_576

    /// `262,144 tokens (256K)`, with commas in every locale.
    static var description: String { description(of: tokens) }

    /// `1,048,576 tokens (1024K)`.
    static func description(of tokens: Int) -> String {
        "\(grouped(tokens)) tokens (\(tokens / 1_024)K)"
    }

    /// `1,010,000`, with commas in every locale.
    static func grouped(_ number: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.groupingSize = 3
        return formatter.string(from: NSNumber(value: number)) ?? String(number)
    }

    /// What the Context length setting says of the window of the model
    /// `config` serves.
    static func note(for config: ServerConfiguration.Config, derived: SplashDerivedState = .uninspected) -> String {
        let units = "Tokens, with K for 1024 or M for a million, such as 100K or 1M."
        if ModelFamily.isInkling(config, localIdentity: derived.localModelIdentity) {
            return "\(units) The native window is \(description(of: inklingTokens)), and the engine serves up to \(grouped(inklingServedTokens)) of them. Auto serves as much as memory holds."
        }
        if ModelFamily.isMuseGlimmer(config, localIdentity: derived.localModelIdentity) {
            return "\(units) The native window is \(description(of: museGlimmerTokens)). Auto serves as much as memory holds."
        }
        if ModelFamily.isMistral5(config, localIdentity: derived.localModelIdentity) {
            return "\(units) The native window is \(description(of: mistral5Tokens)). Auto serves as much as memory holds."
        }
        if ModelFamily.isQwen4(config, localIdentity: derived.localModelIdentity) {
            return "\(units) The native window is \(description(of: qwen4Tokens)). Auto serves as much as memory holds."
        }
        return "\(units) The native window is \(description). Past it the engine turns on YaRN, which changes answers at every length. Auto serves the native window when memory holds it, and otherwise as much as memory holds."
    }
}

/// What the menu's "API Information" submenu offers for a configuration.
struct APIInformationMenu: Equatable {
    static let keyTitle = "Copy API Key"
    static let keyTitleWhenNotSet = "Copy API Key (not set)"
    /// The subtitle under the engine line while it opens the chat page.
    static let openChatSubtitle = "Open Chat in Browser"

    let anthropic: URL?
    let openAI: URL?
    let keyTitle: String
    let keyIsAvailable: Bool

    init(_ configuration: ServerConfiguration.Config) {
        let endpoints = SplashEndpoints(configuration)
        anthropic = endpoints.anthropicBase
        openAI = endpoints.openAIBase
        keyIsAvailable = !configuration.apiKey.trimmingCharacters(in: .whitespaces).isEmpty
        keyTitle = keyIsAvailable ? Self.keyTitle : Self.keyTitleWhenNotSet
    }
}

enum AddressActions {
    @MainActor
    static func copy(_ url: URL) {
        copy(url.absoluteString)
    }

    @MainActor
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Copy a secret. Clipboard managers that follow the convention skip what
    /// is marked concealed.
    @MainActor
    static func copySecret(_ text: String) {
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, concealed], owner: nil)
        pasteboard.setString(text, forType: .string)
        pasteboard.setData(Data(), forType: concealed)
    }

    @MainActor
    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}
