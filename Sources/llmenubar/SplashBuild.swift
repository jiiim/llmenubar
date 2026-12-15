// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Foundation

/// A release number: `1.7.2`.
struct SplashVersion: Comparable, Equatable, Sendable {
    var major: Int
    var minor: Int
    var patch: Int

    init(_ major: Int, _ minor: Int, _ patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// The release a version text names: `1.7.2`, or `1.7.1` for a build
    /// between releases such as `1.7.1-42-g705ad7ac`, which comes after that
    /// release and may come before the next. Nil for `source checkout`.
    init?(parsing text: String) {
        let release = text.prefix { $0 != "-" }
        let parts = release.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (2...3).contains(parts.count), !parts.contains(nil) else { return nil }
        self.init(parts[0] ?? 0, parts[1] ?? 0, parts.count == 3 ? (parts[2] ?? 0) : 0)
    }

    static func < (lhs: SplashVersion, rhs: SplashVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}

/// What the selected `splash` executable says about itself: that it is Splash,
/// which release, and which `serve` options it takes.
///
/// Splash ships often and gains options between releases. The app reads the
/// answer from the executable each time instead of remembering a version, so a
/// Splash upgraded or rebuilt between launches is judged as it is now.
struct SplashBuild: Equatable, Sendable {
    enum Identity: Equatable, Sendable {
        /// Not inspected yet, or the executable could not be run.
        case unknown
        /// Ran, and is not Splash.
        case notSplash
        /// `Splash 1.5.0`, or `Splash (source checkout)`.
        case splash(version: String)
    }

    var identity: Identity
    /// Every `--option` named in `splash serve --help`. Empty when it could
    /// not be read.
    var serveFlags: Set<String>
    /// The values `splash serve --help` lists for the options that take one of
    /// a few, such as `--kv-format {int8,bf16}`. An option whose help lists none
    /// has no entry.
    var serveChoices: [String: Set<String>] = [:]

    static let unknown = SplashBuild(identity: .unknown, serveFlags: [])

    var isSplash: Bool {
        if case .splash = identity { return true }
        return false
    }

    /// `1.5.0`, or `source checkout`.
    var displayVersion: String? {
        guard case .splash(let version) = identity else { return nil }
        return version
    }

    /// The release number, nil for a build that is not Splash, could not be
    /// inspected or is a source checkout.
    var version: SplashVersion? { displayVersion.flatMap { SplashVersion(parsing: $0) } }

    /// Whether this is Splash at `minimum` or later. A build whose release is
    /// not known is not.
    func isAtLeast(_ minimum: SplashVersion) -> Bool {
        guard let version else { return false }
        return version >= minimum
    }

    /// Whether `serve` takes `flag`. A build that could not be inspected is
    /// given the benefit of the doubt: the launch itself reports an option the
    /// executable refuses.
    func supports(_ flag: String) -> Bool {
        guard isSplash, !serveFlags.isEmpty else { return true }
        return serveFlags.contains(flag)
    }

    /// Whether cached recurrent states have a storage format of their own.
    /// Before 1.7.0 they were stored in `--state-format`'s, 32-bit unless set.
    var hasCachedStatesOption: Bool { supports("--cached-states") }

    /// Whether `--weights` chooses how 16-bit weights load, as from 1.7.4,
    /// whose default keeps them as stored.
    var hasWeightsOption: Bool { supports("--weights") }

    /// Whether `--host` takes `unix:PATH`. The Splash development build 1.6.2,
    /// and release 1.7.0 after it, added that and `--reasoning-effort`
    /// together, and the help names no value for `--host`, so the second
    /// option stands for the first.
    var supportsUnixSocket: Bool { supports("--reasoning-effort") }

    /// The Splash releases whose offline rules and installed-model layout the
    /// offline checks were read from. A later release may have changed either,
    /// so for any other build those checks stay silent and Splash decides.
    static let offlineChecksVerified: Set<String> = ["1.7.8", "1.8.0", "1.8.1", "1.8.2"]

    /// Whether the offline checks (what is downloaded, and so what Apply
    /// refuses while working offline) match this build. False for a build
    /// whose release is not exactly one of those read, such as a newer
    /// release, a build between releases, or one not inspected.
    var offlineChecksMatch: Bool {
        guard isSplash, let displayVersion else { return false }
        return Self.offlineChecksVerified.contains(displayVersion)
    }

    /// How this engine chooses among a repository's shared n-gram tables. A
    /// release before 1.8.0 follows 1.7.8; any other build, one between
    /// releases or not inspected included, follows the newest rule.
    var sharedTableRule: SharedTableRule {
        guard let version, let text = displayVersion, !text.contains("-"),
              version < SplashVersion(1, 8, 0)
        else { return .bf16First }
        return .q8First
    }

    /// Whether `--loop-adapter` takes `OWNER/REPO:FOLDER`. Release 1.7.8 added
    /// that and `--strict-thinking` together, and the help's list of options
    /// does not say what values one takes, so the second option stands for the
    /// first.
    var supportsHubLoopAdapter: Bool { supports("--strict-thinking") }

    /// The release that added `--kv-format nvfp4`, for an engine whose help
    /// lists no values for `--kv-format`.
    static let nvfp4KVRelease = SplashVersion(1, 8, 0)

    /// Whether `--kv-format` takes `nvfp4`. The values the help lists decide,
    /// whatever the release number says, as a build between releases may have
    /// it. Without a list, the release number stands for it, and an engine
    /// whose release is not known is given the benefit of the doubt; the
    /// launch reports a value it refuses.
    var supportsNVFP4KV: Bool {
        if let values = serveChoices["--kv-format"] { return values.contains("nvfp4") }
        return version == nil || isAtLeast(Self.nvfp4KVRelease)
    }

    /// The release that made `--strict-thinking` take `auto` and `off`, for an
    /// engine whose help lists no values for it.
    static let strictThinkingValuesRelease = SplashVersion(1, 8, 1)

    /// Whether `--strict-thinking` takes `auto` and `off`. A build between
    /// releases may have them already, so the values the help lists, as
    /// `[auto|on|off]`, decide where it lists any; else the release number
    /// does, and an engine whose release is not known is given the benefit of
    /// the doubt; the launch reports a value it refuses.
    var supportsStrictThinkingValues: Bool {
        if let values = serveChoices["--strict-thinking"] { return values.contains("auto") }
        return version == nil || isAtLeast(Self.strictThinkingValuesRelease)
    }

    /// The release whose offline start with a local draft or a LoRA adapter
    /// serves the installed model as it is, whatever the Hub cache holds.
    static let installedBaseRelease = SplashVersion(1, 8, 1)

    var reusesInstalledBaseOffline: Bool { isAtLeast(Self.installedBaseRelease) }

    /// The release that made `--ple-file-cache` take `auto`.
    static let pleFileCacheAutoRelease = SplashVersion(1, 8, 1)

    /// Whether `--ple-file-cache` takes `auto`: the values the help lists decide
    /// where it lists any, else the release number, and an engine whose release
    /// is not known is given the benefit of the doubt.
    var supportsPLEFileCacheAuto: Bool {
        if let values = serveChoices["--ple-file-cache"] { return values.contains("auto") }
        return version == nil || isAtLeast(Self.pleFileCacheAutoRelease)
    }

    /// The release that made `--shutdown-timeout` start with `0` or `off`.
    /// Before it the launcher passed the zero on as `0.0`, which the server
    /// refused, so the start failed.
    static let immediateShutdownRelease = SplashVersion(1, 8, 2)

    /// Whether `--shutdown-timeout` takes `0` and `off`. The help says it does
    /// in every release that has the option and lists no values to read, so
    /// the release number decides, and an engine whose release is not known
    /// is given the benefit of the doubt; the launch reports a value it
    /// refuses.
    var supportsImmediateShutdown: Bool {
        version == nil || isAtLeast(Self.immediateShutdownRelease)
    }

    // MARK: Parsing

    static func parseIdentity(fromVersionOutput output: String) -> Identity {
        let line = output
            .split(whereSeparator: \.isNewline)
            .first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        guard line.hasPrefix("Splash") else { return .notSplash }
        let rest = line.dropFirst("Splash".count).trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("("), rest.hasSuffix(")") {
            return .splash(version: String(rest.dropFirst().dropLast()))
        }
        // A release starts with a number: `1.6.0`, or a build between releases
        // such as `1.5.0-42-g705ad7ac`. Any other word after the name is some
        // other program that happens to start with the same letters.
        guard rest.first?.isNumber == true,
              rest.allSatisfy({ !$0.isWhitespace })
        else { return .notSplash }
        return .splash(version: rest)
    }

    private static let optionPattern = try! NSRegularExpression(
        pattern: "(?<![A-Za-z0-9-])--[a-z][a-z0-9]*(?:-[a-z0-9]+)*"
    )

    static func parseServeFlags(fromHelp help: String) -> Set<String> {
        let range = NSRange(help.startIndex..., in: help)
        var flags = Set<String>()
        for match in optionPattern.matches(in: help, range: range) {
            if let swiftRange = Range(match.range, in: help) {
                flags.insert(String(help[swiftRange]))
            }
        }
        return flags
    }

    private static let choicesPattern = try! NSRegularExpression(
        pattern: "(?<![A-Za-z0-9-])(--[a-z][a-z0-9]*(?:-[a-z0-9]+)*) \\{([^{}\\s]+)\\}"
    )

    /// An option whose optional value is one of several, `--strict-thinking
    /// [auto|on|off]`, as Splash 1.8.1 words it.
    private static let optionalChoicesPattern = try! NSRegularExpression(
        pattern: "(?<![A-Za-z0-9-])(--[a-z][a-z0-9]*(?:-[a-z0-9]+)*) \\[([a-z0-9]+(?:\\|[a-z0-9]+)+)\\]"
    )

    /// The values the help lists after an option, in braces, `--kv-format
    /// {int8,bf16}`, or as an optional value in brackets, `--strict-thinking
    /// [auto|on|off]`, which it gives in the usage and again with the option.
    static func parseServeChoices(fromHelp help: String) -> [String: Set<String>] {
        var choices: [String: Set<String>] = [:]
        for (pattern, separator) in [(choicesPattern, Character(",")), (optionalChoicesPattern, Character("|"))] {
            for match in pattern.matches(in: help, range: NSRange(help.startIndex..., in: help)) {
                guard let flag = Range(match.range(at: 1), in: help), let list = Range(match.range(at: 2), in: help)
                else { continue }
                let values = help[list].split(separator: separator).map(String.init)
                choices[String(help[flag]), default: []].formUnion(values)
            }
        }
        return choices
    }

    // MARK: Inspection

    /// Run the executable and read what it reports. Blocks for at most a few
    /// seconds per question, so call it off the main thread.
    static func inspecting(path: String) -> SplashBuild {
        guard case .success(let launcher) = SplashLauncher.resolve(path: path) else { return .unknown }
        return inspecting(launcher: launcher)
    }

    static func inspecting(launcher: SplashLauncher) -> SplashBuild {
        func ask(_ arguments: [String]) -> CommandOutput? {
            run(launcher.executable, launcher.leadingArguments + arguments, environment: launcher.environment, timeout: 10)
        }
        guard let version = ask(["--version"]) else { return .unknown }
        // A program that refuses `--version` is not Splash.
        guard version.status == 0 else { return SplashBuild(identity: .notSplash, serveFlags: []) }
        let identity = parseIdentity(fromVersionOutput: version.output)
        guard case .splash = identity else {
            return SplashBuild(identity: identity, serveFlags: [])
        }
        let help = ask(["serve", "--help"])
        let text = help.flatMap { $0.status == 0 ? $0.output : nil }
        return SplashBuild(
            identity: identity,
            serveFlags: text.map(parseServeFlags(fromHelp:)) ?? [],
            serveChoices: text.map(parseServeChoices(fromHelp:)) ?? [:]
        )
    }

    struct CommandOutput: Sendable {
        let status: Int32
        let output: String
    }

    /// Run `executable` with `arguments`, giving up after `timeout` seconds.
    /// Output goes to a private temporary file rather than a pipe, so a program
    /// that writes more than a pipe holds cannot stall waiting to be read.
    static func run(
        _ executable: String,
        _ arguments: [String],
        environment: [String: String] = [:],
        timeout: TimeInterval
    ) -> CommandOutput? {
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-inspect-\(UUID().uuidString)")
        guard FileManager.default.createFile(
            atPath: outputURL.path,
            contents: nil,
            attributes: [.posixPermissions: 0o600]
        ), let output = try? FileHandle(forWritingTo: outputURL) else { return nil }
        defer {
            try? output.close()
            try? FileManager.default.removeItem(at: outputURL)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        if !environment.isEmpty {
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, added in added }
        }

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        guard finished.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            if finished.wait(timeout: .now() + 0.2) != .success {
                // The process has not been reaped, so its PID still belongs to
                // this invocation. Bound inspection cleanup even if TERM is ignored.
                kill(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 2)
            }
            return nil
        }

        try? output.synchronize()
        guard let reader = try? FileHandle(forReadingFrom: outputURL) else { return nil }
        defer { try? reader.close() }
        let data = (try? reader.read(upToCount: 256 * 1_024)) ?? Data()
        return CommandOutput(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }
}
