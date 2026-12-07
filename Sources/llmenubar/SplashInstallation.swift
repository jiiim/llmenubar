// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import CryptoKit
import Darwin
import Foundation

// MARK: - Splash installed assemblies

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

        /// Whether this selection has a verified Splash assembly on disk.
        /// Touches the disk; call off the main thread.
        func hasVerifiedAssembly(home: String = NSHomeDirectory()) -> Bool {
            guard let linkPath = linkPath(home: home) else { return false }
            return SplashInstallation.hasVerifiedAssembly(at: linkPath)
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
                let resolved = URL(fileURLWithPath: expanded).resolvingSymlinksInPath()
                let root = resolved.deletingLastPathComponent()
                let hasLauncher = FileManager.default.fileExists(atPath: root.appendingPathComponent("install/launcher.py").path)
                let isPackaged = FileManager.default.fileExists(atPath: root.appendingPathComponent("release.json").path)
                if hasLauncher, !isPackaged {
                    return root.appendingPathComponent("install/models").path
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
        let draft: String?
        let draftRev: String?
        if trimmedDraft.isEmpty {
            draft = nil
            draftRev = nil
        } else if PathText.isAbsolute(trimmedDraft) {
            let expanded = PathText.expandingTilde(trimmedDraft)
            draft = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().path
            draftRev = nil
        } else {
            draft = trimmedDraft
            let trimmedDraftRev = draftRevision.trimmingCharacters(in: .whitespacesAndNewlines)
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
        let digest = SHA256.hash(data: Data(encoded.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(modelsDirectory)/.selections/\(digest)"
    }

    /// Whether `link` resolves to a Splash assembly whose `model.json` is
    /// well-formed and every linked file still exists with its recorded size.
    static func hasVerifiedAssembly(at link: String) -> Bool {
        let manifestPath = (link as NSString).appendingPathComponent("model.json")
        guard let data = FileManager.default.contents(atPath: manifestPath),
              let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (record["version"] as? Int) == 1,
              let sources = record["sources"] as? [String: Any],
              sources["target"] is [String: Any],
              sources["draft"] is [String: Any],
              let files = record["files"] as? [String: [String: Any]],
              !files.isEmpty
        else { return false }

        for (name, entry) in files {
            guard !name.isEmpty, !name.hasPrefix("/"),
                  !name.split(separator: "/").contains(".."),
                  let targetPath = entry["path"] as? String, !targetPath.isEmpty
            else { return false }
            let linkPath = (link as NSString).appendingPathComponent(name)
            guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: linkPath),
                  destination == targetPath
            else { return false }
            var fileStat = stat()
            guard stat(linkPath, &fileStat) == 0 else { return false }
            if let recordedBytes = (entry["bytes"] as? NSNumber)?.int64Value,
               Int64(fileStat.st_size) != recordedBytes {
                return false
            }
        }
        return true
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
