// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import CryptoKit
import XCTest

@testable import llmenubar

final class ConfigurationValidationTests: XCTestCase {
    private typealias Config = ServerConfiguration.Config

    private func valid() -> Config {
        var config = Config()
        config.splashPath = TestHost.splashPath
        config.huggingFaceModel = "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M"
        return config
    }

    /// A build whose offline rules this app's checks were read from.
    private let readBuild = SplashBuild(identity: .splash(version: "1.7.8"), serveFlags: ["--model", "--strict-thinking"])

    private let splash = SplashBuild(
        identity: .splash(version: "1.5.0"),
        serveFlags: ["--model", "--port", "--host", "--mmproj", "--draft-model"]
    )

    func testADefaultedConfigurationWithASplashAndAModelIsValid() {
        XCTAssertEqual(valid().validationErrors(), [:])
        XCTAssertNil(valid().firstValidationError())
    }

    func testAFreshConfigurationNeedsASplashAndAModel() {
        let errors = Config().validationErrors()
        XCTAssertNotNil(errors[.splashPath])
        XCTAssertNotNil(errors[.huggingFaceModel])
    }

    func testSplashPathMustBeAbsoluteAndUsable() {
        var config = valid()
        config.splashPath = "bin/splash"
        XCTAssertNotNil(config.validationErrors()[.splashPath])

        config.splashPath = "~/bin/splash"
        XCTAssertNil(config.validationErrors()[.splashPath])

        var derived = SplashDerivedState()
        derived.splashIssue = "Choose splash, not another executable."
        XCTAssertEqual(valid().validationErrors(derived: derived)[.splashPath], derived.splashIssue)
    }

    func testHuggingFaceModelIDsAreChecked() {
        var config = valid()
        config.huggingFaceModel = "not a model"
        XCTAssertNotNil(config.validationErrors()[.huggingFaceModel])
        config.huggingFaceModel = "owner/repo"
        XCTAssertNil(config.validationErrors()[.huggingFaceModel])
    }

    func testLocalModelsNeedAPathAndTheirFilesMustBeUsable() {
        var config = valid()
        config.modelSource = .local
        XCTAssertNotNil(config.validationErrors()[.modelPath])

        config.modelPath = "/models/m.gguf"
        XCTAssertNil(config.validationErrors()[.modelPath])

        var derived = SplashDerivedState()
        derived.modelIssue = .missing
        XCTAssertEqual(config.validationErrors(derived: derived)[.modelPath], SplashModel.LocalModelIssue.missing.message)
        // The hub field is not the local model's business.
        XCTAssertNil(config.validationErrors(derived: derived)[.huggingFaceModel])
    }

    func testTheProjectorIsCheckedOnlyWhereItIsUsed() {
        var derived = SplashDerivedState()
        derived.visionProjectorIssue = "That file is not a GGUF."

        var config = valid()
        config.modelSource = .local
        config.modelPath = "/models/m.gguf"
        config.visionProjectorPath = "/models/mmproj.gguf"
        XCTAssertNotNil(config.validationErrors(derived: derived)[.visionProjectorPath])

        config.languageOnly = true
        XCTAssertNil(config.validationErrors(derived: derived)[.visionProjectorPath])

        config.languageOnly = false
        config.modelSource = .huggingFace
        XCTAssertNil(config.validationErrors(derived: derived)[.visionProjectorPath])
    }

    func testHubModelsAcceptEitherDraftSourceAndLocalModelsRequireAFolder() {
        var config = valid()
        config.draftModel = "owner/draft"
        XCTAssertNil(config.validationErrors()[.draftModel])
        config.draftModel = "bad draft"
        XCTAssertNotNil(config.validationErrors()[.draftModel])
        config.draftModel = "/models/draft"
        config.draftRevision = "hidden revision"
        let inspected = SplashDerivedState(build: splash)
        XCTAssertEqual(config.validationErrors(derived: inspected), [:])

        config.modelSource = .local
        config.modelPath = "/models/m.gguf"
        config.draftModel = "/models/draft"
        XCTAssertNil(config.validationErrors()[.draftModel])
        config.draftModel = "owner/draft"
        XCTAssertNotNil(config.validationErrors()[.draftModel])
    }

    func testARevisionBelongsToAHubModel() {
        var config = valid()
        config.revision = "main"
        XCTAssertNil(config.validationErrors()[.revision])
        config.revision = "bad rev"
        XCTAssertNotNil(config.validationErrors()[.revision])
        config.revision = "main"
        config.modelSource = .local
        config.modelPath = "/models/m.gguf"
        config.draftRevision = "bad rev"
        XCTAssertNil(config.validationErrors()[.revision], "local files send no revision")
        XCTAssertNil(config.validationErrors()[.draftRevision])
    }

    func testTheWeightsDefaultIsNamedOriginalOnlyWhereTheEngineHasTheOption() {
        XCTAssertEqual(ServerConfiguration.Weights.standard.title(engineHasOption: true), "Engine default (original)")
        XCTAssertEqual(ServerConfiguration.Weights.standard.title(engineHasOption: false), "Engine default")
        XCTAssertEqual(ServerConfiguration.Weights.auto.title(engineHasOption: false), "Auto")
    }

    func testADraftRevisionIsABranchTagOrCommit() {
        var config = valid()
        for good in ["main", "refs/pr/1", "0123abcd"] {
            config.draftRevision = good
            XCTAssertNil(config.validationErrors()[.draftRevision], good)
        }
        for bad in ["bad rev", "-x"] {
            config.draftRevision = bad
            XCTAssertNotNil(config.validationErrors()[.draftRevision], bad)
        }
        XCTAssertEqual(SettingsPane.containing(.draftRevision), .model)
    }

    func testTheStopGraceAcceptsDurationsUpToFifteenSeconds() {
        var config = valid()
        for good in ["", "0", "00", "+1", "5", "05", "15", "2.5s", ".25m", "1e-3", "off"] {
            config.shutdownTimeout = good
            XCTAssertNil(config.validationErrors()[.shutdownTimeout], good)
        }
        for bad in ["-1", "16", "15.001s", "1m", "0s", "0.0", "nan", "inf", "x"] {
            config.shutdownTimeout = bad
            XCTAssertNotNil(config.validationErrors()[.shutdownTimeout], bad)
        }
        XCTAssertEqual(SettingsPane.containing(.shutdownTimeout), .requests)
    }

    func testTheOptionsOfSplash174NeedABuildThatTakesThem() {
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.7.3"), serveFlags: ["--model", "--port", "--host"])
        var config = valid()
        XCTAssertEqual(config.validationErrors(derived: derived), [:], "the defaults need no option")

        config.weights = .auto
        config.draftRevision = "main"
        config.shutdownTimeout = "10"
        let errors = config.validationErrors(derived: derived)
        XCTAssertEqual(Set(errors.keys), [.weights, .draftRevision, .shutdownTimeout])
        XCTAssertEqual(SettingsPane.containing(.weights), .memory)

        derived.build = SplashBuild(identity: .splash(version: "1.7.4"), serveFlags: [
            "--model", "--port", "--host", "--weights", "--draft-revision", "--shutdown-timeout",
        ])
        XCTAssertEqual(config.validationErrors(derived: derived), [:])
    }

    func testAZeroStopGraceNeedsSplash182() {
        let flags: Set<String> = ["--model", "--port", "--host", "--shutdown-timeout"]
        func errors(_ text: String, _ build: SplashBuild) -> [ServerConfiguration.Config.Field: String] {
            var config = valid()
            config.shutdownTimeout = text
            var derived = SplashDerivedState()
            derived.build = build
            return config.validationErrors(derived: derived)
        }
        let release181 = SplashBuild(identity: .splash(version: "1.8.1"), serveFlags: flags)
        for text in ["0", "00", " 0 ", "off", "OFF"] {
            XCTAssertTrue(errors(text, release181)[.shutdownTimeout]?.contains("1.8.2") == true, text)
        }
        for text in ["1", "5", "2.5s", "15"] {
            XCTAssertNil(errors(text, release181)[.shutdownTimeout], text)
        }
        XCTAssertNil(errors("", release181)[.shutdownTimeout], "left unset")

        let release182 = SplashBuild(identity: .splash(version: "1.8.2"), serveFlags: flags)
        let later = SplashBuild(identity: .splash(version: "1.9.0"), serveFlags: flags)
        let unknown = SplashBuild(identity: .splash(version: "source checkout"), serveFlags: flags)
        let between = SplashBuild(identity: .splash(version: "1.8.1-12-gabcdef0"), serveFlags: flags)
        for build in [release182, later, unknown, SplashBuild.unknown] {
            for text in ["0", "off"] { XCTAssertNil(errors(text, build)[.shutdownTimeout], text) }
        }
        XCTAssertNotNil(errors("0", between)[.shutdownTimeout], "a build before the release")

        // An engine without the option is reported with the other options it lacks.
        let without = SplashBuild(identity: .splash(version: "1.7.3"), serveFlags: ["--model", "--port", "--host"])
        XCTAssertTrue(errors("0", without)[.shutdownTimeout]?.contains("--shutdown-timeout") == true)
        XCTAssertFalse(errors("0", without)[.shutdownTimeout]?.contains("1.8.2") == true)
        XCTAssertNotNil(errors("16", release182)[.shutdownTimeout], "the limit stays 15 seconds")
    }

    func testTheStopGraceMessageOffersZeroAndOffOnlyWhereTheEngineTakesThem() {
        let flags: Set<String> = ["--model", "--port", "--host", "--shutdown-timeout"]
        func message(_ build: SplashBuild) -> String? {
            var config = valid()
            config.shutdownTimeout = "20"
            var derived = SplashDerivedState()
            derived.build = build
            return config.validationErrors(derived: derived)[.shutdownTimeout]
        }
        let release181 = SplashBuild(identity: .splash(version: "1.8.1"), serveFlags: flags)
        XCTAssertEqual(message(release181), "Use a duration above 0 up to 15 seconds, such as 2.5s.")
        for version in ["1.8.2", "1.9.0", "source checkout"] {
            let build = SplashBuild(identity: .splash(version: version), serveFlags: flags)
            XCTAssertEqual(message(build), "Use off, 0, or a duration up to 15 seconds, such as 2.5s.", version)
        }
        XCTAssertEqual(message(.unknown), "Use off, 0, or a duration up to 15 seconds, such as 2.5s.")
    }

    func testInvalidSavedHistorySpacingOpensCacheSettings() throws {
        var config = valid()
        config.cacheHistorySpacing = "3K"
        let error = try XCTUnwrap(config.firstValidationError())
        let failure = ServerLaunchFailure(message: "Invalid server configuration: \(error)", source: .manual)
        XCTAssertEqual(failure.settingsDestination, .cache)
    }

    func testTheHistorySpacingTakesATokenCountFromFourK() {
        var config = valid()
        for good in ["", "4K", "4096", "8k", "8_192", "+8K", "8 K", "４k", "16K", "986K", "1M", "1010000"] {
            config.cacheHistorySpacing = good
            XCTAssertNil(config.validationErrors()[.cacheHistorySpacing], good)
        }
        for bad in ["0", "4095", "3K", "1048577", "2M", "auto", "-4K", "8__192", "_8192", "8.5K"] {
            config.cacheHistorySpacing = bad
            XCTAssertNotNil(config.validationErrors()[.cacheHistorySpacing], bad)
        }
        XCTAssertEqual(SettingsPane.containing(.cacheHistorySpacing), .cache)
    }

    func testTheContextAndSpacingCeilingFollowsTheEngineAndTheModel() {
        func derived(_ version: String) -> SplashDerivedState {
            var state = SplashDerivedState()
            state.build = SplashBuild(identity: .splash(version: version), serveFlags: [])
            return state
        }
        // The history spacing takes what the engine does, whatever the model.
        for model in ["unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M", "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"] {
            var config = valid()
            config.huggingFaceModel = model
            for (version, accepted, refused, limit) in [("1.7.6", ["1024K", "1048576", "987K"], ["1048577", "2M"], "1048576"),
                                                        ("1.7.5", ["986K", "1010000"], ["987K", "1010001", "1024K"], "1010000")] {
                for text in accepted {
                    config.cacheHistorySpacing = text
                    XCTAssertNil(config.validationErrors(derived: derived(version))[.cacheHistorySpacing], "\(text) on \(version)")
                }
                for text in refused {
                    config.cacheHistorySpacing = text
                    let message = config.validationErrors(derived: derived(version))[.cacheHistorySpacing]
                    XCTAssertTrue(message?.contains("to \(limit) tokens") == true, "\(text) on \(version): \(String(describing: message))")
                }
            }
        }
        // The context takes what the model serves: Splash 1.7.6 refuses 1024K
        // of Qwen3.8-27B at the start.
        var qwen4 = valid()
        qwen4.huggingFaceModel = "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"
        var other = valid()
        other.huggingFaceModel = "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M"
        for text in ["1024K", "1048576"] {
            qwen4.maxContext = text
            other.maxContext = text
            XCTAssertNil(qwen4.validationErrors(derived: derived("1.7.6"))[.maxContext], text)
            XCTAssertTrue(other.validationErrors(derived: derived("1.7.6"))[.maxContext]?.contains("up to 1010000 ") == true, text)
            XCTAssertTrue(qwen4.validationErrors(derived: derived("1.7.5"))[.maxContext]?.contains("up to 1010000 ") == true, text)
        }
        qwen4.maxContext = "1048577"
        XCTAssertTrue(qwen4.validationErrors(derived: derived("1.7.6"))[.maxContext]?.contains("up to 1048576 ") == true)
        // Muse Glimmer serves its whole native window, as Qwen4 does.
        var muse = valid()
        muse.huggingFaceModel = "meta-models/Muse-Glimmer-1.5-30B-GGUF:INT4-Q4_K"
        for text in ["1024K", "1048576"] {
            muse.maxContext = text
            XCTAssertNil(muse.validationErrors(derived: derived("1.9.0"))[.maxContext], text)
        }
        muse.maxContext = "1048577"
        XCTAssertTrue(muse.validationErrors(derived: derived("1.9.0"))[.maxContext]?.contains("up to 1048576 ") == true)
        other.maxContext = "1010000"
        XCTAssertNil(other.validationErrors(derived: derived("1.7.6"))[.maxContext])
    }

    func testTheHistorySpacingOfSplash175NeedsABuildThatTakesItAndTheSSDCache() {
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.7.4"), serveFlags: ["--model", "--port", "--host", "--max-cache-disk"])
        var config = valid()
        XCTAssertEqual(config.validationErrors(derived: derived), [:], "the default needs no option")

        config.cacheHistorySpacing = "8K"
        config.maxCacheDiskWrites = "200G"
        XCTAssertEqual(Set(config.validationErrors(derived: derived).keys), [.cacheHistorySpacing, .maxCacheDiskWrites])

        config.maxCacheDisk = "0"
        XCTAssertEqual(config.validationErrors(derived: derived), [:], "with the cache off they are not sent")

        config.maxCacheDisk = ""
        config.cacheHistorySpacing = "   "
        config.maxCacheDiskWrites = "   "
        XCTAssertEqual(config.normalized().validationErrors(derived: derived), [:], "blank values are not sent")

        config.cacheHistorySpacing = "8K"
        config.maxCacheDiskWrites = "200G"
        derived.build = SplashBuild(identity: .splash(version: "1.7.5"), serveFlags: [
            "--model", "--port", "--host", "--max-cache-disk-writes", "--cache-history-spacing",
        ])
        XCTAssertEqual(config.validationErrors(derived: derived), [:])
    }

    func testHiddenSSDCacheSettingsDoNotFailWhileTheCacheIsOff() {
        var config = valid()
        config.maxCacheDiskWrites = "auto"
        config.cacheHistorySpacing = "3K"
        config.persistentCache = true
        config.cacheDirectory = "relative/cache"
        XCTAssertEqual(
            Set(config.validationErrors().keys),
            [.maxCacheDiskWrites, .cacheHistorySpacing, .cacheDirectory]
        )

        for off in ["0", "00"] {
            config.maxCacheDisk = off
            XCTAssertEqual(config.validationErrors(), [:], off)
        }
    }

    func testNetworkFields() {
        var config = valid()
        config.host = ""
        XCTAssertNotNil(config.validationErrors()[.host])
        config.host = "127.0.0.1 "
        XCTAssertNil(config.normalized().validationErrors()[.host])
        config.host = "a b"
        XCTAssertNotNil(config.validationErrors()[.host])
        for bad in ["foo/bar", "localhost:8000", "fe80::1%en0", "[]", "::1", "[::1]", "::"] {
            config.host = bad
            XCTAssertNotNil(config.normalized().validationErrors()[.host], bad)
        }
        for good in ["127.0.0.1", "0.0.0.0", "localhost", "mymac.local"] {
            config.host = good
            XCTAssertNil(config.normalized().validationErrors()[.host], good)
        }
        config.host = "localhost:8000"
        XCTAssertEqual(config.normalized().validationErrors()[.host],
                       "Enter the address without a port. The port is set below.")

        config = valid()
        for port in [0, 80, 1_023, 65_536, -1] {
            config.port = port
            XCTAssertNotNil(config.validationErrors()[.port], "\(port)")
        }
        for port in [1_024, 8_000, 65_535] {
            config.port = port
            XCTAssertNil(config.validationErrors()[.port], "\(port)")
        }
        // macOS lets a plain process bind a privileged port on every address.
        config.host = "0.0.0.0"
        for port in [1, 80, 1_023] {
            config.port = port
            XCTAssertNil(config.validationErrors()[.port], "0.0.0.0 \(port)")
        }
        for port in [0, 65_536, -1] {
            config.port = port
            XCTAssertNotNil(config.validationErrors()[.port], "0.0.0.0 \(port)")
        }
        config.host = "192.168.1.5"
        config.port = 80
        XCTAssertNotNil(config.validationErrors()[.port], "a single address needs root")
        config.host = "unix:/tmp/splash.sock"
        XCTAssertNil(config.validationErrors()[.port], "a socket binds no port")
        config.host = "127.0.0.1"

        config.allowedOrigins = "https://a.example, nope"
        XCTAssertNotNil(config.validationErrors()[.allowedOrigins])
        config.allowedOrigins = "https://a.example, *"
        XCTAssertNil(config.validationErrors()[.allowedOrigins])
    }

    func testAnInklingModelMayEndItsThinkingWithItsOwnClose() {
        var config = valid()
        config.huggingFaceModel = "owner/Inkling-2-GGUF:Q4"
        for good in ["Done.</think>", "Done.<|end_message|>", "Done.<|end_message|> \n"] {
            config.thinkingEndText = good
            XCTAssertNil(config.validationErrors()[.thinkingEndText], good)
        }
        config.thinkingEndText = "Done."
        XCTAssertEqual(config.validationErrors()[.thinkingEndText], "The text must end with </think> or <|end_message|>.")

        config.huggingFaceModel = "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M"
        config.thinkingEndText = "Done.<|end_message|>"
        XCTAssertEqual(config.validationErrors()[.thinkingEndText], "The text must end with </think>.", "only Inkling closes with it")
    }

    func testAMuseGlimmerModelMayEndItsThinkingWithItsOwnClose() {
        var config = valid()
        config.huggingFaceModel = "unsloth/Muse-Glimmer-1.5-30B-GGUF:UD-Q4_K_XL"
        for good in ["Done.</think>", "Done.<|eom|>", "Done.<|eom|> \n"] {
            config.thinkingEndText = good
            XCTAssertNil(config.validationErrors()[.thinkingEndText], good)
        }
        config.thinkingEndText = "Done."
        XCTAssertEqual(config.validationErrors()[.thinkingEndText], "The text must end with </think> or <|eom|>.")
        config.thinkingEndText = "Done.<|end_message|>"
        XCTAssertEqual(config.validationErrors()[.thinkingEndText], "The text must end with </think> or <|eom|>.",
                       "Inkling's close is not Muse Glimmer's")

        config.huggingFaceModel = "owner/Inkling-2-GGUF:Q4"
        config.thinkingEndText = "Done.<|eom|>"
        XCTAssertEqual(config.validationErrors()[.thinkingEndText], "The text must end with </think> or <|end_message|>.",
                       "Muse Glimmer's close is not Inkling's")
        config.huggingFaceModel = "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M"
        XCTAssertEqual(config.validationErrors()[.thinkingEndText], "The text must end with </think>.")
    }

    func testALaunchLeavesTheClosingOfALocalModelsThinkingToSplash() {
        var config = valid()
        config.modelSource = .local
        config.modelPath = "/models/m.gguf"
        var derived = SplashDerivedState()
        derived.leavesModelIdentityToSplash = true
        for text in ["Done.<|end_message|>", "Done.<|eom|>", "Done.[/THINK]", "Done.</think>"] {
            config.thinkingEndText = text
            XCTAssertNil(config.validationErrors(derived: derived)[.thinkingEndText], text)
        }
        config.thinkingEndText = "Done."
        XCTAssertEqual(config.validationErrors(derived: derived)[.thinkingEndText],
                       "The text must end with </think>, <|end_message|>, <|eom|> or [/THINK].")
    }

    /// Splash 1.9.3's `thinking_end_tokens` wants the model's own close
    /// (`think_close`, `[/THINK]`) as the last token; `</think>` stands for it.
    func testAMistral5NanoModelMayEndItsThinkingWithItsOwnClose() {
        var config = valid()
        for model in ["unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF:UD-IQ2_XXS",
                      "mlx-community/NemoChonk-Nano-95B-A7B-Preview-oQ4e-mtp"] {
            config.huggingFaceModel = model
            for good in ["Done.</think>", "Done.[/THINK]", "Done.[/THINK] \n"] {
                config.thinkingEndText = good
                XCTAssertNil(config.validationErrors()[.thinkingEndText], "\(model): \(good)")
            }
            config.thinkingEndText = "Done."
            XCTAssertEqual(config.validationErrors()[.thinkingEndText], "The text must end with </think> or [/THINK].", model)
            config.thinkingEndText = "Done.<|eom|>"
            XCTAssertEqual(config.validationErrors()[.thinkingEndText], "The text must end with </think> or [/THINK].",
                           "Muse Glimmer's close is not Mistral's")
        }
        // Another model's own close is not Mistral's.
        config.huggingFaceModel = "unsloth/Muse-Glimmer-1.5-30B-GGUF:UD-Q4_K_XL"
        config.thinkingEndText = "Done.[/THINK]"
        XCTAssertEqual(config.validationErrors()[.thinkingEndText], "The text must end with </think> or <|eom|>.")
        config.huggingFaceModel = "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M"
        XCTAssertEqual(config.validationErrors()[.thinkingEndText], "The text must end with </think>.")
        // A local model, by what it is called and by what its folder holds.
        config.modelSource = .local
        config.modelPath = "/models/NemoChonk-Nano-95B-A7B-Preview-UD-IQ2_XXS-00001-of-00004.gguf"
        var derived = SplashDerivedState()
        derived.localModelIdentity = "nemochonk-nano-95b-a7b-preview"
        XCTAssertNil(config.validationErrors(derived: derived)[.thinkingEndText])
        derived.localModelIdentity = "mistral_large5 mistrallarge5forconditionalgeneration"
        XCTAssertNil(config.validationErrors(derived: derived)[.thinkingEndText])
    }

    /// Mistral 5 Nano serves its whole native window, 1,048,576 tokens, with no YaRN
    /// past it, as Splash 1.9.3's descriptor states (`maximumContextTokens`).
    func testMistral5NanoServesTheMillionTokenWindow() {
        func derived(_ version: String) -> SplashDerivedState {
            var state = SplashDerivedState()
            state.build = SplashBuild(identity: .splash(version: version), serveFlags: [])
            return state
        }
        var config = valid()
        config.huggingFaceModel = "unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF:UD-IQ2_XXS"
        for text in ["1024K", "1048576", "1M", "auto"] {
            config.maxContext = text
            XCTAssertNil(config.validationErrors(derived: derived("1.9.3"))[.maxContext], text)
        }
        config.maxContext = "1048577"
        XCTAssertTrue(config.validationErrors(derived: derived("1.9.3"))[.maxContext]?.contains("up to 1048576 ") == true)
        // A local model by its folder's files or its checkpoint's configuration.
        config.modelSource = .local
        config.modelPath = "/models/NemoChonk"
        config.maxContext = "1024K"
        var local = derived("1.9.3")
        local.localModelIdentity = "nemochonk-nano-95b-a7b-preview"
        XCTAssertNil(config.validationErrors(derived: local)[.maxContext])
        local.localModelIdentity = "mistral_large5 mistrallarge5forconditionalgeneration"
        XCTAssertNil(config.validationErrors(derived: local)[.maxContext])
        local.localModelIdentity = "qwen3.8-27b"
        XCTAssertTrue(config.validationErrors(derived: local)[.maxContext]?.contains("up to 1010000 ") == true)
    }

    /// Splash refuses what it keeps for Qwen4 or Muse Glimmer on Mistral 5 Nano:
    /// no loop adapter, no 4-bit KV cache of either kind, no packed INT4 draft;
    /// and, from its descriptor, no LoRA adapter.
    func testMistral5NanoTakesNothingThatIsKeptForAnotherFamily() {
        let flags: Set<String> = ["--model", "--port", "--host", "--kv-format", "--loop-adapter", "--lora"]
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.9.3"), serveFlags: flags)
        var config = valid()
        for model in ["unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF:UD-IQ2_XXS",
                      "ISTA-DASLab/NemoChonk-Nano-95B-A7B-Preview-GSQ-RCO-GGUF:IQ3_XXS",
                      "mlx-community/NemoChonk-Nano-95B-A7B-Preview-oQ4e-mtp"] {
            config.huggingFaceModel = model
            XCTAssertFalse(ModelFamily.allowsLoopAdapter(config), model)
            XCTAssertFalse(ModelFamily.allowsMuseGlimmerOnly(config), model)
            config.loopAdapterPath = "sliderforthewin/Looped-Qwen4-35B-A3B:mlx/default_t2"
            XCTAssertTrue(config.validationErrors(derived: derived)[.loopAdapterPath]?.contains("Qwen4-35B-A3B") == true, model)
            config.loopAdapterPath = ""
            config.kvFormat = .nvfp4
            XCTAssertTrue(config.validationErrors(derived: derived)[.kvFormat]?.contains("Qwen4-35B-A3B") == true, model)
            config.kvFormat = .q4gs32zpf16
            XCTAssertTrue(config.validationErrors(derived: derived)[.kvFormat]?.contains("Muse Glimmer") == true, model)
            config.kvFormat = .bf16
            XCTAssertNil(config.validationErrors(derived: derived)[.kvFormat], "the 16-bit cache is every model's")
            config.kvFormat = .standard
            config.loraPath = "/models/adapter"
            XCTAssertEqual(config.validationErrors(derived: derived)[.loraPath],
                           "Splash applies no LoRA adapter to Mistral 5 Nano. Choose another model, or use None.", model)
            config.loraPath = ""
        }
        // Splash has applied none to Inkling 2 in any release that takes one.
        config.huggingFaceModel = "unsloth/Inkling-2-Mini-GGUF:UD-Q4_K_M"
        config.loraPath = "/models/adapter"
        XCTAssertEqual(config.validationErrors(derived: derived)[.loraPath],
                       "Splash applies no LoRA adapter to Inkling 2. Choose another model, or use None.")
        // Another family keeps what it had.
        config.huggingFaceModel = "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"
        config.loraPath = "/models/adapter"
        XCTAssertNil(config.validationErrors(derived: derived)[.loraPath])
        // The launch leaves a local model's family to Splash.
        config.huggingFaceModel = "unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF:UD-IQ2_XXS"
        var launch = derived
        launch.leavesModelIdentityToSplash = true
        XCTAssertNil(config.validationErrors(derived: launch)[.loraPath])
    }

    /// Splash 1.9.3 takes at most 3,000 requests in `--queue-size` and refuses a start with more.
    func testTheRequestQueueTakesAtMost3000FromSplash193() {
        func derived(_ version: String, help: [String: Int] = [:]) -> SplashDerivedState {
            var state = SplashDerivedState()
            state.build = SplashBuild(
                identity: .splash(version: version), serveFlags: ["--model", "--port", "--host", "--queue-size"],
                serveMaximums: help)
            return state
        }
        var config = valid()
        for number in ["1", "3000", "+3000", "2999"] {
            config.queueSize = number
            XCTAssertNil(config.validationErrors(derived: derived("1.9.3"))[.queueSize], number)
        }
        config.queueSize = "auto"
        XCTAssertNil(config.validationErrors(derived: derived("1.9.3"))[.queueSize])
        config.queueSize = "3001"
        XCTAssertEqual(config.validationErrors(derived: derived("1.9.3"))[.queueSize],
                       "Use auto, or a whole number from 1 to 3000.")
        XCTAssertNotNil(config.validationErrors(derived: derived("1.10.0"))[.queueSize])
        XCTAssertNotNil(config.validationErrors(derived: derived("1.9.2-4-gabcdef0", help: ["--queue-size": 3000]))[.queueSize],
                        "a build that states the limit")
        // The earlier engines took any number above 0, and a build that is not known is left to Splash.
        for old in ["1.9.2", "1.9.0", "1.9.2-4-gabcdef0"] {
            XCTAssertNil(config.validationErrors(derived: derived(old))[.queueSize], old)
        }
        XCTAssertNil(config.validationErrors()[.queueSize])
        config.queueSize = "x"
        XCTAssertEqual(config.validationErrors(derived: derived("1.9.2"))[.queueSize], "Use auto, or a whole number greater than 0.")
        config.queueSize = "0"
        XCTAssertEqual(config.validationErrors(derived: derived("1.9.3"))[.queueSize], "Use auto, or a whole number from 1 to 3000.")
    }

    func testValuesSplashWouldReadAsOptionsOrRefuse() {
        var config = ServerConfiguration.Config()
        config.allowedHosts = "mymac.local, -evil"
        XCTAssertNotNil(config.validationErrors()[.allowedHosts])
        for bad in ["mymac.local:8000", "a/b", "a b"] {
            config.allowedHosts = bad
            XCTAssertNotNil(config.validationErrors()[.allowedHosts], bad)
        }
        config.allowedHosts = "mymac.local, 192.168.1.5, other.example"
        XCTAssertNil(config.validationErrors()[.allowedHosts])
        config.allowedHosts = "my_mac.local, _dmarc.example"
        XCTAssertNil(config.validationErrors()[.allowedHosts], "Splash takes the name as the Host header spells it")
        config.allowedHosts = "my_mac-.local"
        XCTAssertNotNil(config.validationErrors()[.allowedHosts])
        config.host = "my_mac.local"
        config.allowedHosts = ""
        XCTAssertNotNil(config.validationErrors()[.host], "an underscore is allowed in an allowed host only")
        config.servedModelNames = "-gpt"
        XCTAssertNil(config.validationErrors()[.servedModelNames], "it is sent joined to its option")
        config.servedModelNames = "has space"
        XCTAssertNotNil(config.validationErrors()[.servedModelNames])
        config.thinkingEndText = "-- now the answer. </think>"
        XCTAssertNil(config.validationErrors()[.thinkingEndText], "it is sent joined to its option")
        config.thinkingEndText = "Now the answer. </think>"
        XCTAssertNil(config.validationErrors()[.thinkingEndText])
        for bad in ["Done.", "</thought>", "</think> Done.", "answer"] {
            config.thinkingEndText = bad
            XCTAssertNotNil(config.validationErrors()[.thinkingEndText], bad)
        }
        config.thinkingEndText = "Answer.</think> \n"
        XCTAssertNil(config.validationErrors()[.thinkingEndText], "trailing whitespace is dropped before the launch")
    }

    func testBlankOptionsAreValidAndBadOnesAreNamed() {
        var config = valid()
        config.maxMemory = "28G"
        config.maxContext = "1M"
        config.pleMemory = "off"
        config.expertMemory = "auto"
        config.sparseKVMemory = "1200M"
        config.idleRelease = "off"
        config.maxCacheDisk = "00"
        config.maxCacheDiskWrites = "00"
        config.servedModelNames = "gpt-4o, claude"
        config.thinkingTokenBudget = "0"
        config.maxRequestSize = "128M"
        config.maxImagePixels = "65536"
        config.requestTimeout = "1h"
        config.queueSize = "1"
        config.decodeShare = "0"
        config.decodeGap = "1"
        XCTAssertEqual(config.validationErrors(), [:])

        config.maxMemory = "lots"
        config.maxContext = "2M"
        config.pleMemory = "some"
        config.expertMemory = "0"
        config.sparseKVMemory = "off"
        config.idleRelease = "never"
        config.maxCacheDisk = "-1"
        config.maxCacheDiskWrites = "auto"
        config.servedModelNames = "good, bad name"
        config.thinkingTokenBudget = "-1"
        config.maxRequestSize = "auto"
        config.maxImagePixels = "100"
        config.requestTimeout = "0"
        config.queueSize = "0"
        config.decodeShare = "-1"
        config.decodeGap = "0"
        let errors = config.validationErrors()
        for field in [
            Config.Field.maxMemory, .maxContext, .pleMemory, .expertMemory, .sparseKVMemory, .idleRelease,
            .maxCacheDisk, .maxCacheDiskWrites, .servedModelNames, .thinkingTokenBudget, .maxRequestSize,
            .maxImagePixels, .requestTimeout, .queueSize, .decodeShare, .decodeGap,
        ] {
            XCTAssertNotNil(errors[field], field.rawValue)
        }
    }

    func testTheAPIKeyTakesVisibleASCIIOnly() {
        var config = valid()
        config.apiKey = "llm-0123456789abcdef"
        XCTAssertNil(config.validationErrors()[.apiKey])
        for key in ["has space", "tab\tkey", "naïve", "emoji🔑"] {
            config.apiKey = key
            XCTAssertNotNil(config.validationErrors()[.apiKey], key)
        }
    }

    func testTheLocalNameIsAModelID() {
        var config = valid()
        config.modelSource = .local
        config.modelPath = "/models/m.gguf"
        config.localModelName = "local/huihui-v2-q4"
        XCTAssertNil(config.validationErrors()[.localModelName])
        config.localModelName = "huihui"
        XCTAssertNotNil(config.validationErrors()[.localModelName])
        config.localModelName = "local/check:Q4"
        XCTAssertNil(config.validationErrors()[.localModelName], "Splash takes a variant on a local name")
        config.localModelName = "local/check:"
        XCTAssertNotNil(config.validationErrors()[.localModelName])
        config.localModelName = "local/has space"
        XCTAssertNotNil(config.validationErrors()[.localModelName])
        // A name set for local files is not the Hugging Face model's concern.
        config.modelSource = .huggingFace
        XCTAssertNil(config.validationErrors()[.localModelName])
    }

    func testTheEnvironmentIsCheckedLineByLine() {
        var config = valid()
        config.environment = "SPLASH_CRASH_TRACE=1\n# comment\nA_B2=x y"
        XCTAssertNil(config.validationErrors()[.environment])
        for text in ["NOEQUALS", "1BAD=x", "BAD-NAME=x", "=x", "SPLASH_API_KEY=abc"] {
            config.environment = text
            XCTAssertNotNil(config.validationErrors()[.environment], text)
        }
    }

    func testTheLogPathAndSizeAreChecked() {
        var config = valid()
        config.logPath = "relative/splash.log"
        XCTAssertNotNil(config.validationErrors()[.logPath])
        config = valid()
        config.logMaxSizeMB = 4
        XCTAssertNotNil(config.validationErrors()[.logMaxSizeMB])
        config.logMaxSizeMB = 129
        XCTAssertNotNil(config.validationErrors()[.logMaxSizeMB])
        config.logMaxSizeMB = 5
        XCTAssertNil(config.validationErrors()[.logMaxSizeMB])
        config.logMaxSizeMB = 128
        XCTAssertNil(config.validationErrors()[.logMaxSizeMB])
    }

    // MARK: Options this Splash does not take

    func testAnOptionTheBuildLacksIsRefusedOnlyWhenSet() {
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.2.0"), serveFlags: ["--model", "--port", "--host"])

        var config = valid()
        XCTAssertEqual(config.validationErrors(derived: derived), [:], "defaults need no option the build lacks")

        config.queueSize = "8"
        config.expertMemory = "16G"
        let errors = config.validationErrors(derived: derived)
        XCTAssertTrue(errors[.queueSize]?.contains("--queue-size") == true)
        XCTAssertTrue(errors[.expertMemory]?.contains("--expert-memory") == true)
        XCTAssertNil(errors[.maxMemory])
    }

    func testActivationsNeedABuildThatTakesThem() {
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.5.0"), serveFlags: ["--model", "--port", "--host"])
        var config = valid()
        XCTAssertEqual(config.validationErrors(derived: derived), [:], "the default needs no option")

        for choice in [ServerConfiguration.Activations.auto, .bf16] {
            config.activations = choice
            XCTAssertTrue(config.validationErrors(derived: derived)[.activations]?.contains("--activations") == true)
        }
        XCTAssertEqual(SettingsPane.containing(.activations), .memory)

        derived.build = SplashBuild(identity: .splash(version: "1.6.1"), serveFlags: ["--model", "--port", "--host", "--activations"])
        XCTAssertEqual(config.validationErrors(derived: derived), [:])
    }

    func testCachedStatesNeedABuildThatTakesThem() {
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.6.1"), serveFlags: ["--model", "--port", "--host"])
        var config = valid()
        XCTAssertEqual(config.validationErrors(derived: derived), [:], "the default needs no option")

        config.cachedStates = .exact
        XCTAssertTrue(config.validationErrors(derived: derived)[.cachedStates]?.contains("--cached-states") == true)
        XCTAssertEqual(SettingsPane.containing(.cachedStates), .memory)

        derived.build = SplashBuild(identity: .splash(version: "1.7.0"), serveFlags: ["--model", "--port", "--host", "--cached-states"])
        XCTAssertEqual(config.validationErrors(derived: derived), [:])
    }

    func testTheOptionsOfSplash171NeedABuildThatTakesThem() {
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.7.0"), serveFlags: ["--model", "--port", "--host"])
        var config = valid()
        XCTAssertEqual(config.validationErrors(derived: derived), [:], "the defaults need no option")

        config.maxConcurrentRequests = "8"
        config.applySampling("temperature=0.7")
        config.recalibrateANE = true
        let errors = config.validationErrors(derived: derived)
        XCTAssertTrue(errors[.maxConcurrentRequests]?.contains("--max-concurrent-requests") == true)
        XCTAssertTrue(errors[.samplingTemperature]?.contains("--sampling-default") == true)
        XCTAssertTrue(errors[.recalibrateANE]?.contains("--recalibrate-ane") == true)
        XCTAssertEqual(SettingsPane.containing(.maxConcurrentRequests), .requests)
        for parameter in Config.samplingParameters {
            XCTAssertEqual(SettingsPane.containing(parameter.field), .requests)
        }
        XCTAssertEqual(SettingsPane.containing(.recalibrateANE), .memory)

        derived.build = SplashBuild(
            identity: .splash(version: "1.7.1"),
            serveFlags: ["--model", "--port", "--host", "--max-concurrent-requests", "--sampling-default", "--recalibrate-ane"]
        )
        XCTAssertEqual(config.validationErrors(derived: derived), [:])
    }

    func testConcurrentRequestsTakeTheRangeTheEngineStates() {
        func derived(_ version: String, help: String? = nil) -> SplashDerivedState {
            var state = SplashDerivedState()
            state.build = SplashBuild(
                identity: .splash(version: version),
                serveFlags: ["--model", "--port", "--host", "--max-concurrent-requests"],
                serveRanges: help.map(SplashBuild.parseServeRanges(fromHelp:)) ?? [:]
            )
            return state
        }
        var config = valid()
        let older = derived("1.8.2")
        for good in ["1", "4", "8", "+3", "03", "４", " 5 "] {
            config.maxConcurrentRequests = good
            XCTAssertNil(config.validationErrors(derived: older)[.maxConcurrentRequests], good)
            XCTAssertNil(config.validationErrors(derived: derived("1.9.0"))[.maxConcurrentRequests], good)
        }
        for bad in ["0", "9", "x", "2.5", "-1", "3_0", "1e0"] {
            config.maxConcurrentRequests = bad
            XCTAssertNotNil(config.validationErrors(derived: older)[.maxConcurrentRequests], bad)
        }
        for bad in ["0", "65", "x", "2.5", "-1", "6_5", "1e0"] {
            config.maxConcurrentRequests = bad
            XCTAssertNotNil(config.validationErrors(derived: derived("1.9.0"))[.maxConcurrentRequests], bad)
        }
        config.maxConcurrentRequests = "64"
        XCTAssertNil(config.validationErrors(derived: derived("1.9.0"))[.maxConcurrentRequests])
        XCTAssertEqual(
            config.validationErrors(derived: older)[.maxConcurrentRequests], "Use a whole number from 1 to 8.")
        XCTAssertNil(config.validationErrors()[.maxConcurrentRequests], "a release not known is left to Splash")

        // The limit the help states decides, whatever the release number says.
        let stated = "  --max-concurrent-requests REQUESTS\n                        requests the engine runs at once, 1 to 16; more\n"
        config.maxConcurrentRequests = "16"
        XCTAssertNil(config.validationErrors(derived: derived("1.8.2", help: stated))[.maxConcurrentRequests])
        config.maxConcurrentRequests = "17"
        XCTAssertNotNil(config.validationErrors(derived: derived("1.9.0", help: stated))[.maxConcurrentRequests])
    }

    func testTheRequestQueueTakesAutoFromSplash190() {
        func derived(_ version: String) -> SplashDerivedState {
            var state = SplashDerivedState()
            state.build = SplashBuild(
                identity: .splash(version: version), serveFlags: ["--model", "--port", "--host", "--queue-size"])
            return state
        }
        var config = valid()
        for good in ["auto", "AUTO", " Auto "] {
            config.queueSize = good
            XCTAssertNil(config.validationErrors(derived: derived("1.9.0"))[.queueSize], good)
            XCTAssertNil(config.validationErrors()[.queueSize], "a release not known is left to Splash: \(good)")
            XCTAssertTrue(
                config.validationErrors(derived: derived("1.8.2"))[.queueSize]?.contains("Splash 1.9.0") == true, good)
        }
        for number in ["1", "32", "+3"] {
            config.queueSize = number
            XCTAssertNil(config.validationErrors(derived: derived("1.8.2"))[.queueSize], number)
            XCTAssertNil(config.validationErrors(derived: derived("1.9.0"))[.queueSize], number)
        }
        for bad in ["0", "-1", "x", "auto1", "1.5"] {
            config.queueSize = bad
            XCTAssertNotNil(config.validationErrors(derived: derived("1.9.0"))[.queueSize], bad)
        }
        config.queueSize = "x"
        XCTAssertEqual(
            config.validationErrors(derived: derived("1.9.0"))[.queueSize], "Use auto, or a whole number greater than 0.")
        XCTAssertEqual(
            config.validationErrors(derived: derived("1.8.2"))[.queueSize], "Use a whole number greater than 0.")
    }

    func testThePromptStepTimeTakesWholeMillisecondsWithinTheEnginesRange() {
        func derived(_ version: String, flags: [String] = ["--model", "--port", "--host", "--decode-gap"],
                     help: String? = nil) -> SplashDerivedState {
            var state = SplashDerivedState()
            state.build = SplashBuild(
                identity: .splash(version: version), serveFlags: Set(flags),
                serveRanges: help.map(SplashBuild.parseServeRanges(fromHelp:)) ?? [:])
            return state
        }
        var config = valid()
        XCTAssertEqual(SettingsPane.containing(.decodeGap), .requests)
        for good in ["1", "500", "30000", "+5", "05", "１０", " 250 ", "1_0"] {
            config.decodeGap = good
            XCTAssertNil(config.validationErrors()[.decodeGap], good)
        }
        for bad in ["0", "30001", "-1", "x", "0.5", "1e3", "1__0"] {
            config.decodeGap = bad
            XCTAssertNotNil(config.validationErrors()[.decodeGap], bad)
        }
        config.decodeGap = ""
        XCTAssertNil(config.validationErrors()[.decodeGap], "blank is the default")

        let stated = "  --decode-gap MS       the longest a prompt's prefill runs at once, in milliseconds from 1 to\n                        2000: their wait\n"
        config.decodeGap = "2001"
        XCTAssertNotNil(config.validationErrors(derived: derived("1.9.0", help: stated))[.decodeGap])
        config.decodeGap = "2000"
        XCTAssertNil(config.validationErrors(derived: derived("1.9.0", help: stated))[.decodeGap])

        config.decodeGap = "250"
        let before = derived("1.8.2", flags: ["--model", "--port", "--host"])
        XCTAssertTrue(config.validationErrors(derived: before)[.decodeGap]?.contains("--decode-gap") == true)
        XCTAssertNil(config.validationErrors(derived: derived("1.9.0"))[.decodeGap])
    }

    func testSamplingDefaultsFollowTheRangesSplashChecks() {
        var config = valid()
        let good = [
            "temperature=0", "temperature=2", "top_p=1", "top_p=0.01", "top_k=0", "top_k=-1", "top_k=40",
            "min_p=0", "min_p=1", "presence_penalty=-2", "frequency_penalty=2", "repetition_penalty=1.1",
            "temperature = 0.7, top_p=0.9", "temperature=",
            "temperature=1e0", "temperature=1E-1", "temperature=.5", "temperature=1.", "temperature=+1",
            "temperature=1_0e-1", "temperature=1e-400", "top_k=+5", "top_k=1_0", "top_k=-0", "top_k=-01",
            "top_k=99999999999999999999", "top_p=1.5e-45", "repetition_penalty=3.4e38", "temperature=１",
        ]
        for text in good {
            config = valid()
            config.applySampling(text)
            XCTAssertTrue(Config.samplingParameters.allSatisfy { config.validationErrors()[$0.field] == nil }, text)
        }
        let bad = [
            "temperature=abc", "temperature=-1", "temperature=2.1",
            "top_p=0", "top_p=2", "top_k=1.5", "min_p=1.5", "presence_penalty=3", "frequency_penalty=-2.5",
            "repetition_penalty=0", "temperature=nan", "temperature=inf", "temperature=0x1", "temperature=1__0",
            "temperature=_1", "temperature=1_", "temperature=1e", "temperature=e1", "temperature=.",
            "top_k=-2", "top_k=-99999999999999999999", "top_k=5.0", "top_k=1e1", "top_p=1e-45", "top_p=5e-324",
            "repetition_penalty=3.5e38", "repetition_penalty=1e-45", "temperature=1e999",
        ]
        for text in bad {
            config = valid()
            config.applySampling(text)
            XCTAssertFalse(Config.samplingParameters.allSatisfy { config.validationErrors()[$0.field] == nil }, text)
        }
        config = valid()
        config.applySampling("repetition_penalty=3.5e38")
        XCTAssertTrue(config.validationErrors()[.samplingRepetitionPenalty]?.contains("3.4028235e38") == true)
        config = valid()
        config.applySampling("top_k=-2")
        XCTAssertEqual(config.validationErrors()[.samplingTopK], "Use a whole number, -1 or more.")
    }

    func testBlankSamplingValuesAreNotPassed() {
        var config = valid()
        XCTAssertFalse(config.hasSamplingDefaults)
        XCTAssertEqual(config.samplingArguments, [])
        config.applySampling("top_k=40, temperature=0.7")
        XCTAssertTrue(config.hasSamplingDefaults)
        XCTAssertEqual(config.samplingArguments, ["temperature=0.7", "top_k=40"], "in Splash's order")
    }

    func testRecalibratingNeedsTheNeuralEngineOn() {
        var config = valid()
        config.recalibrateANE = true
        XCTAssertNil(config.validationErrors()[.recalibrateANE])
        config.disableANE = true
        XCTAssertNotNil(config.validationErrors()[.recalibrateANE])
    }

    func testAnEffortForEveryRequestNeedsABuildThatTakesIt() {
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.6.1"), serveFlags: ["--model", "--port", "--host", "--default-reasoning-effort"])
        var config = valid()
        config.reasoningEffort = .low
        XCTAssertEqual(config.validationErrors(derived: derived), [:], "an effort for requests that set none is old")

        config.reasoningScope = .everyRequest
        XCTAssertTrue(config.validationErrors(derived: derived)[.reasoningEffort]?.contains("--reasoning-effort") == true)
        XCTAssertEqual(SettingsPane.containing(.reasoningEffort), .requests)

        config.reasoningEffort = .modelDefault
        XCTAssertEqual(config.validationErrors(derived: derived), [:], "no effort, no option")

        derived.build = SplashBuild(identity: .splash(version: "1.7.0"), serveFlags: ["--model", "--port", "--host", "--reasoning-effort"])
        config.reasoningEffort = .low
        XCTAssertEqual(config.validationErrors(derived: derived), [:])
    }

    func testAChatTemplateMustBeAFileThatCanBeRead() throws {
        var config = valid()
        config.chatTemplatePath = "relative.jinja"
        XCTAssertNotNil(config.validationErrors()[.chatTemplatePath], "a relative path is not what the Choose button stores")
        XCTAssertEqual(SettingsPane.containing(.chatTemplatePath), .model)

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-template-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("chat.jinja")

        config.chatTemplatePath = file.path
        XCTAssertNotNil(SplashDerivedState.compute(for: config, inspecting: TestHost.stubInspection).chatTemplateIssue, "a file that is not there")
        try Data("{{ messages }}".utf8).write(to: file)
        XCTAssertNil(SplashDerivedState.compute(for: config, inspecting: TestHost.stubInspection).chatTemplateIssue)

        var derived = SplashDerivedState()
        derived.chatTemplateIssue = "Choose a readable chat template file."
        XCTAssertNotNil(config.validationErrors(derived: derived)[.chatTemplatePath])

        derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.6.1"), serveFlags: ["--model", "--port", "--host"])
        XCTAssertTrue(config.validationErrors(derived: derived)[.chatTemplatePath]?.contains("--chat-template-file") == true)
    }

    func testALoopAdapterMustBeAFolderAndNeedsASplashThatTakesIt() throws {
        var config = valid()
        config.huggingFaceModel = "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"
        config.loopAdapterPath = "relative/default_t3"
        XCTAssertNotNil(config.validationErrors()[.loopAdapterPath], "a relative path is not what the Choose button stores")
        XCTAssertEqual(SettingsPane.containing(.loopAdapterPath), .model)

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-adapter-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        config.loopAdapterPath = directory.path
        XCTAssertNotNil(SplashDerivedState.compute(for: config, inspecting: TestHost.stubInspection).loopAdapterIssue, "a folder that is not there")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCTAssertNotNil(SplashDerivedState.compute(for: config, inspecting: TestHost.stubInspection).loopAdapterIssue, "Splash refuses a folder without loop_adapter_mlx.json")
        try Data("{}".utf8).write(to: directory.appendingPathComponent(SplashOptionValues.loopAdapterManifest))
        XCTAssertEqual(
            SplashDerivedState.compute(for: config, inspecting: TestHost.stubInspection).loopAdapterIssue,
            "Choose a folder that holds loop_adapter_mlx.safetensors, such as default_t3.",
            "the engine stops a server whose adapter has no weights, after Splash's parser took the folder"
        )
        try Data().write(to: directory.appendingPathComponent(SplashOptionValues.loopAdapterWeights))
        XCTAssertNil(SplashDerivedState.compute(for: config, inspecting: TestHost.stubInspection).loopAdapterIssue)

        let file = directory.appendingPathComponent("adapter.safetensors")
        try Data().write(to: file)
        config.loopAdapterPath = file.path
        XCTAssertNotNil(SplashDerivedState.compute(for: config, inspecting: TestHost.stubInspection).loopAdapterIssue, "a file is not a folder")

        var derived = SplashDerivedState()
        derived.loopAdapterIssue = "Choose the folder of a loop adapter."
        XCTAssertNotNil(config.validationErrors(derived: derived)[.loopAdapterPath])

        config.loopAdapterPath = directory.path
        derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.7.6"), serveFlags: ["--model", "--port", "--host"])
        XCTAssertTrue(config.validationErrors(derived: derived)[.loopAdapterPath]?.contains("--loop-adapter") == true)
        derived.build = SplashBuild(identity: .splash(version: "1.7.7"), serveFlags: ["--model", "--port", "--host", "--loop-adapter"])
        XCTAssertNil(config.validationErrors(derived: derived)[.loopAdapterPath])
    }

    func testALoopAdapterNeedsAQwen4Model() {
        var config = valid()
        config.loopAdapterPath = "sliderforthewin/Looped-Qwen4-35B-A3B:mlx/default_t3"
        for model in ["unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M", "unsloth/Qwen3.8-Flash-Next-GGUF:UD-Q4_K_XL",
                      "unsloth/Qwen3.6-35B-A3B-GGUF:UD-Q4_K_M", "incoai/Ornith-1.5-122B-GGUF:UD-Q4_K_M",
                      "RecursiveSI/Flint-GGUF:Q8_0", "unsloth/Inkling-2-Mini-GGUF:UD-Q4_K_M", ""] {
            config.huggingFaceModel = model
            XCTAssertTrue(config.validationErrors()[.loopAdapterPath]?.contains("Qwen4-35B-A3B") == true, model)
        }
        for model in ["unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", "OpenUncensored/Qwen4-35B-A3B-Uncensored-GGUF:Q8_0",
                      "team/custom-finetune-GGUF:Q4_K_M"] {
            config.huggingFaceModel = model
            XCTAssertNil(config.validationErrors()[.loopAdapterPath], model)
        }
        // A renamed local GGUF whose family cannot be told from its name defers to Splash.
        var local = valid()
        local.modelSource = .local
        local.modelPath = "/models/model.gguf"
        local.loopAdapterPath = "sliderforthewin/Looped-Qwen4-35B-A3B:mlx/default_t3"
        XCTAssertNil(local.validationErrors()[.loopAdapterPath])
        // A local model known to be another family is still refused.
        var nonQwen4Derived = SplashDerivedState()
        nonQwen4Derived.localModelIdentity = "qwen4_exp"
        XCTAssertTrue(local.validationErrors(derived: nonQwen4Derived)[.loopAdapterPath]?.contains("Qwen4-35B-A3B") == true)

        config.huggingFaceModel = "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M"
        config.loopAdapterPath = ""
        XCTAssertNil(config.validationErrors()[.loopAdapterPath], "no adapter, nothing to refuse")
    }

    func testALoopAdapterOfARepositoryNeedsSplash178() {
        for text in ["sliderforthewin/Looped-Qwen4-35B-A3B:mlx/default_t2", "owner/repo:folder", "owner/repo:/mlx/",
                     " owner/repo:mlx/default_t2 "] {
            XCTAssertTrue(SplashOptionValues.isHubLoopAdapter(text), text)
        }
        for text in ["", "owner/repo", "owner/repo:", "owner/repo:/", "owner/repo:../x", "owner/repo:mlx/..",
                     "owner/repo:mlx//default_t2/", "owner/repo:./mlx/default_t2", "owner/repo:mlx/.",
                     "owner/repo:mlx/a*b", "owner/repo:mlx/a?b", "owner/repo:mlx/[a]",
                     "owner/repo:mlx\\default_t2", "owner/repo:mlx/\u{0007}a",
                     "repo:folder", "a/b/c:folder", "/tmp/a:b"] {
            XCTAssertFalse(SplashOptionValues.isHubLoopAdapter(text), text)
        }

        var config = valid()
        config.huggingFaceModel = "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"
        config.loopAdapterPath = "owner/repo"
        XCTAssertNotNil(config.validationErrors()[.loopAdapterPath], "a repository without its folder")

        config.loopAdapterPath = "sliderforthewin/Looped-Qwen4-35B-A3B:mlx/default_t2"
        XCTAssertNil(config.validationErrors()[.loopAdapterPath], "an engine not inspected")
        XCTAssertNil(SplashDerivedState.compute(for: config, inspecting: TestHost.stubInspection).loopAdapterIssue, "there is no folder to read")
        var derived = SplashDerivedState()
        let flags: Set<String> = ["--model", "--port", "--host"]
        derived.build = SplashBuild(identity: .splash(version: "1.7.6"), serveFlags: flags)
        XCTAssertTrue(config.validationErrors(derived: derived)[.loopAdapterPath]?.contains("--loop-adapter") == true)
        derived.build = SplashBuild(identity: .splash(version: "1.7.7"), serveFlags: flags.union(["--loop-adapter"]))
        XCTAssertTrue(config.validationErrors(derived: derived)[.loopAdapterPath]?.contains("folder only") == true)
        derived.build = SplashBuild(identity: .splash(version: "1.7.8"), serveFlags: flags.union(["--loop-adapter", "--strict-thinking"]))
        XCTAssertNil(config.validationErrors(derived: derived)[.loopAdapterPath])
    }

    func testWhatIsNotDownloadedRefusesApplyWhileWorkingOffline() {
        var config = valid()
        config.huggingFaceModel = "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"
        config.draftModel = "RadixArk/Qwen4-35B-A3B-Dflash2"
        config.loopAdapterPath = "sliderforthewin/Looped-Qwen4-35B-A3B:mlx/default_t3"
        var derived = SplashDerivedState()
        for field in [.huggingFaceModel, .draftModel, .loopAdapterPath] as [ServerConfiguration.Config.Field] {
            derived.offlineIssues[field] = SplashDerivedState.offlineMessage(for: field)
        }

        XCTAssertTrue(config.validationErrors(derived: derived).isEmpty, "online, the engine downloads them")
        config.offline = true
        let errors = config.validationErrors(derived: derived)
        XCTAssertEqual(errors[.huggingFaceModel], "Work offline is on, and this model is not downloaded. Turn Work offline off for one start.")
        XCTAssertTrue(errors[.draftModel]?.contains("this draft") == true)
        XCTAssertTrue(errors[.loopAdapterPath]?.contains("choose the adapter's folder") == true)
        XCTAssertEqual(
            derived.offlineSummary,
            "Work offline is on, and the model, draft and loop adapter are not downloaded. Turn Work offline off for one start."
        )

        // Stale offline issues for fields the draft no longer uses do not linger.
        var cleared = config
        cleared.draftModel = ""
        cleared.loopAdapterPath = ""
        XCTAssertEqual(Set(cleared.validationErrors(derived: derived).keys), [.huggingFaceModel])
        XCTAssertEqual(
            derived.offlineSummary(for: cleared),
            "Work offline is on, and the model is not downloaded. Turn Work offline off for one start."
        )
        cleared.modelSource = .local
        cleared.modelPath = "/models/Qwen4-35B-A3B.gguf"
        XCTAssertTrue(cleared.validationErrors(derived: derived).isEmpty)
        XCTAssertNil(derived.offlineSummary(for: cleared))

        derived.offlineIssues = [.huggingFaceModel: "x"]
        XCTAssertEqual(
            derived.offlineSummary,
            "Work offline is on, and the model is not downloaded. Turn Work offline off for one start."
        )
        XCTAssertNil(SplashDerivedState().offlineSummary)
        XCTAssertTrue(config.validationErrors(derived: SplashDerivedState()).isEmpty, "all downloaded")
    }

    func testTheOfflineIssuesAreReadFromTheCache() throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("hub-\(UUID().uuidString)")
        let splashData = FileManager.default.temporaryDirectory.appendingPathComponent("splash-data-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: cache)
            try? FileManager.default.removeItem(at: splashData)
        }
        func place(_ repository: String, commit: String, files: [String], ref: String? = nil) throws {
            let root = cache.appendingPathComponent("models--\(repository.replacingOccurrences(of: "/", with: "--"))")
            for name in files {
                let file = root.appendingPathComponent("snapshots/\(commit)/\(name)")
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: file)
            }
            if let ref {
                let refFile = root.appendingPathComponent("refs/\(ref)")
                try FileManager.default.createDirectory(at: refFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(commit.utf8).write(to: refFile)
            }
        }
        let commit = "0123456789abcdef0123456789abcdef01234567"
        var config = valid()
        config.huggingFaceModel = "o/m-GGUF:Q4"
        config.draftModel = "o/draft"
        config.loopAdapterPath = "o/r:mlx/default_t3"
        config.modelCacheDirectory = cache.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)"
        config.offline = true
        XCTAssertEqual(Set(SplashDerivedState.offlineIssues(for: config, build: readBuild).keys),
                       [.huggingFaceModel, .draftModel, .loopAdapterPath], "nothing cached")

        // Two of three parts is not the model, and default branch needs refs/main.
        try place("o/m-GGUF", commit: commit, files: ["Q4/m-Q4-00001-of-00003.gguf", "Q4/m-Q4-00002-of-00003.gguf"], ref: "main")
        XCTAssertNotNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.huggingFaceModel])
        try place("o/m-GGUF", commit: commit, files: ["Q4/m-Q4-00003-of-00003.gguf"])
        XCTAssertNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.huggingFaceModel])

        try place("o/draft", commit: commit, files: ["config.json"], ref: "main")
        XCTAssertNotNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.draftModel], "no weights")
        try place("o/draft", commit: commit, files: ["model.safetensors"])
        XCTAssertNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.draftModel])

        let adapter = ["mlx/default_t3/loop_adapter_mlx.json", "mlx/default_t3/loop_adapter_mlx.safetensors"]
        try place("o/r", commit: commit, files: adapter)
        XCTAssertNotNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.loopAdapterPath], "no commit recorded for the default branch")
        try place("o/r", commit: commit, files: adapter, ref: "main")
        XCTAssertTrue(SplashDerivedState.offlineIssues(for: config, build: readBuild).isEmpty)

        config.draftModel = ""
        XCTAssertNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.draftModel], "the engine's own draft is not known here")
        config.draftModel = "o/draft"

        config.offline = false
        try FileManager.default.removeItem(at: cache.appendingPathComponent("models--o--draft"))
        XCTAssertTrue(SplashDerivedState.offlineIssues(for: config, build: readBuild).isEmpty, "online")
        config.offline = true
        config.modelSource = .local
        config.modelPath = "/tmp/m.gguf"
        XCTAssertNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.huggingFaceModel], "a file on this Mac")
    }

    func testOfflineChecksHonorLocalCacheScopePinnedCommitsMLXWeightsAndShardedDrafts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hub-edge-\(UUID().uuidString)")
        let hubCache = root.appendingPathComponent("hub-cache")
        let envCache = root.appendingPathComponent("env-cache")
        let splashData = root.appendingPathComponent("splash-data")
        defer { try? FileManager.default.removeItem(at: root) }

        func write(_ cache: URL, repo: String, commit: String, file: String, data: Data = Data(), ref: String? = nil) throws {
            let repoDir = cache.appendingPathComponent("models--\(repo.replacingOccurrences(of: "/", with: "--"))")
            let target = repoDir.appendingPathComponent("snapshots/\(commit)/\(file)")
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
            if let ref {
                let refFile = repoDir.appendingPathComponent("refs/\(ref)")
                try FileManager.default.createDirectory(at: refFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(commit.utf8).write(to: refFile)
            }
        }

        let commitA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let commitB = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

        // 1. MLX model needs config, tokenizer, and every required shard; named revisions require refs/<rev>.
        let mlxIndex = Data(#"{"weight_map":{"model.embed.weight":"model-00001-of-00002.safetensors","vision_tower.patch":"model-00002-of-00002.safetensors"}}"#.utf8)
        try write(hubCache, repo: "o/mlx", commit: commitA, file: "config.json", ref: "main")
        var config = valid()
        config.huggingFaceModel = "o/mlx"
        config.modelCacheDirectory = hubCache.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)"
        config.offline = true
        XCTAssertNotNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.huggingFaceModel], "config.json alone is incomplete")

        // A lone shard without index or tokenizer is still incomplete.
        try write(hubCache, repo: "o/mlx", commit: commitA, file: "model-00001-of-00002.safetensors")
        XCTAssertNotNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.huggingFaceModel], "partial MLX download without index/tokenizer")

        try write(hubCache, repo: "o/mlx", commit: commitA, file: "model.safetensors.index.json", data: mlxIndex)
        try write(hubCache, repo: "o/mlx", commit: commitA, file: "tokenizer-compat/tokenizer.json")
        try write(hubCache, repo: "o/mlx", commit: commitA, file: "tokenizer-compat/tokenizer_config.json")
        XCTAssertNotNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.huggingFaceModel], "missing vision shard when not text-only")

        config.languageOnly = true
        XCTAssertNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.huggingFaceModel], "text-only skips vision-only shard")
        config.languageOnly = false

        try write(hubCache, repo: "o/mlx", commit: commitA, file: "model-00002-of-00002.safetensors")
        XCTAssertNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.huggingFaceModel])

        // Named revision cannot be satisfied by an unrelated snapshot or refs/main.
        config.revision = "v2"
        XCTAssertNotNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.huggingFaceModel], "uncached named revision v2")
        try write(hubCache, repo: "o/mlx", commit: commitA, file: "config.json", ref: "v2")
        XCTAssertNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.huggingFaceModel], "refs/v2 resolves to cached snapshot")

        config.revision = commitB
        XCTAssertNotNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.huggingFaceModel], "pinned commit B is not cached")
        config.revision = commitA
        XCTAssertNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.huggingFaceModel])

        // 2. Single root GGUF without :VARIANT is accepted offline.
        try write(hubCache, repo: "o/single-gguf", commit: commitA, file: "model-Q4.gguf")
        var singleGGUF = valid()
        singleGGUF.huggingFaceModel = "o/single-gguf"
        singleGGUF.revision = commitA
        singleGGUF.modelCacheDirectory = hubCache.path
        singleGGUF.environment = "SPLASH_DATA_DIR=\(splashData.path)"
        singleGGUF.offline = true
        XCTAssertNil(SplashDerivedState.offlineIssues(for: singleGGUF, build: readBuild)[.huggingFaceModel])

        // 3. Sharded draft requires every shard in model.safetensors.index.json and honors refs/pinned draftRevision.
        let index = Data(#"{"weight_map":{"a":"model-00001-of-00002.safetensors","b":"model-00002-of-00002.safetensors"}}"#.utf8)
        try write(hubCache, repo: "o/sharded-draft", commit: commitA, file: "config.json", ref: "main")
        try write(hubCache, repo: "o/sharded-draft", commit: commitA, file: "model.safetensors.index.json", data: index)
        try write(hubCache, repo: "o/sharded-draft", commit: commitA, file: "model-00001-of-00002.safetensors")
        config.draftModel = "o/sharded-draft"
        XCTAssertNotNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.draftModel], "missing shard 2")
        try write(hubCache, repo: "o/sharded-draft", commit: commitA, file: "model-00002-of-00002.safetensors")
        XCTAssertNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.draftModel])
        config.draftRevision = "v2"
        XCTAssertNotNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.draftModel], "uncached named draft revision v2")
        config.draftRevision = commitB
        XCTAssertNotNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.draftModel], "pinned draft commit B is not cached")
        config.draftRevision = commitA
        XCTAssertNil(SplashDerivedState.offlineIssues(for: config, build: readBuild)[.draftModel])

        // 4. Local model ignores modelCacheDirectory and resolves a Hub loop adapter from environment/default cache.
        try write(hubCache, repo: "o/adapter", commit: commitA, file: "mlx/default_t3/loop_adapter_mlx.json", ref: "main")
        try write(hubCache, repo: "o/adapter", commit: commitA, file: "mlx/default_t3/loop_adapter_mlx.safetensors", ref: "main")
        var local = valid()
        local.modelSource = .local
        local.modelPath = "/models/Qwen4-35B-A3B.gguf"
        local.modelCacheDirectory = hubCache.path
        local.environment = "HF_HUB_CACHE=\(envCache.path)"
        local.loopAdapterPath = "o/adapter:mlx/default_t3"
        local.offline = true
        XCTAssertNotNil(
            SplashDerivedState.offlineIssues(for: local, build: readBuild)[.loopAdapterPath],
            "local models do not pass modelCacheDirectory to Splash, so env cache governs"
        )
        try write(envCache, repo: "o/adapter", commit: commitA, file: "mlx/default_t3/loop_adapter_mlx.json", ref: "main")
        try write(envCache, repo: "o/adapter", commit: commitA, file: "mlx/default_t3/loop_adapter_mlx.safetensors", ref: "main")
        XCTAssertNil(SplashDerivedState.offlineIssues(for: local, build: readBuild)[.loopAdapterPath])
    }

    func testInstalledSplashAssemblySatisfiesOfflineChecksWhenDownloadLocationChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("splash-installed-\(UUID().uuidString)")
        let oldCache = root.appendingPathComponent("old-cache")
        let emptyCache = root.appendingPathComponent("empty-cache")
        let splashData = root.appendingPathComponent("splash-data")
        defer { try? FileManager.default.removeItem(at: root) }

        try FileManager.default.createDirectory(at: emptyCache, withIntermediateDirectories: true)

        // Place source files in the previous cache (including a Hub-style symlink to a blob).
        let blobs = oldCache.appendingPathComponent("models--o--qwen4-GGUF/blobs")
        let snap = oldCache.appendingPathComponent("models--o--qwen4-GGUF/snapshots/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: snap, withIntermediateDirectories: true)
        let blobFile = blobs.appendingPathComponent("blob123")
        let payload = Data("gguf-bytes".utf8)
        try payload.write(to: blobFile)
        let snapFile = snap.appendingPathComponent("model-Q4.gguf")
        try FileManager.default.createSymbolicLink(atPath: snapFile.path, withDestinationPath: "../../blobs/blob123")

        // Build a verified Splash assembly under SPLASH_DATA_DIR/models for model + explicit draft.
        let modelsDir = splashData.appendingPathComponent("models")
        let linkPath = try XCTUnwrap(SplashInstallation.selectionLink(
            modelsDirectory: modelsDir.path,
            model: "o/qwen4-GGUF:Q4",
            draftModel: "o/draft"
        ))
        let assembly = modelsDir.appendingPathComponent(".resolved/assembly1")
        try FileManager.default.createDirectory(at: assembly.appendingPathComponent("target"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: assembly.appendingPathComponent("target/model-Q4.gguf").path,
            withDestinationPath: snapFile.path
        )
        var recorded = stat()
        XCTAssertEqual(stat(assembly.appendingPathComponent("target/model-Q4.gguf").path, &recorded), 0)
        let manifest: [String: Any] = [
            "version": 1,
            "model": "o/qwen4-GGUF:Q4",
            "family": "Qwen4-35B-A3B",
            "target_format": "gguf",
            "vision_format": "none",
            "metadata": String(repeating: "a", count: 64),
            "sources": [
                "target": ["repo": "o/qwen4-GGUF", "revision": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"],
                "draft": ["repo": "o/draft", "revision": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"],
            ],
            "files": [
                "target/model-Q4.gguf": [
                    "path": snapFile.path,
                    "bytes": payload.count,
                    "mtime_ns": Int64(recorded.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(recorded.st_mtimespec.tv_nsec),
                    "ctime_ns": Int64(recorded.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(recorded.st_ctimespec.tv_nsec),
                    "digest": String(repeating: "b", count: 40),
                ],
            ],
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: assembly.appendingPathComponent("model.json"))
        let linkURL = URL(fileURLWithPath: linkPath)
        try FileManager.default.createDirectory(at: linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: assembly.path)

        var config = valid()
        config.huggingFaceModel = "o/qwen4-GGUF:Q4"
        config.draftModel = "o/draft"
        config.loopAdapterPath = "o/adapter:mlx/default_t3"
        config.modelCacheDirectory = emptyCache.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)"
        config.offline = true

        let issues = SplashDerivedState.offlineIssues(for: config, build: readBuild)
        XCTAssertNil(issues[.huggingFaceModel], "installed assembly works offline despite empty HF_HUB_CACHE")
        XCTAssertNil(issues[.draftModel], "installed assembly includes its draft")
        XCTAssertNotNil(issues[.loopAdapterPath], "Hub loop adapter still resolves from active HF_HUB_CACHE")

        // Removing the underlying blob invalidates the assembly.
        try FileManager.default.removeItem(at: blobFile)
        let brokenIssues = SplashDerivedState.offlineIssues(for: config, build: readBuild)
        XCTAssertNotNil(brokenIssues[.huggingFaceModel])
        XCTAssertNotNil(brokenIssues[.draftModel])
    }

    /// Splash 1.8.1 starts offline from the model as installed when the start
    /// brings a local draft or a LoRA adapter, whatever the Hub cache holds.
    func testAnInstalledBaseServesALocalDraftOrALoRAOfflineFromSplash181() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("splash-base-\(UUID().uuidString)")
        let emptyCache = root.appendingPathComponent("empty-cache")
        let splashData = root.appendingPathComponent("splash-data")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: emptyCache, withIntermediateDirectories: true)

        // The installation of the model alone: no draft in its selection.
        let source = root.appendingPathComponent("blobs/blob123")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        let payload = Data("gguf-bytes".utf8)
        try payload.write(to: source)
        let modelsDir = splashData.appendingPathComponent("models")
        let assembly = modelsDir.appendingPathComponent(".resolved/assembly1")
        try FileManager.default.createDirectory(at: assembly.appendingPathComponent("target"), withIntermediateDirectories: true)
        let linked = assembly.appendingPathComponent("target/model-Q4.gguf")
        try FileManager.default.createSymbolicLink(atPath: linked.path, withDestinationPath: source.path)
        var recorded = stat()
        XCTAssertEqual(stat(linked.path, &recorded), 0)
        let manifest: [String: Any] = [
            "version": 1, "model": "o/qwen4-GGUF:Q4", "family": "Qwen4-35B-A3B",
            "target_format": "gguf", "vision_format": "none", "metadata": String(repeating: "a", count: 64),
            "sources": [
                "target": ["repo": "o/qwen4-GGUF", "revision": String(repeating: "a", count: 40)],
                "draft": ["repo": "o/draft", "revision": String(repeating: "b", count: 40)],
            ],
            "files": [
                "target/model-Q4.gguf": [
                    "path": source.path, "bytes": payload.count,
                    "mtime_ns": Int64(recorded.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(recorded.st_mtimespec.tv_nsec),
                    "ctime_ns": Int64(recorded.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(recorded.st_ctimespec.tv_nsec),
                    "digest": String(repeating: "b", count: 40),
                ],
            ],
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: assembly.appendingPathComponent("model.json"))
        func install(languageOnly: Bool) throws {
            let link = URL(fileURLWithPath: try XCTUnwrap(SplashInstallation.selectionLink(
                modelsDirectory: modelsDir.path, model: "o/qwen4-GGUF:Q4", languageOnly: languageOnly
            )))
            try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: assembly.path)
        }
        try install(languageOnly: false)

        var config = valid()
        config.huggingFaceModel = "o/qwen4-GGUF:Q4"
        config.modelCacheDirectory = emptyCache.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)"
        config.offline = true
        let flags: Set<String> = ["--model", "--lora"]
        let release180 = SplashBuild(identity: .splash(version: "1.8.0"), serveFlags: flags)
        let release181 = SplashBuild(identity: .splash(version: "1.8.1"), serveFlags: flags)
        XCTAssertNil(SplashDerivedState.offlineIssues(for: config, build: release181)[.huggingFaceModel], "the model itself")

        // A local draft puts its path in the selection, which no installation has.
        let draft = root.appendingPathComponent("draft")
        config.draftModel = draft.path
        config.environment += "\nHF_HUB_CACHE=\(emptyCache.path)"
        let withDraft = { SplashDerivedState.offlineIssues(for: config, build: $0)[.huggingFaceModel] }
        XCTAssertNil(withDraft(release181), "1.8.1 serves the installed base")
        XCTAssertNotNil(withDraft(release180), "1.8.0 selects the draft too, which nothing installed")

        // The line under the Model field says as much.
        func status(_ build: SplashBuild) -> ModelStorageReport.Outcome {
            ModelStorageReport.assessOffline(
                model: config.huggingFaceModel, subject: .model, languageOnly: false,
                location: ModelCache.effectiveLocation(setting: emptyCache.path, environmentText: ""),
                revision: "", offlineChecksMatch: true,
                installedSelection: SplashInstallation.selection(for: config),
                installedBases: build.reusesInstalledBaseOffline ? SplashInstallation.installedBases(for: config) : []
            ).outcome
        }
        XCTAssertEqual(status(release181), .alreadyDownloaded)
        XCTAssertEqual(status(release180), .unknown)

        // A LoRA adapter is no part of the selection, in either release.
        config.draftModel = ""
        config.loraPath = root.appendingPathComponent("adapter").path
        XCTAssertNil(SplashDerivedState.offlineIssues(for: config, build: release181)[.huggingFaceModel])
        XCTAssertNil(SplashDerivedState.offlineIssues(for: config, build: release180)[.huggingFaceModel])

        // Text only starts from the text-only installation, then the full one.
        config.draftModel = draft.path
        config.languageOnly = true
        XCTAssertNil(withDraft(release181), "the full installation serves a text-only start")
        try FileManager.default.removeItem(at: URL(fileURLWithPath: try XCTUnwrap(SplashInstallation.selectionLink(
            modelsDirectory: modelsDir.path, model: "o/qwen4-GGUF:Q4"
        ))))
        XCTAssertNotNil(withDraft(release181), "no installation left")
        try install(languageOnly: true)
        XCTAssertNil(withDraft(release181), "the text-only one")
        config.languageOnly = false
        XCTAssertNotNil(withDraft(release181), "a start with vision needs the full one")

        // Splash leaves unchecked the files of a draft the start replaces and
        // of a vision tower a text-only start does not use.
        var withFiles = manifest
        var files = try XCTUnwrap(withFiles["files"] as? [String: Any])
        files["draft/d.safetensors"] = ["path": "/nowhere/d", "bytes": 1, "mtime_ns": 1, "ctime_ns": 1,
                                        "digest": String(repeating: "c", count: 40)]
        files["vision/v.safetensors"] = ["path": "/nowhere/v", "bytes": 1, "mtime_ns": 1, "ctime_ns": 1,
                                         "digest": String(repeating: "d", count: 40)]
        withFiles["files"] = files
        try JSONSerialization.data(withJSONObject: withFiles).write(to: assembly.appendingPathComponent("model.json"))
        try install(languageOnly: false)
        XCTAssertEqual(SplashInstallation.reusedBase(for: config, build: release181), .damaged, "a start with vision checks the tower")
        XCTAssertNil(withDraft(release181), "the model field says the installation is damaged")
        config.languageOnly = true
        XCTAssertNil(withDraft(release181), "a text-only start with its own draft checks neither")
        config.draftModel = ""
        XCTAssertEqual(SplashInstallation.reusedBase(for: config, build: release181), .damaged,
                       "the installed draft is checked where the start keeps it")
        XCTAssertNil(SplashDerivedState.offlineIssues(for: config, build: release181)[.huggingFaceModel])
    }

    func testOfflineRefusalsStaySilentForASplashWhoseRulesWereNotRead() {
        var config = valid()
        config.huggingFaceModel = "o/m-GGUF:Q4"
        config.draftModel = "o/draft"
        config.loopAdapterPath = "o/r:mlx/default_t3"
        config.modelCacheDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("empty-\(UUID())").path
        config.offline = true
        XCTAssertEqual(SplashDerivedState.offlineIssues(for: config, build: readBuild).count, 3, "nothing cached")

        let flags: Set<String> = ["--model", "--strict-thinking"]
        let release180 = SplashBuild(identity: .splash(version: "1.8.0"), serveFlags: flags)
        XCTAssertEqual(SplashDerivedState.offlineIssues(for: config, build: release180).count, 3, "1.8.0 was read too")
        let release181 = SplashBuild(identity: .splash(version: "1.8.1"), serveFlags: flags)
        XCTAssertEqual(SplashDerivedState.offlineIssues(for: config, build: release181).count, 3, "and 1.8.1")
        let release182 = SplashBuild(identity: .splash(version: "1.8.2"), serveFlags: flags)
        XCTAssertEqual(SplashDerivedState.offlineIssues(for: config, build: release182).count, 3, "and 1.8.2")
        for build in [
            SplashBuild(identity: .splash(version: "1.7.9"), serveFlags: flags),
            SplashBuild(identity: .splash(version: "1.8.3"), serveFlags: flags),
            SplashBuild(identity: .splash(version: "1.7.7"), serveFlags: flags),
            SplashBuild(identity: .splash(version: "1.7.8-42-g705ad7ac"), serveFlags: flags),
            SplashBuild(identity: .splash(version: "source checkout"), serveFlags: flags),
            SplashBuild(identity: .notSplash, serveFlags: []),
            .unknown,
        ] {
            XCTAssertTrue(
                SplashDerivedState.offlineIssues(for: config, build: build).isEmpty,
                "\(build.displayVersion ?? "unknown"): Splash decides"
            )
        }
    }

    func testMuseGlimmersFourBitKVCacheNeedsSplash191AndAMuseGlimmerModel() {
        var config = valid()
        config.huggingFaceModel = "meta-models/Muse-Glimmer-1.5-30B-GGUF:INT4-Q4_K"
        config.kvFormat = .q4gs32zpf16
        XCTAssertEqual(ServerConfiguration.KVFormat.q4gs32zpf16.title, "4-bit (INT4)")
        XCTAssertEqual(ServerConfiguration.KVFormat.q4gs32zpf16.argument, "q4_gs32_zpf16")
        XCTAssertNil(config.validationErrors()[.kvFormat], "an engine not inspected")

        let flags: Set<String> = ["--model", "--port", "--host", "--kv-format"]
        var derived = SplashDerivedState()
        // Before 1.9.1, with or without the list the help gives.
        derived.build = SplashBuild(identity: .splash(version: "1.9.0"), serveFlags: flags)
        XCTAssertTrue(config.validationErrors(derived: derived)[.kvFormat]?.contains("Splash 1.9.1") == true)
        derived.build = SplashBuild(
            identity: .splash(version: "1.9.0"), serveFlags: flags,
            serveChoices: ["--kv-format": ["int8", "bf16", "nvfp4"]]
        )
        XCTAssertNotNil(config.validationErrors(derived: derived)[.kvFormat], "1.8.0 and later list nvfp4 only")
        derived.build = SplashBuild(identity: .splash(version: "1.9.0-12-gabcdef0"), serveFlags: flags)
        XCTAssertNotNil(config.validationErrors(derived: derived)[.kvFormat], "a build before 1.9.1 may lack it")
        // From 1.9.1, by the release or by the help.
        derived.build = SplashBuild(identity: .splash(version: "1.9.1"), serveFlags: flags)
        XCTAssertNil(config.validationErrors(derived: derived)[.kvFormat])
        derived.build = SplashBuild(
            identity: .splash(version: "1.9.0-12-gabcdef0"), serveFlags: flags,
            serveChoices: ["--kv-format": ["int8", "bf16", "nvfp4", "q4_gs32_zpf16"]]
        )
        XCTAssertNil(config.validationErrors(derived: derived)[.kvFormat], "its help lists it")
        derived.build = SplashBuild(identity: .splash(version: "source checkout"), serveFlags: flags)
        XCTAssertNil(config.validationErrors(derived: derived)[.kvFormat], "a checkout is left to Splash")

        // Each family of the other kinds is refused, as is NVFP4 for Muse Glimmer.
        derived.build = SplashBuild(identity: .splash(version: "1.9.1"), serveFlags: flags)
        for model in ["unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M",
                      "unsloth/Inkling-2-Mini-GGUF:UD-Q4_K_M", "unsloth/Qwen3.8-Flash-Next-GGUF:Q8_0",
                      "prism-ml/Ternary-Bonsai-2.5-27B-GGUF:PQ2_0"] {
            config.huggingFaceModel = model
            XCTAssertTrue(
                config.validationErrors(derived: derived)[.kvFormat]?.contains("Muse Glimmer") == true,
                model
            )
        }
        config.huggingFaceModel = "team/custom-assistant-GGUF:Q4_K_M"
        XCTAssertNil(config.validationErrors(derived: derived)[.kvFormat], "a name Splash alone can place")
        config.huggingFaceModel = "unsloth/Muse-Glimmer-1.5-30B-GGUF:UD-Q4_K_XL"
        XCTAssertNil(config.validationErrors(derived: derived)[.kvFormat])
        config.kvFormat = .nvfp4
        XCTAssertTrue(config.validationErrors(derived: derived)[.kvFormat]?.contains("Qwen4-35B-A3B") == true)
    }

    func testTheExpertFileCacheNeedsSplash191() {
        XCTAssertEqual(ServerConfiguration.ExpertFileCache.standard.argument, nil)
        XCTAssertEqual(ServerConfiguration.ExpertFileCache.on.argument, "on")
        XCTAssertEqual(ServerConfiguration.ExpertFileCache.off.argument, "off")
        XCTAssertEqual(SettingsPane.containing(.expertFileCache), .memory)

        var config = valid()
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.9.0"), serveFlags: ["--model", "--port", "--host", "--expert-memory"])
        XCTAssertNil(config.validationErrors(derived: derived)[.expertFileCache], "left at the engine's default it asks for nothing")
        config.expertFileCache = .on
        XCTAssertTrue(config.validationErrors(derived: derived)[.expertFileCache]?.contains("--expert-file-cache") == true)
        config.expertFileCache = .off
        XCTAssertNotNil(config.validationErrors(derived: derived)[.expertFileCache], "off is a setting the engine must have")
        derived.build = SplashBuild(
            identity: .splash(version: "1.9.1"), serveFlags: ["--model", "--port", "--host", "--expert-file-cache"]
        )
        XCTAssertNil(config.validationErrors(derived: derived)[.expertFileCache])
        config.expertFileCache = .on
        XCTAssertNil(config.validationErrors(derived: derived)[.expertFileCache])
        XCTAssertNil(config.validationErrors()[.expertFileCache], "an engine not inspected")
    }

    func testAQuantizedDraftNeedsSplash191AndAMuseGlimmerModel() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-draft-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func folder(_ name: String, config text: String?) throws -> String {
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            if let text { try Data(text.utf8).write(to: url.appendingPathComponent("config.json")) }
            return url.path
        }
        let packed = try folder("int4", config: #"{"architectures": ["DFlash2DraftModel"], "quantization_config": {"quant_method": "fractional_q4", "bits": 4, "group_size": 256}}"#)
        let plain = try folder("bf16", config: #"{"architectures": ["DFlash2DraftModel"]}"#)
        let nulled = try folder("null", config: #"{"architectures": ["DFlash2DraftModel"], "quantization_config": null}"#)
        let explicitFormat = try folder("explicit", config: #"{"quantization_config": {"quant_method": "fractional_q4", "bits": 4.0, "group_size": 256, "format": "packed"}}"#)
        let otherKinds = try [
            #"{"quantization_config": {"quant_method": "fractional_q4", "bits": 4, "group_size": 128}}"#,
            #"{"quantization_config": {"quant_method": "fractional_q4", "bits": 8, "group_size": 256}}"#,
            #"{"quantization_config": {"quant_method": "fractional_q4", "bits": 4, "group_size": 256, "format": "loose"}}"#,
            #"{"quantization_config": {"quant_method": "nvfp4", "bits": 4, "group_size": 16}}"#,
            #"{"quantization_config": {"bits": 4, "group_size": 256}}"#,
            #"{"quantization_config": {"quant_method": "fractional_q4", "bits": "4", "group_size": 256}}"#,
            #"{"quantization_config": {}}"#,
            #"{"quantization_config": "int4"}"#,
        ].enumerated().map { try folder("other\($0.offset)", config: $0.element) }
        let unreadable = try folder("broken", config: "not json")
        let missing = try folder("none", config: nil)
        XCTAssertEqual(SplashDerivedState.draftQuantization(inFolder: packed), .packedINT4)
        XCTAssertEqual(SplashDerivedState.draftQuantization(inFolder: explicitFormat), .packedINT4, "4.0 bits and the packed format")
        for path in [plain, nulled, unreadable, missing] {
            XCTAssertEqual(SplashDerivedState.draftQuantization(inFolder: path), .none, path)
        }
        for path in otherKinds {
            XCTAssertEqual(SplashDerivedState.draftQuantization(inFolder: path), .other, path)
        }

        var config = valid()
        config.huggingFaceModel = "meta-models/Muse-Glimmer-1.5-30B-GGUF:INT4-Q4_K"
        config.draftModel = packed
        let flags: Set<String> = ["--model", "--port", "--host", "--draft-model"]
        func derived(_ version: String) -> SplashDerivedState {
            SplashDerivedState.compute(for: config) { _ in
                (SplashBuild(identity: .splash(version: version), serveFlags: flags), nil)
            }
        }
        XCTAssertEqual(derived("1.9.1").draftQuantization, .packedINT4, "the folder's configuration is read")
        config.draftModel = plain
        XCTAssertEqual(derived("1.9.1").draftQuantization, .none)
        config.draftModel = packed

        // An engine before 1.9.1 takes BF16 weights only.
        XCTAssertTrue(config.validationErrors(derived: derived("1.9.0"))[.draftModel]?.contains("Splash 1.9.1") == true)
        XCTAssertNotNil(config.validationErrors(derived: derived("1.9.0-12-gabcdef0"))[.draftModel], "a build before 1.9.1")
        XCTAssertNil(config.validationErrors(derived: derived("1.9.1"))[.draftModel])
        XCTAssertNil(config.validationErrors(derived: derived("source checkout"))[.draftModel], "a checkout is left to Splash")
        XCTAssertNil(config.validationErrors()[.draftModel], "an engine not inspected")
        config.draftModel = plain
        XCTAssertNil(config.validationErrors(derived: derived("1.9.0"))[.draftModel], "a BF16 draft is as it was")

        // Another quantization no release loads: 1.9.1 refuses it for any
        // model, an earlier engine tests the weights and decides itself.
        config.draftModel = otherKinds[3]
        XCTAssertTrue(config.validationErrors(derived: derived("1.9.1"))[.draftModel]?.contains("another quantization") == true)
        XCTAssertNil(config.validationErrors(derived: derived("1.9.1-3-gabcdef0"))[.draftModel], "a build between releases")
        XCTAssertTrue(
            config.validationErrors(derived: derived("1.9.2"))[.draftModel]?.contains("another quantization") == true,
            "components.py checks a draft's quantization as 1.9.1 does")
        XCTAssertNil(config.validationErrors(derived: derived("1.9.4"))[.draftModel], "a release not read may take more")
        XCTAssertNil(config.validationErrors(derived: derived("1.9.0"))[.draftModel], "an earlier engine decides")
        XCTAssertNil(config.validationErrors(derived: derived("source checkout"))[.draftModel], "a checkout is left to Splash")
        XCTAssertNil(config.validationErrors()[.draftModel], "an engine not inspected")

        // Only Muse Glimmer loads one.
        config.draftModel = packed
        for model in ["unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M", "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M",
                      "unsloth/Inkling-2-Mini-GGUF:UD-Q4_K_M"] {
            config.huggingFaceModel = model
            XCTAssertTrue(
                config.validationErrors(derived: derived("1.9.1"))[.draftModel]?.contains("Muse Glimmer") == true,
                model
            )
        }
        config.huggingFaceModel = "team/custom-assistant-GGUF:Q4_K_M"
        XCTAssertNil(config.validationErrors(derived: derived("1.9.1"))[.draftModel], "a name Splash alone can place")
        var left = derived("1.9.1")
        left.leavesModelIdentityToSplash = true
        config.huggingFaceModel = "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M"
        XCTAssertNil(config.validationErrors(derived: left)[.draftModel], "a local model's family is left to Splash")
    }

    func testACachedRepositoryDraftIsCheckedLikeADraftFolder() throws {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-hub-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cache) }
        let draft = "meta-models/Muse-Glimmer-1.5-30B-INT4-assistant"
        let commit = "0123456789abcdef0123456789abcdef01234567"
        func place(_ configuration: String, ref: Bool = false) throws {
            let root = cache.appendingPathComponent("models--\(draft.replacingOccurrences(of: "/", with: "--"))")
            let snapshot = root.appendingPathComponent("snapshots/\(commit)")
            try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
            try Data(configuration.utf8).write(to: snapshot.appendingPathComponent("config.json"))
            try Data().write(to: snapshot.appendingPathComponent("model.safetensors"))
            if ref {
                try FileManager.default.createDirectory(at: root.appendingPathComponent("refs"), withIntermediateDirectories: true)
                try Data(commit.utf8).write(to: root.appendingPathComponent("refs/main"))
            }
        }
        let packed = #"{"quantization_config": {"quant_method": "fractional_q4", "bits": 4, "group_size": 256}}"#
        var config = valid()
        config.environment = "HF_HUB_OFFLINE=0"
        config.huggingFaceModel = "meta-models/Muse-Glimmer-1.5-30B-GGUF:INT4-Q4_K"
        config.draftModel = draft
        config.draftRevision = commit
        config.modelCacheDirectory = cache.path
        let flags: Set<String> = ["--model", "--port", "--host", "--draft-model", "--draft-revision"]
        func derived(_ version: String) -> SplashDerivedState {
            SplashDerivedState.compute(for: config) { _ in
                (SplashBuild(identity: .splash(version: version), serveFlags: flags), nil)
            }
        }
        func error(_ version: String) -> String? { config.validationErrors(derived: derived(version))[.draftModel] }

        XCTAssertEqual(derived("1.9.1").draftQuantization, .none, "nothing cached at that commit")
        try place(packed)
        XCTAssertEqual(derived("1.9.1").draftQuantization, .packedINT4)
        XCTAssertNil(error("1.9.1"))
        XCTAssertTrue(error("1.9.0")?.contains("Splash 1.9.1") == true, "an engine before 1.9.1")
        config.huggingFaceModel = "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"
        XCTAssertTrue(error("1.9.1")?.contains("Muse Glimmer") == true, "another family")

        // Another quantization, as the folder's is.
        try place(#"{"quantization_config": {"quant_method": "nvfp4", "bits": 4, "group_size": 16}}"#)
        XCTAssertTrue(error("1.9.1")?.contains("another quantization") == true)
        XCTAssertTrue(error("1.9.2")?.contains("another quantization") == true, "Splash 1.9.2 reads a draft as 1.9.1 does")
        XCTAssertNil(error("1.9.4"), "a release not read may take more")

        // Without a pinned commit the start fetches the branch's latest, which
        // the cache may not hold; offline it starts from what the cache holds.
        try place(packed, ref: true)
        config.draftRevision = ""
        XCTAssertEqual(derived("1.9.1").draftQuantization, .none)
        XCTAssertNil(error("1.9.1"))
        config.offline = true
        XCTAssertEqual(derived("1.9.1").draftQuantization, .packedINT4)
        XCTAssertTrue(error("1.9.1")?.contains("Muse Glimmer") == true)

        // The variable starts Splash offline as the switch does.
        config.offline = false
        config.environment = "HF_HUB_OFFLINE=1"
        XCTAssertEqual(derived("1.9.1").draftQuantization, .packedINT4)
        XCTAssertTrue(error("1.9.1")?.contains("Muse Glimmer") == true)
        config.environment = "HF_HUB_OFFLINE=0"
        XCTAssertEqual(derived("1.9.1").draftQuantization, .none, "the settings beat what the app inherited")
    }

    /// Offline, Splash starts the draft the installation recorded, not what
    /// `refs/main` has moved to since.
    func testAnOfflineRepositoryDraftIsTheInstallationsOwnRevision() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-pin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appendingPathComponent("hub")
        let splashData = root.appendingPathComponent("splash-data")
        let draft = "meta-models/Muse-Glimmer-1.5-30B-INT4-assistant"
        let installed = "0123456789abcdef0123456789abcdef01234567"
        let newer = "89abcdef0123456789abcdef0123456789abcdef"
        let folder = cache.appendingPathComponent("models--meta-models--Muse-Glimmer-1.5-30B-INT4-assistant")
        for (commit, configuration) in [(installed, "{}"),
                                        (newer, #"{"quantization_config": {"quant_method": "fractional_q4", "bits": 4, "group_size": 256}}"#)] {
            let snapshot = folder.appendingPathComponent("snapshots/\(commit)")
            try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
            try Data(configuration.utf8).write(to: snapshot.appendingPathComponent("config.json"))
            try Data().write(to: snapshot.appendingPathComponent("model.safetensors"))
        }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("refs"), withIntermediateDirectories: true)
        try Data(newer.utf8).write(to: folder.appendingPathComponent("refs/main"))

        var config = valid()
        config.huggingFaceModel = "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"
        config.draftModel = draft
        config.modelCacheDirectory = cache.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)"
        config.offline = true
        @Sendable func build(_ version: String) -> (SplashBuild, String?) {
            (SplashBuild(identity: .splash(version: version), serveFlags: ["--model", "--port", "--host", "--draft-model"]), nil)
        }
        let withoutRecord = SplashDerivedState.compute(for: config) { _ in build("1.9.1") }
        XCTAssertEqual(withoutRecord.draftQuantization, .packedINT4, "no installation: the branch's commit")

        let modelsDir = splashData.appendingPathComponent("models")
        let link = try XCTUnwrap(SplashInstallation.selectionLink(
            modelsDirectory: modelsDir.path, model: config.huggingFaceModel, draftModel: draft
        ))
        let assembly = modelsDir.appendingPathComponent(".resolved/assembly1")
        try FileManager.default.createDirectory(at: assembly, withIntermediateDirectories: true)
        let record: [String: Any] = [
            "version": 1,
            "sources": ["draft": ["repo": draft, "revision": installed]],
        ]
        try JSONSerialization.data(withJSONObject: record).write(to: assembly.appendingPathComponent("model.json"))
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: link).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: assembly.path)

        let withRecord = SplashDerivedState.compute(for: config) { _ in build("1.9.1") }
        XCTAssertEqual(withRecord.draftQuantization, .none, "the installation's own commit")
        XCTAssertNil(config.validationErrors(derived: withRecord)[.draftModel])
    }

    /// A verified installation is started as it is: its own draft, whatever
    /// the configured cache has gained since it was made.
    func testAVerifiedInstallationKeepsItsOwnDraftWhenTheCacheChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-kept-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let splashData = root.appendingPathComponent("splash-data")
        let cache = root.appendingPathComponent("new-cache")
        let draft = "meta-models/Muse-Glimmer-1.5-30B-INT4-assistant"
        let newer = "89abcdef0123456789abcdef0123456789abcdef"
        let folder = cache.appendingPathComponent("models--meta-models--Muse-Glimmer-1.5-30B-INT4-assistant")
        let snapshot = folder.appendingPathComponent("snapshots/\(newer)")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data(#"{"quantization_config": {"quant_method": "fractional_q4", "bits": 4, "group_size": 256}}"#.utf8)
            .write(to: snapshot.appendingPathComponent("config.json"))
        try Data().write(to: snapshot.appendingPathComponent("model.safetensors"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("refs"), withIntermediateDirectories: true)
        try Data(newer.utf8).write(to: folder.appendingPathComponent("refs/main"))

        var config = valid()
        config.huggingFaceModel = "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"
        config.draftModel = draft
        config.modelCacheDirectory = cache.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)"
        config.offline = true
        @Sendable func build() -> (SplashBuild, String?) {
            (SplashBuild(identity: .splash(version: "1.9.1"), serveFlags: ["--model", "--port", "--host", "--draft-model"]), nil)
        }
        XCTAssertEqual(SplashDerivedState.compute(for: config) { _ in build() }.draftQuantization, .packedINT4,
                       "no installation: the cache's draft")

        // An installation made earlier, with a BF16 draft, in another cache.
        let kept = root.appendingPathComponent("old-files")
        try installAssembly(
            splashData: splashData, files: kept, id: "assembly1", model: config.huggingFaceModel, draft: draft, draftConfig: "{}"
        )

        let derived = SplashDerivedState.compute(for: config) { _ in build() }
        XCTAssertEqual(derived.draftQuantization, .none, "the installation's own draft")
        XCTAssertNil(config.validationErrors(derived: derived)[.draftModel])

        // Once its files are gone it no longer verifies, and the cache decides.
        try FileManager.default.removeItem(at: kept)
        XCTAssertEqual(SplashDerivedState.compute(for: config) { _ in build() }.draftQuantization, .packedINT4)
    }

    /// A verified assembly under `splashData/models`, linked as the selection of
    /// `model` with `draft` (and the text-only or full tower as `languageOnly`
    /// says), holding a target and a draft whose `config.json` is `draftConfig`.
    /// Its files are real ones under `files`, which the assembly records.
    private func installAssembly(
        splashData: URL, files kept: URL, id: String, model: String, languageOnly: Bool = false,
        draft: String, draftConfig: String, recordedDraft: String? = nil, family: String = "Qwen4-35B-A3B"
    ) throws {
        let modelsDir = splashData.appendingPathComponent("models")
        let link = try XCTUnwrap(SplashInstallation.selectionLink(
            modelsDirectory: modelsDir.path, model: model, languageOnly: languageOnly, draftModel: draft
        ))
        let assembly = modelsDir.appendingPathComponent(".resolved/\(id)")
        try FileManager.default.createDirectory(at: kept, withIntermediateDirectories: true)
        var files: [String: Any] = [:]
        for (name, text) in [("target/model-Q4.gguf", "gguf-bytes"), ("draft/config.json", draftConfig)] {
            let real = kept.appendingPathComponent("\(id)-" + name.replacingOccurrences(of: "/", with: "-"))
            try Data(text.utf8).write(to: real)
            let place = assembly.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: place.path, withDestinationPath: real.path)
            var recorded = stat()
            XCTAssertEqual(stat(place.path, &recorded), 0)
            files[name] = [
                "path": real.path,
                "bytes": text.utf8.count,
                "mtime_ns": Int64(recorded.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(recorded.st_mtimespec.tv_nsec),
                "ctime_ns": Int64(recorded.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(recorded.st_ctimespec.tv_nsec),
                "digest": Insecure.SHA1.hash(data: Data("blob \(text.utf8.count)\0\(text)".utf8))
                    .map { String(format: "%02x", $0) }.joined(),
            ]
        }
        let manifest: [String: Any] = [
            "version": 1,
            "model": model,
            "family": family,
            "target_format": "gguf",
            "vision_format": "none",
            "metadata": String(repeating: "a", count: 64),
            "sources": [
                "target": ["repo": "unsloth/Qwen4-35B-A3B-GGUF", "revision": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"],
                "draft": ["repo": recordedDraft ?? draft, "revision": "0123456789abcdef0123456789abcdef01234567"],
            ],
            "files": files,
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: assembly.appendingPathComponent("model.json"))
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: link).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: assembly.path)
    }

    /// A base of Mistral 5 Nano that Splash sets up again needs its family's
    /// draft, `tlwu/NemoChonk-Nano-95B-A7B-DFlash2`, in the Hub cache
    /// (`families.py`), as every family's own.
    func testARepairedMistral5NanoBaseNeedsItsFamilyDraft() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-mistral-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let splashData = root.appendingPathComponent("splash-data")
        let cache = root.appendingPathComponent("hub")
        let model = "unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF:UD-IQ2_XXS"
        let draft = "tlwu/NemoChonk-Nano-95B-A7B-DFlash2"
        try installAssembly(
            splashData: splashData, files: root.appendingPathComponent("files"), id: "base", model: model,
            draft: "", draftConfig: "{}", recordedDraft: draft, family: "NemoChonk-Nano-95B-A7B")
        let selection = SplashInstallation.Selection(
            splashPath: "", dataDirectory: splashData.path, model: model, revision: "", languageOnly: false,
            draftModel: "", draftRevision: "")
        let link = try XCTUnwrap(selection.linkPath())
        let base = SplashInstallation.ReusedBase.repairable(link, languageOnly: false, model: model)
        XCTAssertEqual(
            base.missingRepairDraft(for: selection, usesBase: true, records: .withTowerSources, in: cache.path), draft)
        let snapshot = cache.appendingPathComponent(
            "models--tlwu--NemoChonk-Nano-95B-A7B-DFlash2/snapshots/0123456789abcdef0123456789abcdef01234567")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: snapshot.appendingPathComponent("config.json"))
        try Data().write(to: snapshot.appendingPathComponent("model.safetensors"))
        XCTAssertNil(
            base.missingRepairDraft(for: selection, usesBase: true, records: .withTowerSources, in: cache.path),
            "the recorded commit of the draft is cached")
    }

    /// A start with a LoRA adapter serves the full installation as installed,
    /// with its draft, when it serves text only and only the full one exists.
    func testAnInstalledBaseKeepsItsOwnDraftForATextOnlyLoRAStart() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-lora-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let splashData = root.appendingPathComponent("splash-data")
        let cache = root.appendingPathComponent("hub")
        let draft = "meta-models/Muse-Glimmer-1.5-30B-INT4-assistant"
        let newer = "89abcdef0123456789abcdef0123456789abcdef"
        let folder = cache.appendingPathComponent("models--meta-models--Muse-Glimmer-1.5-30B-INT4-assistant")
        let snapshot = folder.appendingPathComponent("snapshots/\(newer)")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data(#"{"quantization_config": {"quant_method": "fractional_q4", "bits": 4, "group_size": 256}}"#.utf8)
            .write(to: snapshot.appendingPathComponent("config.json"))
        try Data().write(to: snapshot.appendingPathComponent("model.safetensors"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("refs"), withIntermediateDirectories: true)
        try Data(newer.utf8).write(to: folder.appendingPathComponent("refs/main"))
        let adapter = root.appendingPathComponent("adapter")
        try FileManager.default.createDirectory(at: adapter, withIntermediateDirectories: true)

        var config = valid()
        config.huggingFaceModel = "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"
        config.draftModel = draft
        config.languageOnly = true
        config.loraPath = adapter.path
        config.modelCacheDirectory = cache.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)"
        @Sendable func build(_ version: String) -> (SplashBuild, String?) {
            (SplashBuild(identity: .splash(version: version), serveFlags: ["--model", "--port", "--host", "--draft-model"]), nil)
        }
        let kept = root.appendingPathComponent("old-files")
        try installAssembly(
            splashData: splashData, files: kept, id: "full", model: config.huggingFaceModel, draft: draft, draftConfig: "{}"
        )
        for offline in [(true, ""), (false, "HF_HUB_OFFLINE=1")] {
            config.offline = offline.0
            config.environment = "SPLASH_DATA_DIR=\(splashData.path)\n\(offline.1)"
            let derived = SplashDerivedState.compute(for: config) { _ in build("1.9.1") }
            XCTAssertEqual(derived.draftQuantization, .none, "the full installation's own draft, offline \(offline)")
            XCTAssertNil(config.validationErrors(derived: derived)[.draftModel])
            // Before 1.8.1 the base is not reused, and the cache's draft is read.
            let older = SplashDerivedState.compute(for: config) { _ in build("1.8.0") }
            XCTAssertEqual(older.draftQuantization, .packedINT4, "an engine that reuses no base")
        }
    }

    func testTheEnvironmentVariableForOfflineIsAnInputOfTheDerivedRefresh() {
        var config = ServerConfiguration.Config()
        config.environment = "HF_HUB_OFFLINE=0"
        config.draftModel = "o/draft"
        config.draftRevision = ""
        let before = SettingsDerivedInputs(config)
        config.environment = "HF_HUB_OFFLINE=1"
        XCTAssertNotEqual(SettingsDerivedInputs(config), before, "it reads the cached draft instead of leaving it to Splash")
    }

    func testTheSwitchIsAnInputOfTheDerivedRefreshWhereTheVariableAlreadyWorksOffline() {
        var config = ServerConfiguration.Config()
        config.huggingFaceModel = "o/m-GGUF:Q4"
        config.environment = "HF_HUB_OFFLINE=1"
        let before = SettingsDerivedInputs(config)
        config.offline = true
        XCTAssertNotEqual(SettingsDerivedInputs(config), before, "the missing-model warning follows the switch")
    }

    /// Offline, Splash finds the one installation of a model whose ID differs
    /// from the request's only in capitalization, and refuses more than one.
    func testAnInstalledBaseIsFoundUnderAnotherCapitalizationOfTheModelID() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-case-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let splashData = root.appendingPathComponent("splash-data")
        let cache = root.appendingPathComponent("hub")
        let draft = "meta-models/Muse-Glimmer-1.5-30B-INT4-assistant"
        let newer = "89abcdef0123456789abcdef0123456789abcdef"
        let folder = cache.appendingPathComponent("models--meta-models--Muse-Glimmer-1.5-30B-INT4-assistant")
        let snapshot = folder.appendingPathComponent("snapshots/\(newer)")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data(#"{"quantization_config": {"quant_method": "fractional_q4", "bits": 4, "group_size": 256}}"#.utf8)
            .write(to: snapshot.appendingPathComponent("config.json"))
        try Data().write(to: snapshot.appendingPathComponent("model.safetensors"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("refs"), withIntermediateDirectories: true)
        try Data(newer.utf8).write(to: folder.appendingPathComponent("refs/main"))
        let adapter = root.appendingPathComponent("adapter")
        try FileManager.default.createDirectory(at: adapter, withIntermediateDirectories: true)

        var config = valid()
        config.huggingFaceModel = "Unsloth/Qwen4-35B-A3B-GGUF:Q4"
        config.draftModel = draft
        config.loraPath = adapter.path
        config.modelCacheDirectory = cache.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)"
        config.offline = true
        let build = SplashBuild(identity: .splash(version: "1.9.1"), serveFlags: ["--model", "--port", "--host", "--draft-model"])
        func derived() -> SplashDerivedState { SplashDerivedState.compute(for: config) { _ in (build, nil) } }
        let kept = root.appendingPathComponent("old-files")

        try installAssembly(
            splashData: splashData, files: kept, id: "one", model: "unsloth/Qwen4-35B-A3B-GGUF:Q4",
            draft: draft, draftConfig: "{}"
        )
        XCTAssertEqual(derived().draftQuantization, .none, "the one installation under another capitalization")
        XCTAssertNil(derived().offlineIssues[.huggingFaceModel], "and it serves the model offline")

        try installAssembly(
            splashData: splashData, files: kept, id: "two", model: "UNSLOTH/Qwen4-35B-A3B-GGUF:Q4",
            draft: draft, draftConfig: "{}"
        )
        XCTAssertEqual(derived().reusedBase, .ambiguous, "Splash refuses the start")
        XCTAssertTrue(config.validationErrors(derived: derived())[.huggingFaceModel]?.contains("capitalization") == true)
        XCTAssertNil(derived().offlineIssues[.huggingFaceModel], "the model field says it, not the summary")
        XCTAssertNil(derived().offlineSummary(for: config))
        // The variable starts Splash offline as the switch does.
        config.offline = false
        config.environment += "\nHF_HUB_OFFLINE=1"
        XCTAssertTrue(config.validationErrors(derived: derived())[.huggingFaceModel]?.contains("capitalization") == true)
        config.offline = true
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)"
        // Nothing the cache holds changes that: Splash looks for the base first.
        for name in ["config.json", "model.safetensors"] {
            let file = cache.appendingPathComponent("models--meta-models--Muse-Glimmer-1.5-30B-INT4-assistant/snapshots/\(newer)/\(name)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        }
        let model = cache.appendingPathComponent("models--Unsloth--Qwen4-35B-A3B-GGUF/snapshots/\(newer)/Q4")
        try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
        for part in 1...3 { try Data().write(to: model.appendingPathComponent("m-Q4-0000\(part)-of-00003.gguf")) }
        let refs = cache.appendingPathComponent("models--Unsloth--Qwen4-35B-A3B-GGUF/refs")
        try FileManager.default.createDirectory(at: refs, withIntermediateDirectories: true)
        try Data(newer.utf8).write(to: refs.appendingPathComponent("main"))
        config.languageOnly = true
        XCTAssertNil(derived().offlineIssues[.huggingFaceModel], "the cache now holds the model")
        XCTAssertTrue(config.validationErrors(derived: derived())[.huggingFaceModel]?.contains("capitalization") == true)

        config.languageOnly = false
        config.huggingFaceModel = "UNSLOTH/Qwen4-35B-A3B-GGUF:Q4"
        XCTAssertNotEqual(derived().reusedBase, .ambiguous, "the exact spelling needs no search")
        XCTAssertEqual(derived().draftQuantization, .none)

        // Only a start with a LoRA adapter or a local draft looks for a base.
        config.huggingFaceModel = "Unsloth/Qwen4-35B-A3B-GGUF:Q4"
        config.loraPath = ""
        XCTAssertEqual(derived().reusedBase, .missing)
    }

    /// Splash serves the first base it finds and fails verifying it; a damaged
    /// text-only installation is not stepped over for a full one, and either
    /// way of starting offline looks for the base.
    func testADamagedBaseIsNotSteppedOverAndEitherWayOfWorkingOfflineLooksForIt() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-damaged-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let splashData = root.appendingPathComponent("splash-data")
        let adapter = root.appendingPathComponent("adapter")
        try FileManager.default.createDirectory(at: adapter, withIntermediateDirectories: true)
        let draft = "meta-models/Muse-Glimmer-1.5-30B-INT4-assistant"
        let model = "unsloth/Qwen4-35B-A3B-GGUF:Q4"
        var config = valid()
        config.huggingFaceModel = model
        config.draftModel = draft
        config.languageOnly = true
        config.loraPath = adapter.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)\nHF_HUB_OFFLINE=1"
        let build = SplashBuild(identity: .splash(version: "1.9.1"), serveFlags: ["--model", "--port", "--host", "--draft-model"])
        func derived() -> SplashDerivedState { SplashDerivedState.compute(for: config) { _ in (build, nil) } }
        let kept = root.appendingPathComponent("old-files")
        try installAssembly(splashData: splashData, files: kept, id: "full", model: model, draft: draft, draftConfig: "{}")
        XCTAssertFalse(config.offline)
        XCTAssertEqual(derived().reusedBase, .verified(try XCTUnwrap(derived().reusedBase.link)), "the full one serves a text-only start")

        try installAssembly(
            splashData: splashData, files: kept, id: "text", model: model, languageOnly: true, draft: draft, draftConfig: "{}"
        )
        if case .verified = derived().reusedBase {} else { XCTFail("the text-only one is tried first") }
        try FileManager.default.removeItem(at: kept.appendingPathComponent("text-draft-config.json"))
        XCTAssertEqual(derived().reusedBase, .damaged, "the full one is not served in its place")
        let errors = config.validationErrors(derived: derived())
        XCTAssertTrue(errors[.huggingFaceModel]?.contains("missing or changed") == true, "by the variable alone")
        // Splash does not look in the cache for it, so the summary does not call the model not downloaded.
        config.offline = true
        XCTAssertTrue(derived().offlineIssues.isEmpty)
        XCTAssertNil(derived().offlineSummary(for: config))
        config.offline = false

        // A start that is not offline repairs it, and looks for no base.
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)\nHF_HUB_OFFLINE=0"
        XCTAssertEqual(derived().reusedBase, .missing)
        XCTAssertNil(config.validationErrors(derived: derived())[.huggingFaceModel])
    }

    /// From 1.9.2 Splash sets a damaged base up again, as it does one that is
    /// not installed, so the Hub cache decides and the start is not refused
    /// for the damage.
    func testADamagedBaseIsRepairedFromTheCacheFromSplash192() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-repairable-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let splashData = root.appendingPathComponent("splash-data")
        let adapter = root.appendingPathComponent("adapter")
        try FileManager.default.createDirectory(at: adapter, withIntermediateDirectories: true)
        let draft = "meta-models/Muse-Glimmer-1.5-30B-INT4-assistant"
        let model = "unsloth/Qwen4-35B-A3B-GGUF:Q4"
        var config = valid()
        config.huggingFaceModel = model
        config.draftModel = draft
        config.loraPath = adapter.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)\nHF_HUB_CACHE=\(root.appendingPathComponent("hub").path)\nHF_HUB_OFFLINE=1"
        @Sendable func build(_ version: String) -> SplashBuild {
            SplashBuild(identity: .splash(version: version), serveFlags: ["--model", "--port", "--host", "--draft-model"])
        }
        func derived(_ version: String) -> SplashDerivedState {
            SplashDerivedState.compute(for: config) { _ in (build(version), nil) }
        }
        let kept = root.appendingPathComponent("old-files")
        try installAssembly(splashData: splashData, files: kept, id: "full", model: model, draft: draft, draftConfig: "{}")
        try FileManager.default.removeItem(at: kept.appendingPathComponent("full-draft-config.json"))

        XCTAssertEqual(derived("1.9.1").reusedBase, .damaged)
        XCTAssertTrue(config.validationErrors(derived: derived("1.9.1"))[.huggingFaceModel]?.contains("missing or changed") == true)

        let link = try XCTUnwrap(derived("1.9.2").reusedBase.repairLink, "a file it takes is gone")
        XCTAssertEqual(derived("1.9.2").reusedBase, .repairable(link, languageOnly: false, model: model))
        XCTAssertNil(config.validationErrors(derived: derived("1.9.2"))[.huggingFaceModel], "Splash sets it up again")
        // The cache has nothing to set it up from.
        config.offline = true
        XCTAssertNotNil(derived("1.9.2").offlineIssues[.huggingFaceModel])
    }

    /// `cached.present` looks only for the files: one that is there and has
    /// changed is served and fails verifying, as before 1.9.2.
    func testAChangedFileOfABaseIsNotRepairedFromSplash192() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-changed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let splashData = root.appendingPathComponent("splash-data")
        let adapter = root.appendingPathComponent("adapter")
        try FileManager.default.createDirectory(at: adapter, withIntermediateDirectories: true)
        let draft = "meta-models/Muse-Glimmer-1.5-30B-INT4-assistant"
        let model = "unsloth/Qwen4-35B-A3B-GGUF:Q4"
        var config = valid()
        config.huggingFaceModel = model
        config.draftModel = draft
        config.loraPath = adapter.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)\nHF_HUB_CACHE=\(root.appendingPathComponent("hub").path)\nHF_HUB_OFFLINE=1"
        let build = SplashBuild(identity: .splash(version: "1.9.2"), serveFlags: ["--model", "--port", "--host", "--draft-model"])
        func derived() -> SplashDerivedState { SplashDerivedState.compute(for: config) { _ in (build, nil) } }
        let kept = root.appendingPathComponent("old-files")
        try installAssembly(splashData: splashData, files: kept, id: "full", model: model, draft: draft, draftConfig: "{}")
        try Data("{ \"changed\": true }".utf8).write(to: kept.appendingPathComponent("full-draft-config.json"))

        XCTAssertEqual(derived().reusedBase, .damaged, "the file is there, and Splash refuses it")
        XCTAssertTrue(config.validationErrors(derived: derived())[.huggingFaceModel]?.contains("missing or changed") == true)
    }

    /// A base Splash sets up again is looked for in the cache by its own
    /// recorded commits, as the selection of a start with a local draft is not
    /// the base's link.
    func testARepairedBaseIsLookedForInTheCacheByItsOwnLink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-repair-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let splashData = root.appendingPathComponent("splash-data")
        let cache = root.appendingPathComponent("hub")
        let adapter = root.appendingPathComponent("adapter")
        let draftFolder = root.appendingPathComponent("draft")
        for folder in [adapter, draftFolder] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let model = "unsloth/Qwen4-35B-A3B-GGUF:Q4"
        // The commit installAssembly records, with no ref naming it.
        let snapshot = cache.appendingPathComponent(
            "models--unsloth--Qwen4-35B-A3B-GGUF/snapshots/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data().write(to: snapshot.appendingPathComponent("Qwen4-35B-A3B-Q4.gguf"))

        var config = valid()
        config.huggingFaceModel = model
        config.draftModel = draftFolder.path
        config.languageOnly = true
        config.loraPath = adapter.path
        config.modelCacheDirectory = cache.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)\nHF_HUB_OFFLINE=1"
        let build = SplashBuild(identity: .splash(version: "1.9.2"), serveFlags: ["--model", "--port", "--host", "--draft-model"])
        func derived() -> SplashDerivedState { SplashDerivedState.compute(for: config) { _ in (build, nil) } }
        let kept = root.appendingPathComponent("old-files")
        // An intact base can use the local draft without its original draft.
        let original = "incoai/Qwen4-35B-A3B-DFlash2"
        try installAssembly(
            splashData: splashData, files: kept, id: "base", model: model, draft: "", draftConfig: "{}",
            recordedDraft: original)
        try FileManager.default.removeItem(at: kept.appendingPathComponent("base-draft-config.json"))
        config.offline = true
        XCTAssertNotNil(derived().reusedBase.link)
        XCTAssertTrue(derived().offlineIssues.isEmpty)
        try FileManager.default.removeItem(at: kept.appendingPathComponent("base-target-model-Q4.gguf"))

        let base = try XCTUnwrap(derived().reusedBase.repairLink, "a file of the target is gone")
        XCTAssertEqual(derived().reusedBase, .repairable(base, languageOnly: false, model: model), "the full installation serves a text-only start")
        XCTAssertNotEqual(base, SplashInstallation.selection(for: config)?.linkPath())
        XCTAssertFalse(
            ModelCache.holdsModel(
                model, revision: "", languageOnly: true, installationLink: SplashInstallation.selection(for: config)?.linkPath(),
                tableRule: build.sharedTableRule, records: build.assemblyRecords, in: cache.path),
            "the selection of the start names no commit")
        // The full installation is the one set up again, so the cache must hold
        // its vision projector, as a text-only start does not ask.
        func status() -> ModelStorageReport.Outcome {
            ModelStorageReport.assessOffline(
                model: model, subject: .model, languageOnly: true, location: .init(path: cache.path, source: .llmenubar),
                revision: "", offlineChecksMatch: true, installedSelection: SplashInstallation.selection(for: config),
                installedBases: SplashInstallation.installedBases(for: config), records: build.assemblyRecords
            ).outcome
        }
        XCTAssertNotNil(derived().offlineIssues[.huggingFaceModel], "no projector")
        XCTAssertEqual(
            derived().offlineSummary(for: config),
            "Work offline is on, and the model is not downloaded. Turn Work offline off for one start.")
        XCTAssertEqual(status(), .unknown, "the status line agrees")
        try ggufV3Header(architecture: "clip", tensorTypes: [30]).write(to: snapshot.appendingPathComponent("mmproj-BF16.gguf"))
        // Splash reinstalls the base with its own draft before it takes the local one.
        let missing = derived()
        XCTAssertTrue(config.validationErrors(derived: missing)[.huggingFaceModel]?.contains(original) == true)
        XCTAssertEqual(missing.offlineSummary(for: config), missing.offlineIssues[.huggingFaceModel])
        XCTAssertNil(missing.offlineIssues[.draftModel], "the local draft itself is available")
        XCTAssertEqual(status(), .unknown)
        let draftSnapshot = cache.appendingPathComponent(
            "models--incoai--Qwen4-35B-A3B-DFlash2/snapshots/0123456789abcdef0123456789abcdef01234567")
        try FileManager.default.createDirectory(at: draftSnapshot, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: draftSnapshot.appendingPathComponent("config.json"))
        XCTAssertNotNil(derived().offlineIssues[.huggingFaceModel], "an incomplete draft cannot repair the base")
        let weights = draftSnapshot.appendingPathComponent("model.safetensors")
        try Data().write(to: weights)
        XCTAssertNil(derived().offlineIssues[.huggingFaceModel], "the base's recorded commit is in the cache")
        XCTAssertEqual(status(), .alreadyDownloaded, "the status line agrees")

        // 1.9.2 can also rebuild Qwen4 with the former draft when the current one is incomplete.
        try FileManager.default.removeItem(at: weights)
        let former = cache.appendingPathComponent("models--RadixArk--Qwen4-35B-A3B-Dflash2")
        let commit = String(repeating: "b", count: 40)
        let fallback = former.appendingPathComponent("snapshots/\(commit)")
        try FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: former.appendingPathComponent("refs"), withIntermediateDirectories: true)
        try Data(commit.utf8).write(to: former.appendingPathComponent("refs/main"))
        try Data("{}".utf8).write(to: fallback.appendingPathComponent("config.json"))
        XCTAssertEqual(status(), .unknown)
        try Data().write(to: fallback.appendingPathComponent("model.safetensors"))
        XCTAssertTrue(derived().offlineIssues.isEmpty)
        XCTAssertEqual(status(), .alreadyDownloaded)
    }

    /// A start without a draft names none, so a base Splash sets up again gets
    /// the family's own from the cache, as one with a local draft does.
    func testARepairedBaseOfAStartWithoutADraftNeedsTheFamilyDraft() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-blankdraft-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let splashData = root.appendingPathComponent("splash-data")
        let cache = root.appendingPathComponent("hub")
        let adapter = root.appendingPathComponent("adapter")
        try FileManager.default.createDirectory(at: adapter, withIntermediateDirectories: true)
        let model = "unsloth/Qwen4-35B-A3B-GGUF:Q4"
        let snapshot = cache.appendingPathComponent(
            "models--unsloth--Qwen4-35B-A3B-GGUF/snapshots/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data().write(to: snapshot.appendingPathComponent("Qwen4-35B-A3B-Q4.gguf"))
        try ggufV3Header(architecture: "clip", tensorTypes: [30]).write(to: snapshot.appendingPathComponent("mmproj-BF16.gguf"))

        var config = valid()
        config.huggingFaceModel = model
        config.draftModel = ""
        config.loraPath = adapter.path
        config.modelCacheDirectory = cache.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)\nHF_HUB_OFFLINE=1"
        config.offline = true
        let build = SplashBuild(identity: .splash(version: "1.9.2"), serveFlags: ["--model", "--port", "--host", "--draft-model"])
        func derived() -> SplashDerivedState { SplashDerivedState.compute(for: config) { _ in (build, nil) } }
        func status() -> ModelStorageReport.Outcome {
            ModelStorageReport.assessOffline(
                model: model, subject: .model, languageOnly: false, location: .init(path: cache.path, source: .llmenubar),
                revision: "", offlineChecksMatch: true, installedSelection: SplashInstallation.selection(for: config),
                installedBases: SplashInstallation.installedBases(for: config), records: build.assemblyRecords
            ).outcome
        }
        let kept = root.appendingPathComponent("old-files")
        let original = "incoai/Qwen4-35B-A3B-DFlash2"
        try installAssembly(
            splashData: splashData, files: kept, id: "base", model: model, draft: "", draftConfig: "{}", recordedDraft: original)
        XCTAssertNotNil(derived().reusedBase.link, "an intact base needs no draft")
        XCTAssertTrue(derived().offlineIssues.isEmpty)

        try FileManager.default.removeItem(at: kept.appendingPathComponent("base-target-model-Q4.gguf"))
        _ = try XCTUnwrap(derived().reusedBase.repairLink)
        XCTAssertTrue(config.validationErrors(derived: derived())[.huggingFaceModel]?.contains(original) == true)
        XCTAssertEqual(status(), .unknown)
        // A revision of the family's draft is left to Splash.
        let selection = try XCTUnwrap(SplashInstallation.selection(for: config))
        let pinned = SplashInstallation.Selection(
            splashPath: selection.splashPath, dataDirectory: selection.dataDirectory, model: selection.model,
            revision: selection.revision, languageOnly: selection.languageOnly, draftModel: "",
            draftRevision: "0123456789abcdef0123456789abcdef01234567")
        XCTAssertEqual(
            derived().reusedBase.missingRepairDraft(
                for: selection, usesBase: true, records: build.assemblyRecords, in: cache.path), original)
        XCTAssertNil(derived().reusedBase.missingRepairDraft(
            for: pinned, usesBase: true, records: build.assemblyRecords, in: cache.path))

        let draftSnapshot = cache.appendingPathComponent(
            "models--incoai--Qwen4-35B-A3B-DFlash2/snapshots/0123456789abcdef0123456789abcdef01234567")
        try FileManager.default.createDirectory(at: draftSnapshot, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: draftSnapshot.appendingPathComponent("config.json"))
        try Data().write(to: draftSnapshot.appendingPathComponent("model.safetensors"))
        XCTAssertTrue(derived().offlineIssues.isEmpty, "the recorded draft is in the cache")
        XCTAssertEqual(status(), .alreadyDownloaded)
    }

    /// A start with neither a LoRA adapter nor a draft is served from its own
    /// installation, which Splash sets up again, with the family's draft, when
    /// it no longer verifies.
    func testADamagedInstallationOfAStartWithoutAnAdapterNeedsTheFamilyDraft() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-ownrepair-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let splashData = root.appendingPathComponent("splash-data")
        let cache = root.appendingPathComponent("hub")
        let model = "unsloth/Qwen4-35B-A3B-GGUF:Q4"
        let snapshot = cache.appendingPathComponent(
            "models--unsloth--Qwen4-35B-A3B-GGUF/snapshots/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data().write(to: snapshot.appendingPathComponent("Qwen4-35B-A3B-Q4.gguf"))
        try ggufV3Header(architecture: "clip", tensorTypes: [30]).write(to: snapshot.appendingPathComponent("mmproj-BF16.gguf"))

        var config = valid()
        config.huggingFaceModel = model
        config.draftModel = ""
        config.modelCacheDirectory = cache.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)\nHF_HUB_OFFLINE=1"
        config.offline = true
        @Sendable func build(_ version: String) -> SplashBuild {
            SplashBuild(identity: .splash(version: version), serveFlags: ["--model", "--port", "--host", "--draft-model"])
        }
        func derived(_ version: String = "1.9.2") -> SplashDerivedState {
            SplashDerivedState.compute(for: config) { _ in (build(version), nil) }
        }
        func status() -> ModelStorageReport.Outcome {
            ModelStorageReport.assessOffline(
                model: model, subject: .model, languageOnly: false, location: .init(path: cache.path, source: .llmenubar),
                revision: "", offlineChecksMatch: true, installedSelection: SplashInstallation.selection(for: config),
                installedBases: SplashInstallation.installedBases(for: config), records: build("1.9.2").assemblyRecords
            ).outcome
        }
        let kept = root.appendingPathComponent("old-files")
        let original = "incoai/Qwen4-35B-A3B-DFlash2"
        try installAssembly(
            splashData: splashData, files: kept, id: "own", model: model, draft: "", draftConfig: "{}", recordedDraft: original)
        XCTAssertTrue(derived().offlineIssues.isEmpty, "an intact installation needs no draft")
        XCTAssertEqual(status(), .alreadyDownloaded)

        try FileManager.default.removeItem(at: kept.appendingPathComponent("own-target-model-Q4.gguf"))
        let missing = derived()
        XCTAssertEqual(missing.reusedBase, .missing, "no base: the installation is the selection's own")
        XCTAssertEqual(
            config.validationErrors(derived: missing)[.huggingFaceModel],
            SplashDerivedState.offlineRepairMessage(forDraft: original))
        XCTAssertEqual(missing.offlineSummary, missing.offlineIssues[.huggingFaceModel])
        XCTAssertEqual(missing.offlineSummary(for: config), missing.offlineIssues[.huggingFaceModel])
        var withAdapter = config
        withAdapter.loopAdapterPath = "o/r:mlx/default_t3"
        let missingWithAdapter = SplashDerivedState.compute(for: withAdapter) { _ in (build("1.9.2"), nil) }
        XCTAssertEqual(
            missingWithAdapter.offlineSummary(for: withAdapter),
            "Work offline is on, and the model and loop adapter are not downloaded. Turn Work offline off for one start.")
        XCTAssertEqual(missingWithAdapter.offlineSummary(for: config), missing.offlineIssues[.huggingFaceModel])
        XCTAssertEqual(status(), .unknown)
        XCTAssertNil(derived("1.9.1").offlineIssues[.huggingFaceModel], "an engine whose rule was not read is left to Splash")

        let draftSnapshot = cache.appendingPathComponent(
            "models--incoai--Qwen4-35B-A3B-DFlash2/snapshots/0123456789abcdef0123456789abcdef01234567")
        try FileManager.default.createDirectory(at: draftSnapshot, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: draftSnapshot.appendingPathComponent("config.json"))
        try Data().write(to: draftSnapshot.appendingPathComponent("model.safetensors"))
        XCTAssertTrue(derived().offlineIssues.isEmpty, "the recorded draft is in the cache")
        XCTAssertEqual(status(), .alreadyDownloaded)
    }

    func testADamagedInstallationRepairsOfflineUnderChangedRepositoryCapitalizationForSplash192() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-repocase-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let splashData = root.appendingPathComponent("splash-data")
        let cache = root.appendingPathComponent("hub")
        let model = "unsloth/Qwen4-35B-A3B-GGUF:Q4"
        let snapshot = cache.appendingPathComponent(
            "models--unsloth--Qwen4-35B-A3B-GGUF/snapshots/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data().write(to: snapshot.appendingPathComponent("Qwen4-35B-A3B-Q4.gguf"))
        try ggufV3Header(architecture: "clip", tensorTypes: [30]).write(to: snapshot.appendingPathComponent("mmproj-BF16.gguf"))
        let draftSnapshot = cache.appendingPathComponent(
            "models--incoai--Qwen4-35B-A3B-DFlash2/snapshots/0123456789abcdef0123456789abcdef01234567")
        try FileManager.default.createDirectory(at: draftSnapshot, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: draftSnapshot.appendingPathComponent("config.json"))
        try Data().write(to: draftSnapshot.appendingPathComponent("model.safetensors"))

        let kept = root.appendingPathComponent("old-files")
        try installAssembly(
            splashData: splashData, files: kept, id: "own", model: model, draft: "", draftConfig: "{}",
            recordedDraft: "incoai/Qwen4-35B-A3B-DFlash2")
        try FileManager.default.removeItem(at: kept.appendingPathComponent("own-target-model-Q4.gguf"))

        var config = valid()
        config.huggingFaceModel = model
        config.draftModel = ""
        config.modelCacheDirectory = cache.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)\nHF_HUB_OFFLINE=1"
        config.offline = true
        @Sendable func build(_ version: String) -> SplashBuild {
            SplashBuild(identity: .splash(version: version), serveFlags: ["--model", "--port", "--host", "--draft-model"])
        }
        func derived(_ version: String) -> SplashDerivedState {
            SplashDerivedState.compute(for: config) { _ in (build(version), nil) }
        }
        func status(_ version: String) -> ModelStorageReport.Outcome {
            ModelStorageReport.assessOffline(
                model: config.huggingFaceModel, subject: .model, languageOnly: false,
                location: .init(path: cache.path, source: .llmenubar), revision: "", offlineChecksMatch: true,
                installedSelection: SplashInstallation.selection(for: config),
                installedBases: SplashInstallation.installedBases(for: config),
                records: build(version).assemblyRecords
            ).outcome
        }

        for version in ["1.9.2", "1.9.1"] {
            XCTAssertTrue(derived(version).offlineIssues.isEmpty, "original capitalization on \(version)")
            XCTAssertEqual(status(version), .alreadyDownloaded, "original capitalization on \(version)")
        }

        config.huggingFaceModel = "Unsloth/Qwen4-35B-A3B-GGUF:Q4"
        XCTAssertTrue(derived("1.9.2").offlineIssues.isEmpty)
        XCTAssertEqual(status("1.9.2"), .alreadyDownloaded)
        XCTAssertEqual(
            derived("1.9.1").offlineIssues[.huggingFaceModel],
            SplashDerivedState.offlineMessage(for: .huggingFaceModel))
        XCTAssertEqual(status("1.9.1"), .unknown)
    }

    /// Splash serves the base it finds, or sets it up again, whether or not an
    /// installation of the start's own selection, with the local draft in it,
    /// verifies.
    func testAVerifiedInstallationWithTheLocalDraftDoesNotHideADamagedBase() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-masked-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let splashData = root.appendingPathComponent("splash-data")
        let cache = root.appendingPathComponent("hub")
        let draftFolder = root.appendingPathComponent("draft")
        try FileManager.default.createDirectory(at: draftFolder, withIntermediateDirectories: true)
        let model = "unsloth/Qwen4-35B-A3B-GGUF:Q4"
        let snapshot = cache.appendingPathComponent(
            "models--unsloth--Qwen4-35B-A3B-GGUF/snapshots/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data().write(to: snapshot.appendingPathComponent("Qwen4-35B-A3B-Q4.gguf"))
        try ggufV3Header(architecture: "clip", tensorTypes: [30]).write(to: snapshot.appendingPathComponent("mmproj-BF16.gguf"))

        var config = valid()
        config.huggingFaceModel = model
        config.draftModel = draftFolder.path
        config.modelCacheDirectory = cache.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)\nHF_HUB_OFFLINE=1"
        config.offline = true
        let build = SplashBuild(identity: .splash(version: "1.9.2"), serveFlags: ["--model", "--port", "--host", "--draft-model"])
        func derived() -> SplashDerivedState { SplashDerivedState.compute(for: config) { _ in (build, nil) } }
        func status() -> ModelStorageReport.Outcome {
            ModelStorageReport.assessOffline(
                model: model, subject: .model, languageOnly: false, location: .init(path: cache.path, source: .llmenubar),
                revision: "", offlineChecksMatch: true, installedSelection: SplashInstallation.selection(for: config),
                installedBases: SplashInstallation.installedBases(for: config), records: build.assemblyRecords
            ).outcome
        }
        let kept = root.appendingPathComponent("old-files")
        try installAssembly(
            splashData: splashData, files: kept, id: "withdraft", model: model, draft: draftFolder.path, draftConfig: "{}")
        try installAssembly(
            splashData: splashData, files: kept, id: "base", model: model, draft: "", draftConfig: "{}",
            recordedDraft: "incoai/Qwen4-35B-A3B-DFlash2")
        XCTAssertTrue(derived().offlineIssues.isEmpty)
        XCTAssertEqual(status(), .alreadyDownloaded)

        try FileManager.default.removeItem(at: kept.appendingPathComponent("base-target-model-Q4.gguf"))
        XCTAssertNotNil(derived().reusedBase.repairLink)
        XCTAssertNotNil(derived().offlineIssues[.huggingFaceModel], "Splash sets the base up again, and the cache lacks its draft")
        XCTAssertEqual(status(), .unknown)
    }

    /// The cache names a repository by the spelling its model was installed
    /// with, which Splash keeps for the base it finds: a cache on a
    /// case-sensitive volume holds no other capitalization of it. (Run with
    /// TMPDIR on such a volume to see the difference.)
    func testARepairedBaseIsLookedForUnderTheSpellingItWasInstalledWith() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-spelling-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let splashData = root.appendingPathComponent("splash-data")
        let cache = root.appendingPathComponent("hub")
        let adapter = root.appendingPathComponent("adapter")
        try FileManager.default.createDirectory(at: adapter, withIntermediateDirectories: true)
        let installedAs = "unsloth/Qwen4-35B-A3B-GGUF:Q4"
        let asked = "Unsloth/Qwen4-35B-A3B-GGUF:Q4"
        let snapshot = cache.appendingPathComponent(
            "models--unsloth--Qwen4-35B-A3B-GGUF/snapshots/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try Data().write(to: snapshot.appendingPathComponent("Qwen4-35B-A3B-Q4.gguf"))

        var config = valid()
        config.huggingFaceModel = asked
        config.languageOnly = true
        config.draftModel = ""
        config.loraPath = adapter.path
        config.modelCacheDirectory = cache.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)\nHF_HUB_OFFLINE=1"
        config.offline = true
        let build = SplashBuild(identity: .splash(version: "1.9.2"), serveFlags: ["--model", "--port", "--host", "--draft-model"])
        func derived() -> SplashDerivedState { SplashDerivedState.compute(for: config) { _ in (build, nil) } }
        let kept = root.appendingPathComponent("old-files")
        let original = "incoai/Qwen4-35B-A3B-DFlash2"
        try installAssembly(
            splashData: splashData, files: kept, id: "base", model: installedAs, languageOnly: true, draft: "",
            draftConfig: "{}", recordedDraft: original)
        try FileManager.default.removeItem(at: kept.appendingPathComponent("base-target-model-Q4.gguf"))
        let draftSnapshot = cache.appendingPathComponent(
            "models--incoai--Qwen4-35B-A3B-DFlash2/snapshots/0123456789abcdef0123456789abcdef01234567")
        try FileManager.default.createDirectory(at: draftSnapshot, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: draftSnapshot.appendingPathComponent("config.json"))
        try Data().write(to: draftSnapshot.appendingPathComponent("model.safetensors"))

        XCTAssertEqual(derived().reusedBase.repairsModel, installedAs, "the spelling of the installation, not of the field")
        XCTAssertTrue(derived().offlineIssues.isEmpty)
        let status = ModelStorageReport.assessOffline(
            model: asked, subject: .model, languageOnly: true, location: .init(path: cache.path, source: .llmenubar),
            revision: "", offlineChecksMatch: true, installedSelection: SplashInstallation.selection(for: config),
            installedBases: SplashInstallation.installedBases(for: config), records: build.assemblyRecords
        ).outcome
        XCTAssertEqual(status, .alreadyDownloaded)
    }

    /// The draft the installation recorded is the one that starts, from the
    /// base Splash sets up again too, whatever branch the cache has moved to.
    func testARepairedBaseKeepsItsRecordedDraftRevision() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-repairdraft-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let splashData = root.appendingPathComponent("splash-data")
        let cache = root.appendingPathComponent("hub")
        let adapter = root.appendingPathComponent("adapter")
        try FileManager.default.createDirectory(at: adapter, withIntermediateDirectories: true)
        let draft = "meta-models/Muse-Glimmer-1.5-30B-INT4-assistant"
        let installed = "0123456789abcdef0123456789abcdef01234567"
        let newer = "89abcdef0123456789abcdef0123456789abcdef"
        let folder = cache.appendingPathComponent("models--meta-models--Muse-Glimmer-1.5-30B-INT4-assistant")
        for (commit, configuration) in [(installed, "{}"),
                                        (newer, #"{"quantization_config": {"quant_method": "fractional_q4", "bits": 4, "group_size": 256}}"#)] {
            let snapshot = folder.appendingPathComponent("snapshots/\(commit)")
            try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
            try Data(configuration.utf8).write(to: snapshot.appendingPathComponent("config.json"))
            try Data().write(to: snapshot.appendingPathComponent("model.safetensors"))
        }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("refs"), withIntermediateDirectories: true)
        try Data(newer.utf8).write(to: folder.appendingPathComponent("refs/main"))

        var config = valid()
        // As the model was installed, in other capitalization.
        config.huggingFaceModel = "Unsloth/Qwen4-35B-A3B-GGUF:Q4"
        config.draftModel = draft
        config.loraPath = adapter.path
        config.modelCacheDirectory = cache.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)\nHF_HUB_OFFLINE=1"
        let build = SplashBuild(identity: .splash(version: "1.9.2"), serveFlags: ["--model", "--port", "--host", "--draft-model"])
        func derived() -> SplashDerivedState { SplashDerivedState.compute(for: config) { _ in (build, nil) } }
        let kept = root.appendingPathComponent("old-files")
        try installAssembly(
            splashData: splashData, files: kept, id: "base", model: "unsloth/Qwen4-35B-A3B-GGUF:Q4", draft: draft, draftConfig: "{}")
        try FileManager.default.removeItem(at: kept.appendingPathComponent("base-target-model-Q4.gguf"))

        _ = try XCTUnwrap(derived().reusedBase.repairLink, "a file of the target is gone")
        XCTAssertEqual(derived().draftQuantization, .none, "the revision the installation recorded, not the branch's")
    }

    /// The draft's configuration of an installation whose models folder was
    /// renamed is read where Splash links it again.
    func testTheDraftConfigurationIsReadThroughTheResolvedFolderOfARenamedInstallation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-renamed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let splashData = root.appendingPathComponent("splash-data")
        let draft = "meta-models/Muse-Glimmer-1.5-30B-INT4-assistant"
        let model = "unsloth/Qwen4-35B-A3B-GGUF:Q4"
        var config = valid()
        config.huggingFaceModel = model
        config.draftModel = draft
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)\nHF_HUB_OFFLINE=1"
        func build(_ version: String) -> SplashBuild {
            SplashBuild(identity: .splash(version: version), serveFlags: ["--model", "--port", "--host", "--draft-model"])
        }
        try installAssembly(
            splashData: splashData, files: root.appendingPathComponent("old-files"), id: "full", model: model, draft: draft,
            draftConfig: "{}")
        let link = try XCTUnwrap(SplashInstallation.selection(for: config)?.linkPath())
        XCTAssertNotNil(SplashDerivedState.installedDraftConfig(for: config, build: build("1.9.2"), reusedBase: .missing))
        // As an earlier release linked it, by the path the folder had.
        try FileManager.default.removeItem(atPath: link)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "/before-the-rename/models/.resolved/full")
        let found = try XCTUnwrap(
            SplashDerivedState.installedDraftConfig(for: config, build: build("1.9.2"), reusedBase: .missing))
        XCTAssertTrue(found.hasSuffix("/.resolved/full/draft/config.json"), found)
        XCTAssertNil(
            SplashDerivedState.installedDraftConfig(for: config, build: build("1.9.1"), reusedBase: .missing),
            "1.9.1 does not link again")
    }

    /// Splash accepts a file of an installation it derives from, for a LoRA
    /// adapter or a local draft, whose times changed but whose content has the
    /// recorded digest. A plain start verifies by size and time alone.
    func testARetimedFileOfAnInstalledBaseIsAcceptedWhenItsContentIsTheRecordedOne() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-retimed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let splashData = root.appendingPathComponent("splash-data")
        let adapter = root.appendingPathComponent("adapter")
        try FileManager.default.createDirectory(at: adapter, withIntermediateDirectories: true)
        let draft = "meta-models/Muse-Glimmer-1.5-30B-INT4-assistant"
        let model = "unsloth/Qwen4-35B-A3B-GGUF:Q4"
        var config = valid()
        config.huggingFaceModel = model
        config.draftModel = draft
        config.loraPath = adapter.path
        config.environment = "SPLASH_DATA_DIR=\(splashData.path)"
        config.offline = true
        let build = SplashBuild(identity: .splash(version: "1.9.1"), serveFlags: ["--model", "--port", "--host", "--draft-model"])
        func derived() -> SplashDerivedState { SplashDerivedState.compute(for: config) { _ in (build, nil) } }
        let kept = root.appendingPathComponent("old-files")
        try installAssembly(splashData: splashData, files: kept, id: "full", model: model, draft: draft, draftConfig: "{}")
        let selection = try XCTUnwrap(SplashInstallation.selection(for: config)?.linkPath())
        let file = kept.appendingPathComponent("full-target-model-Q4.gguf")
        if case .verified = derived().reusedBase {} else { return XCTFail("installed as made") }

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_234_567_890)], ofItemAtPath: file.path)
        if case .verified = derived().reusedBase {} else { XCTFail("the same content under another time") }
        XCTAssertNil(config.validationErrors(derived: derived())[.huggingFaceModel])
        XCTAssertFalse(
            SplashInstallation.hasVerifiedAssembly(at: selection, records: build.assemblyRecords),
            "a start that derives nothing compares the time"
        )
        // An unread release gets no reading of the installation.
        let unread = SplashBuild(identity: .splash(version: "1.9.99"), serveFlags: build.serveFlags)
        XCTAssertNil(SplashDerivedState.installedDraftConfig(
            for: config, build: unread, reusedBase: derived().reusedBase
        ))
        XCTAssertNotNil(SplashDerivedState.installedDraftConfig(
            for: config, build: build, reusedBase: derived().reusedBase
        ))

        // The same size with other content is a changed file.
        try Data("gguf-BYTES".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_234_567_999)], ofItemAtPath: file.path)
        XCTAssertEqual(derived().reusedBase, .damaged)
    }

    func testAPinnedDraftCommitIsAnInputOfTheDerivedRefreshOnline() {
        var config = ServerConfiguration.Config()
        config.environment = "HF_HUB_OFFLINE=0"
        config.huggingFaceModel = "o/m-GGUF:Q4"
        config.draftModel = "o/draft"
        config.draftRevision = ""
        let unpinned = SettingsDerivedInputs(config)
        config.draftRevision = "main"
        XCTAssertEqual(SettingsDerivedInputs(config), unpinned, "a branch name is not read online")
        config.draftRevision = "0123456789abcdef0123456789abcdef01234567"
        let pinned = SettingsDerivedInputs(config)
        XCTAssertNotEqual(pinned, unpinned)
        config.draftRevision = "89abcdef0123456789abcdef0123456789abcdef"
        XCTAssertNotEqual(SettingsDerivedInputs(config), pinned)
        config.environment = "HF_HUB_OFFLINE=1"
        config.draftRevision = "main"
        XCTAssertNotEqual(SettingsDerivedInputs(config), unpinned, "the variable reads the branch offline")
    }

    func testTheFourBitKVCacheNeedsSplash180AndAQwen4Model() {
        var config = valid()
        config.huggingFaceModel = "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"
        config.kvFormat = .nvfp4
        XCTAssertEqual(ServerConfiguration.KVFormat.nvfp4.title, "4-bit (NVFP4)")
        XCTAssertEqual(ServerConfiguration.KVFormat.nvfp4.argument, "nvfp4")
        XCTAssertEqual(SettingsPane.containing(.kvFormat), .memory)
        XCTAssertNil(config.validationErrors()[.kvFormat], "an engine not inspected")

        let flags: Set<String> = ["--model", "--port", "--host", "--kv-format"]
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.7.8"), serveFlags: flags)
        XCTAssertTrue(config.validationErrors(derived: derived)[.kvFormat]?.contains("Update the engine") == true)
        derived.build = SplashBuild(identity: .splash(version: "1.7.8-42-g705ad7ac"), serveFlags: flags)
        XCTAssertNotNil(config.validationErrors(derived: derived)[.kvFormat], "a build before 1.8.0 may lack it")
        derived.build = SplashBuild(identity: .splash(version: "1.8.0"), serveFlags: flags)
        XCTAssertNil(config.validationErrors(derived: derived)[.kvFormat])
        derived.build = SplashBuild(identity: .splash(version: "source checkout"), serveFlags: flags)
        XCTAssertNil(config.validationErrors(derived: derived)[.kvFormat], "a checkout is left to Splash")
        derived.build = SplashBuild(
            identity: .splash(version: "1.7.8-42-g705ad7ac"), serveFlags: flags,
            serveChoices: ["--kv-format": ["int8", "bf16", "nvfp4"]]
        )
        XCTAssertNil(config.validationErrors(derived: derived)[.kvFormat], "its help lists nvfp4")
        derived.build = SplashBuild(
            identity: .splash(version: "1.8.0"), serveFlags: flags,
            serveChoices: ["--kv-format": ["int8", "bf16"]]
        )
        XCTAssertNotNil(config.validationErrors(derived: derived)[.kvFormat], "its help does not")

        derived.build = SplashBuild(identity: .splash(version: "1.8.0"), serveFlags: flags)
        for model in ["unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M", "unsloth/Inkling-2-Mini-GGUF:UD-Q4_K_M",
                      "unsloth/Qwen3.8-Flash-Next-GGUF:Q8_0",
                      "prism-ml/Ternary-Bonsai-2.5-27B-GGUF:PQ2_0", "prism-ml/Ternary-Bonsai-2-27B-gguf:PQ2_0"] {
            config.huggingFaceModel = model
            XCTAssertTrue(
                config.validationErrors(derived: derived)[.kvFormat]?.contains("Qwen4-35B-A3B") == true,
                model
            )
        }
        config.huggingFaceModel = "someone/my-finetune-GGUF:Q4_K_M"
        XCTAssertNil(config.validationErrors(derived: derived)[.kvFormat], "an unknown family is left to Splash")
        for format in [ServerConfiguration.KVFormat.standard, .int8, .bf16] {
            config.huggingFaceModel = "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M"
            config.kvFormat = format
            XCTAssertNil(config.validationErrors(derived: derived)[.kvFormat], "\(format)")
        }
    }

    func testStrictThinkingNeedsASplashThatTakesIt() {
        var config = valid()
        config.strictThinking = .on
        XCTAssertEqual(SettingsPane.containing(.strictThinking), .requests)
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.7.7"), serveFlags: ["--model", "--port", "--host"])
        XCTAssertTrue(config.validationErrors(derived: derived)[.strictThinking]?.contains("--strict-thinking") == true)
        derived.build = SplashBuild(identity: .splash(version: "1.7.8"), serveFlags: ["--model", "--port", "--host", "--strict-thinking"])
        XCTAssertNil(config.validationErrors(derived: derived)[.strictThinking])
    }

    func testStrictThinkingAutoAndOffNeedSplash181() {
        var config = valid()
        config.strictThinking = .auto
        let flags: Set<String> = ["--model", "--port", "--host", "--strict-thinking"]
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.8.0"), serveFlags: flags)
        XCTAssertNotNil(config.validationErrors(derived: derived)[.strictThinking], "1.8.0 takes the flag alone")
        config.strictThinking = .on
        XCTAssertNil(config.validationErrors(derived: derived)[.strictThinking], "on is the flag alone")
        config.strictThinking = .standard
        XCTAssertNil(config.validationErrors(derived: derived)[.strictThinking], "left out")
        config.strictThinking = .off
        XCTAssertNotNil(config.validationErrors(derived: derived)[.strictThinking], "1.8.0 takes no value")
        derived.build = SplashBuild(identity: .splash(version: "1.8.1"), serveFlags: flags)
        XCTAssertNil(config.validationErrors(derived: derived)[.strictThinking], "1.8.1 takes off")
        derived.build = SplashBuild(identity: .splash(version: "1.8.0"), serveFlags: flags)
        config.strictThinking = .auto
        derived.build = SplashBuild(identity: .splash(version: "1.8.1"), serveFlags: flags)
        XCTAssertNil(config.validationErrors(derived: derived)[.strictThinking])
        derived.build = SplashBuild(identity: .splash(version: "1.8.0-12-gabcdef0"), serveFlags: flags)
        XCTAssertNotNil(config.validationErrors(derived: derived)[.strictThinking], "a build after 1.8.0 and before 1.8.1")
        derived.build = SplashBuild(
            identity: .splash(version: "1.8.0-12-gabcdef0"), serveFlags: flags,
            serveChoices: ["--strict-thinking": ["auto", "on", "off"]]
        )
        XCTAssertNil(config.validationErrors(derived: derived)[.strictThinking], "the values its help lists decide")
        derived.build = SplashBuild(identity: .unknown, serveFlags: [])
        XCTAssertNil(config.validationErrors(derived: derived)[.strictThinking], "an engine not inspected is left to Splash")
    }

    func testTheGPUShareTakesAWholePercentFrom50To100() {
        var config = valid()
        XCTAssertEqual(SettingsPane.containing(.gpuShare), .requests)
        for good in ["50", "75", "100", " 90 ", "075"] {
            config.gpuShare = good
            XCTAssertNil(config.validationErrors()[.gpuShare], good)
        }
        for bad in ["49", "101", "0", "-60", "75.5", "7e1", "half", "75%"] {
            config.gpuShare = bad
            XCTAssertNotNil(config.validationErrors()[.gpuShare], bad)
        }
        config.gpuShare = "75"
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.8.0"), serveFlags: ["--model", "--port", "--host"])
        XCTAssertTrue(config.validationErrors(derived: derived)[.gpuShare]?.contains("--gpu-share") == true)
        derived.build = SplashBuild(identity: .splash(version: "1.8.1"), serveFlags: ["--model", "--port", "--host", "--gpu-share"])
        XCTAssertNil(config.validationErrors(derived: derived)[.gpuShare])
    }

    func testALoRAAdapterIsAFolderWithItsTwoFiles() throws {
        var config = valid()
        XCTAssertEqual(SettingsPane.containing(.loraPath), .model)
        config.loraPath = "adapters/mine"
        XCTAssertNotNil(config.validationErrors()[.loraPath], "a relative path is not a folder chosen")

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmb-lora-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        config.loraPath = folder.path
        var derived = SplashDerivedState.compute(for: config) { _ in (.unknown, nil) }
        XCTAssertEqual(derived.loraIssue, "Choose a folder that holds adapter_config.json.")
        XCTAssertNotNil(config.validationErrors(derived: derived)[.loraPath])

        try Data("{}".utf8).write(to: folder.appendingPathComponent("adapter_config.json"))
        derived = SplashDerivedState.compute(for: config) { _ in (.unknown, nil) }
        XCTAssertEqual(derived.loraIssue, "Choose a folder that holds adapter_model.safetensors.")

        try Data().write(to: folder.appendingPathComponent("adapter_model.safetensors"))
        derived = SplashDerivedState.compute(for: config) { _ in (.unknown, nil) }
        XCTAssertNil(derived.loraIssue)
        XCTAssertNil(config.validationErrors(derived: derived)[.loraPath])

        config.loraPath = folder.appendingPathComponent("missing").path
        derived = SplashDerivedState.compute(for: config) { _ in (.unknown, nil) }
        XCTAssertEqual(derived.loraIssue, "Choose the folder of a LoRA adapter.")

        config.loraPath = folder.path
        derived.build = SplashBuild(identity: .splash(version: "1.8.0"), serveFlags: ["--model", "--port", "--host"])
        derived.loraIssue = nil
        XCTAssertTrue(config.validationErrors(derived: derived)[.loraPath]?.contains("--lora") == true)
    }

    func testASocketHostIsCheckedAsAPathAndNeedsASplashThatTakesIt() throws {
        // Short, because a socket path holds at most 103 bytes and the
        // temporary directory's own name is longer than that.
        let folder = URL(fileURLWithPath: "/tmp/llmb-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        var config = valid()
        config.host = "unix:" + folder.appendingPathComponent("s.sock").path
        XCTAssertNil(config.validationErrors()[.host], "an uninspected build is given the benefit of the doubt")

        config.host = "unix:"
        XCTAssertNotNil(config.validationErrors()[.host])
        config.host = "unix:relative.sock"
        XCTAssertNotNil(config.validationErrors()[.host])
        config.host = "unix:/no/such/folder/s.sock"
        XCTAssertTrue(config.validationErrors()[.host]?.contains("folder") == true)

        config.host = "unix:" + folder.appendingPathComponent("a b.sock").path
        XCTAssertNil(config.validationErrors()[.host], "spaces are fine in a path")

        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.6.1"), serveFlags: ["--model", "--port", "--host", "--default-reasoning-effort"])
        XCTAssertTrue(config.validationErrors(derived: derived)[.host]?.contains("1.7.0") == true)

        derived.build = SplashBuild(identity: .splash(version: "1.7.0"), serveFlags: ["--model", "--port", "--host", "--reasoning-effort"])
        XCTAssertNil(config.validationErrors(derived: derived)[.host])
    }

    func testAnUninspectedBuildIsGivenTheBenefitOfTheDoubt() {
        var config = valid()
        config.queueSize = "8"
        XCTAssertEqual(config.validationErrors(derived: .uninspected), [:])

        // So is a Splash whose help could not be read.
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.5.0"), serveFlags: [])
        XCTAssertEqual(config.validationErrors(derived: derived), [:])
    }

    func testAProjectorTheBuildLacksIsRefusedForLocalFiles() {
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.4.0"), serveFlags: ["--model", "--model-dir"])
        var config = valid()
        config.modelSource = .local
        config.modelPath = "/models/m.gguf"
        config.visionProjectorPath = "/models/mmproj.gguf"
        XCTAssertTrue(config.validationErrors(derived: derived)[.visionProjectorPath]?.contains("--mmproj") == true)
    }

    // MARK: Errors and panes

    func testTheFirstErrorFollowsTheFieldOrderALaunchMeetsThem() {
        var config = Config()
        config.port = 80
        XCTAssertEqual(config.firstValidationError(), "Choose the splash executable.")
    }

    func testEveryFlagSplashCommandEmitsIsCheckedBySetOptions() {
        let quiet: () -> LocalNetworkNames = { LocalNetworkNames(hostName: nil, ipv4: nil) }
        let alwaysSupported: Set<String> = ["--model", "--host", "--port"]

        let configurations = EveryOption.configurations()

        var allChecked: Set<String> = []
        for config in configurations {
            let emitted = Set(
                SplashCommand.arguments(configuration: config, networkNames: quiet)
                    .filter { $0.hasPrefix("--") }
                    .map { String($0.split(separator: "=", maxSplits: 1)[0]) }
            )
            let checked = Set(config.setOptions().map(\.1))
            allChecked.formUnion(checked)
            let unchecked = emitted.subtracting(checked).subtracting(alwaysSupported)
            XCTAssertEqual(unchecked, [], "every emitted flag must be in setOptions() or alwaysSupported")
            let unemitted = checked.subtracting(emitted)
            XCTAssertEqual(unemitted, [], "setOptions() must match the conditions SplashCommand uses")
        }

        let expected: Set<String> = [
            "--disable-ane", "--default-reasoning-effort", "--kv-format", "--state-format",
            "--verify-rows", "--persistent-cache", "--cache-dir", "--max-cache-disk",
            "--language-only", "--offline", "--idle-release", "--no-webui", "--allow-idle-sleep",
            "--announce-served-name", "--served-model-name", "--max-context", "--max-request-size",
            "--model-dir", "--max-memory", "--ple-file-cache",
        ]
        XCTAssertTrue(expected.isSubset(of: allChecked), "missing: \(expected.subtracting(allChecked))")
    }

    func testThePLEFileCacheNeedsAnEngineThatTakesIt() {
        var config = valid()
        config.pleFileCache = .on
        XCTAssertEqual(ServerConfiguration.PLEFileCache.standard.argument, nil)
        XCTAssertEqual(ServerConfiguration.PLEFileCache.on.argument, "on")
        XCTAssertEqual(ServerConfiguration.PLEFileCache.off.argument, "off")
        XCTAssertEqual(SettingsPane.containing(.pleFileCache), .memory)
        XCTAssertNil(config.validationErrors()[.pleFileCache], "an engine not inspected")

        let flags: Set<String> = ["--model", "--port", "--host"]
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.7.8"), serveFlags: flags)
        XCTAssertTrue(config.validationErrors(derived: derived)[.pleFileCache]?.contains("--ple-file-cache") == true)
        derived.build = SplashBuild(identity: .splash(version: "1.8.0"), serveFlags: flags.union(["--ple-file-cache"]))
        XCTAssertNil(config.validationErrors(derived: derived)[.pleFileCache])
        config.pleFileCache = .standard
        derived.build = SplashBuild(identity: .splash(version: "1.7.8"), serveFlags: flags)
        XCTAssertNil(config.validationErrors(derived: derived)[.pleFileCache], "unset is not checked")
    }

    func testAnOptionAnEngineLacksIsReportedAsMissingNotAsAValueItDoesNotTake() {
        var config = valid()
        config.pleFileCache = .auto
        config.strictThinking = .auto
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.7.7"), serveFlags: ["--model", "--port", "--host"])
        let errors = config.validationErrors(derived: derived)
        XCTAssertEqual(errors[.pleFileCache], "This engine has no --ple-file-cache option. Update the engine, or clear this setting.")
        XCTAssertEqual(errors[.strictThinking], "This engine has no --strict-thinking option. Update the engine, or clear this setting.")
    }

    func testThePortMessageNamesTheRangeOfTheAddress() {
        var config = valid()
        config.port = 0
        XCTAssertEqual(config.validationErrors()[.port], "Use a port from 1024 to 65535, or from 1 with the address 0.0.0.0.")
        config.host = "0.0.0.0"
        XCTAssertEqual(config.validationErrors()[.port], "Use a port from 1 to 65535.")
    }

    func testThePLEFileCacheAutoNeedsSplash181() {
        var config = valid()
        config.pleFileCache = .auto
        XCTAssertEqual(ServerConfiguration.PLEFileCache.auto.argument, "auto")
        let flags: Set<String> = ["--model", "--port", "--host", "--ple-file-cache"]
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.8.0"), serveFlags: flags)
        XCTAssertNotNil(config.validationErrors(derived: derived)[.pleFileCache], "1.8.0 takes on or off")
        config.pleFileCache = .on
        XCTAssertNil(config.validationErrors(derived: derived)[.pleFileCache])
        config.pleFileCache = .auto
        derived.build = SplashBuild(identity: .splash(version: "1.8.1"), serveFlags: flags)
        XCTAssertNil(config.validationErrors(derived: derived)[.pleFileCache])
        derived.build = SplashBuild(
            identity: .splash(version: "1.8.0-12-gabcdef0"), serveFlags: flags,
            serveChoices: ["--ple-file-cache": ["on", "off", "auto"]]
        )
        XCTAssertNil(config.validationErrors(derived: derived)[.pleFileCache], "the values its help lists decide")
        derived.build = SplashBuild(identity: .unknown, serveFlags: [])
        XCTAssertNil(config.validationErrors(derived: derived)[.pleFileCache], "an engine not inspected")
    }

    func testDisableANEAndDefaultReasoningEffortAreCheckedAgainstBuildCapabilities() {
        var derived = SplashDerivedState()
        derived.build = SplashBuild(identity: .splash(version: "1.0.0"), serveFlags: ["--model", "--port", "--host"])

        var config = valid()
        config.disableANE = true
        config.reasoningEffort = .low
        config.reasoningScope = .requestsWithoutOne

        let errors = config.validationErrors(derived: derived)
        XCTAssertTrue(errors[.disableANE]?.contains("--disable-ane") == true)
        XCTAssertTrue(errors[.reasoningEffort]?.contains("--default-reasoning-effort") == true)
    }

    func testEveryFieldHasAPane() {
        for field in Config.Field.allCases {
            _ = SettingsPane.containing(field)
        }
        XCTAssertEqual(SettingsPane.containing(.splashPath), .general)
        XCTAssertEqual(SettingsPane.containing(.visionProjectorPath), .model)
        XCTAssertEqual(SettingsPane.containing(.port), .server)
        XCTAssertEqual(SettingsPane.containing(.maxContext), .memory)
        XCTAssertEqual(SettingsPane.containing(.cacheDirectory), .cache)
        XCTAssertEqual(SettingsPane.containing(.queueSize), .requests)
        XCTAssertEqual(SettingsPane.containing(.apiKey), .api)
        XCTAssertEqual(SettingsPane.containing(.localModelName), .api)
        XCTAssertEqual(SettingsPane.containing(.logMaxSizeMB), .diagnostics)
    }

    func testRestoringDefaultsKeepsTheInstallationAndModel() {
        var config = valid()
        config.maxContext = "1M"
        config.port = 9_000
        config.logPath = "/tmp/x.log"
        config.logMaxSizeMB = 3
        config.modelSource = .local
        config.modelPath = "/models/m.gguf"
        config.launchAtLogin = true
        config.localModelName = "local/mine"
        config.environment = "SPLASH_CRASH_TRACE=1"
        config.apiKey = "llm-key"

        let restored = config.restoringDefaults()
        XCTAssertEqual(restored.localModelName, "local/mine")
        XCTAssertEqual(restored.environment, "SPLASH_CRASH_TRACE=1")
        XCTAssertEqual(restored.apiKey, "", "the key is a Server option and goes with the rest")
        XCTAssertEqual(restored.splashPath, config.splashPath)
        XCTAssertEqual(restored.modelSource, .local)
        XCTAssertEqual(restored.modelPath, "/models/m.gguf")
        XCTAssertEqual(restored.logPath, "/tmp/x.log")
        XCTAssertEqual(restored.logMaxSizeMB, 3)
        XCTAssertTrue(restored.launchAtLogin)
        XCTAssertEqual(restored.maxContext, "")
        XCTAssertEqual(restored.port, 8_000)
    }
}

extension ServerConfiguration.Config {
    /// Sets the sampling values from `name=value` items separated by commas.
    mutating func applySampling(_ text: String) {
        for item in text.split(separator: ",") {
            let parts = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let parameter = Self.samplingParameters.first(where: { $0.name == parts[0] })
            else { continue }
            self[keyPath: parameter.keyPath] = parts[1]
        }
    }
}
