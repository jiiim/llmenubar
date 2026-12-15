// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import XCTest

@testable import llmenubar

final class SplashBuildTests: XCTestCase {
    func testAReleaseNumberIsReadFromTheVersionText() {
        XCTAssertEqual(SplashVersion(parsing: "1.7.2"), SplashVersion(1, 7, 2))
        XCTAssertEqual(SplashVersion(parsing: "1.7"), SplashVersion(1, 7, 0))
        XCTAssertEqual(SplashVersion(parsing: "1.10.0"), SplashVersion(1, 10, 0))
        XCTAssertEqual(SplashVersion(parsing: "1.7.1-42-g705ad7ac"), SplashVersion(1, 7, 1))
        XCTAssertNil(SplashVersion(parsing: "1.7.2.3"))
        XCTAssertNil(SplashVersion(parsing: "1"))
        XCTAssertNil(SplashVersion(parsing: ""))
        XCTAssertNil(SplashVersion(parsing: "source checkout"))
        XCTAssertNil(SplashVersion(parsing: "1.x.2"))
        XCTAssertNil(SplashVersion(parsing: "-1.7.2"))
    }

    func testReleasesAreOrderedByNumberNotByText() {
        XCTAssertLessThan(SplashVersion(1, 7, 2), SplashVersion(1, 10, 0))
        XCTAssertLessThan(SplashVersion(1, 7, 9), SplashVersion(1, 8, 0))
        XCTAssertLessThan(SplashVersion(1, 99, 99), SplashVersion(2, 0, 0))
    }

    func testABuildIsAtLeastARelease() {
        let minimum = SplashVersion(1, 7, 2)
        XCTAssertTrue(SplashBuild(identity: .splash(version: "1.7.2"), serveFlags: []).isAtLeast(minimum))
        XCTAssertFalse(SplashBuild(identity: .splash(version: "1.7.1"), serveFlags: []).isAtLeast(minimum))
        XCTAssertFalse(SplashBuild(identity: .splash(version: "source checkout"), serveFlags: []).isAtLeast(minimum))
        XCTAssertFalse(SplashBuild.unknown.isAtLeast(minimum))
        XCTAssertFalse(SplashBuild(identity: .notSplash, serveFlags: []).isAtLeast(minimum))
    }

    func testVersionOutput() {
        XCTAssertEqual(SplashBuild.parseIdentity(fromVersionOutput: "Splash 1.5.0\n"), .splash(version: "1.5.0"))
        XCTAssertEqual(SplashBuild.parseIdentity(fromVersionOutput: "Splash 12.0\n"), .splash(version: "12.0"))
        XCTAssertEqual(
            SplashBuild.parseIdentity(fromVersionOutput: "Splash (source checkout)\n"),
            .splash(version: "source checkout")
        )
        // A build between releases is named by git describe.
        XCTAssertEqual(
            SplashBuild.parseIdentity(fromVersionOutput: "Splash 1.5.0-42-g705ad7ac\n"),
            .splash(version: "1.5.0-42-g705ad7ac")
        )
        XCTAssertEqual(
            SplashBuild.parseIdentity(fromVersionOutput: "Splash 1.6.0-rc1+local"),
            .splash(version: "1.6.0-rc1+local")
        )
        for output in ["", "\n", "ds4-server 1.0", "Splashy 1.0", "Splash beta", "Splash", "usage: splash",
                       "Python 3.13.1", "Splash 1.5.0 extra words"] {
            XCTAssertEqual(SplashBuild.parseIdentity(fromVersionOutput: output), .notSplash, output)
        }
    }

    func testOptionsAreReadFromHelp() {
        let help = """
        usage: splash serve [-h] --model OWNER/REPO[:VARIANT] [--model-dir PATH]
                            [--mmproj FILE] [--revision REVISION]
                            [--allowed-origin ORIGIN] [--api-key KEY] [--no-webui]

        options:
          -h, --help            show this help message and exit
          --max-memory SIZE     Metal memory budget, e.g. 28G; --max-context is separate
          --kv-format {int8,bf16}
                                target KV cache storage (default: int8)

        Examples:
          splash serve --model unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M --max-context 128K
        a--b and ---c and x-y are not options
        """
        let flags = SplashBuild.parseServeFlags(fromHelp: help)
        for flag in ["--model", "--model-dir", "--mmproj", "--revision", "--allowed-origin", "--api-key",
                     "--no-webui", "--help", "--max-memory", "--max-context", "--kv-format"] {
            XCTAssertTrue(flags.contains(flag), flag)
        }
        for flag in ["--b", "---c", "--c", "-h", "--"] {
            XCTAssertFalse(flags.contains(flag), flag)
        }
    }

    func testValuesAreReadFromHelp() {
        let help = """
        usage: splash serve [-h] --model OWNER/REPO[:VARIANT]
                            [--ple-memory SIZE] [--ple-file-cache {on,off}]
                            [--weights {original,auto}]
                            [--kv-format {int8,bf16,nvfp4}]
                            [--cached-states {int8,exact}] [--idle-release DURATION]

        options:
          --ple-file-cache {on,off}
                                read the scales and biases of an MLX checkpoint's
          --kv-format {int8,bf16,nvfp4}
                                target KV cache storage (default: int8)
          --max-memory SIZE     Metal memory budget, e.g. {not,a,choice list}
        """
        let choices = SplashBuild.parseServeChoices(fromHelp: help)
        XCTAssertEqual(choices["--kv-format"], ["int8", "bf16", "nvfp4"])
        XCTAssertEqual(choices["--ple-file-cache"], ["on", "off"])
        XCTAssertEqual(choices["--weights"], ["original", "auto"])
        XCTAssertEqual(choices["--cached-states"], ["int8", "exact"])
        XCTAssertNil(choices["--max-memory"], "a brace in a description is not a list")
        XCTAssertNil(choices["--model"])
        XCTAssertEqual(SplashBuild.parseServeChoices(fromHelp: "usage: splash serve [--model M]"), [:])
    }

    func testTheSharedTableRuleFollowsTheReleaseNumber() {
        func rule(_ version: String) -> SharedTableRule {
            SplashBuild(identity: .splash(version: version), serveFlags: ["--model"]).sharedTableRule
        }
        XCTAssertEqual(rule("1.7.8"), .q8First)
        XCTAssertEqual(rule("1.6.1"), .q8First)
        XCTAssertEqual(rule("1.8.0"), .bf16First)
        XCTAssertEqual(rule("1.8.1"), .bf16First)
        // A build between releases may come after the change: the newest rule.
        XCTAssertEqual(rule("1.7.8-42-g705ad7ac"), .bf16First)
        XCTAssertEqual(rule("source checkout"), .bf16First)
        XCTAssertEqual(SplashBuild.unknown.sharedTableRule, .bf16First)
    }

    func testTheHelpDecidesWhetherTheKVCacheTakesNVFP4() {
        func build(_ version: String, _ choices: [String: Set<String>] = [:]) -> SplashBuild {
            SplashBuild(identity: .splash(version: version), serveFlags: ["--model", "--kv-format"], serveChoices: choices)
        }
        let withNVFP4: [String: Set<String>] = ["--kv-format": ["int8", "bf16", "nvfp4"]]
        let without: [String: Set<String>] = ["--kv-format": ["int8", "bf16"]]
        XCTAssertTrue(build("1.7.8-42-g705ad7ac", withNVFP4).supportsNVFP4KV, "a build between releases that has it")
        XCTAssertTrue(build("1.8.0", withNVFP4).supportsNVFP4KV)
        XCTAssertFalse(build("1.7.8", without).supportsNVFP4KV)
        XCTAssertFalse(build("1.8.1", without).supportsNVFP4KV, "the list decides over the number")
        // No list: the release number stands for it.
        XCTAssertFalse(build("1.7.8").supportsNVFP4KV)
        XCTAssertFalse(build("1.7.8-42-g705ad7ac").supportsNVFP4KV)
        XCTAssertTrue(build("1.8.0").supportsNVFP4KV)
        XCTAssertTrue(build("source checkout").supportsNVFP4KV, "a release not known is left to Splash")
        XCTAssertTrue(SplashBuild.unknown.supportsNVFP4KV)
    }

    func testThePLEFileCacheTakesAutoFromSplash181() {
        func build(_ version: String, _ choices: [String: Set<String>] = [:]) -> SplashBuild {
            SplashBuild(
                identity: .splash(version: version), serveFlags: ["--model", "--ple-file-cache"], serveChoices: choices
            )
        }
        XCTAssertFalse(build("1.8.0").supportsPLEFileCacheAuto)
        XCTAssertFalse(build("1.8.0-12-gabcdef0").supportsPLEFileCacheAuto, "a build before the release")
        XCTAssertTrue(build("1.8.1").supportsPLEFileCacheAuto)
        XCTAssertTrue(build("1.9.0").supportsPLEFileCacheAuto)
        XCTAssertTrue(build("1.8.0-12-gabcdef0", ["--ple-file-cache": ["on", "off", "auto"]]).supportsPLEFileCacheAuto)
        XCTAssertFalse(build("1.8.1", ["--ple-file-cache": ["on", "off"]]).supportsPLEFileCacheAuto)
        XCTAssertTrue(build("source checkout").supportsPLEFileCacheAuto, "a release not known is left to Splash")
        XCTAssertTrue(SplashBuild.unknown.supportsPLEFileCacheAuto)

        // Splash 1.8.1's own help, which lists this option's values in braces
        // and strict thinking's in brackets.
        let help = """
        options:
          --ple-file-cache {on,off,auto}
                                read the streamed PLE table's rows through the macOS
          --strict-thinking [auto|on|off]
                                while a request's thinking is open, never end its
        """
        let choices = SplashBuild.parseServeChoices(fromHelp: help)
        XCTAssertEqual(choices["--ple-file-cache"], ["on", "off", "auto"])
        XCTAssertEqual(choices["--strict-thinking"], ["auto", "on", "off"])
    }

    func testStrictThinkingValuesComeWithSplash181() {
        func build(_ version: String, _ choices: [String: Set<String>] = [:]) -> SplashBuild {
            SplashBuild(
                identity: .splash(version: version), serveFlags: ["--model", "--strict-thinking"], serveChoices: choices
            )
        }
        XCTAssertFalse(build("1.7.8").supportsStrictThinkingValues)
        XCTAssertFalse(build("1.8.0").supportsStrictThinkingValues)
        XCTAssertFalse(build("1.8.0-12-gabcdef0").supportsStrictThinkingValues, "a build before the release")
        XCTAssertTrue(build("1.8.1").supportsStrictThinkingValues)
        XCTAssertTrue(build("1.9.0").supportsStrictThinkingValues)
        XCTAssertTrue(build("1.8.0-12-gabcdef0", ["--strict-thinking": ["auto", "on", "off"]]).supportsStrictThinkingValues)
        XCTAssertFalse(build("1.8.1", ["--strict-thinking": ["on", "off"]]).supportsStrictThinkingValues)
        XCTAssertTrue(build("source checkout").supportsStrictThinkingValues, "a release not known is left to Splash")
        XCTAssertTrue(SplashBuild.unknown.supportsStrictThinkingValues)
    }

    func testAZeroStopGraceComesWithSplash182() {
        func build(_ version: String) -> SplashBuild {
            SplashBuild(identity: .splash(version: version), serveFlags: ["--model", "--shutdown-timeout"])
        }
        XCTAssertFalse(build("1.7.4").supportsImmediateShutdown)
        XCTAssertFalse(build("1.8.1").supportsImmediateShutdown)
        XCTAssertFalse(build("1.8.1-12-gabcdef0").supportsImmediateShutdown, "a build before the release")
        XCTAssertTrue(build("1.8.2").supportsImmediateShutdown)
        XCTAssertTrue(build("1.9.0").supportsImmediateShutdown)
        XCTAssertTrue(build("source checkout").supportsImmediateShutdown, "a release not known is left to Splash")
        XCTAssertTrue(SplashBuild.unknown.supportsImmediateShutdown)
        XCTAssertTrue(SplashBuild(identity: .splash(version: "1.8.2"), serveFlags: []).offlineChecksMatch)
    }

    func testSupportsGivesTheBenefitOfTheDoubtOnlyWithoutKnowledge() {
        XCTAssertTrue(SplashBuild.unknown.supports("--anything"))
        XCTAssertTrue(SplashBuild(identity: .splash(version: "1.5.0"), serveFlags: []).supports("--anything"))
        let known = SplashBuild(identity: .splash(version: "1.5.0"), serveFlags: ["--model"])
        XCTAssertTrue(known.supports("--model"))
        XCTAssertFalse(known.supports("--mmproj"))
    }

    // MARK: Inspecting a real executable

    private func makeExecutable(_ script: String, name: String = "splash") throws -> String {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-build-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    func testInspectingASplashReadsVersionAndOptions() throws {
        let path = try makeExecutable("""
        #!/bin/sh
        if [ "$1" = "--version" ]; then echo "Splash 1.5.0"; exit 0; fi
        if [ "$1" = "serve" ] && [ "$2" = "--help" ]; then
            echo "usage: splash serve [--model M] [--mmproj F] [--queue-size N]"
            exit 0
        fi
        exit 2
        """)

        let build = SplashBuild.inspecting(path: path)
        XCTAssertEqual(build.identity, .splash(version: "1.5.0"))
        XCTAssertEqual(build.displayVersion, "1.5.0")
        XCTAssertTrue(build.isSplash)
        XCTAssertEqual(build.serveFlags, ["--model", "--mmproj", "--queue-size"])
        XCTAssertEqual(build.serveChoices, [:])
    }

    func testInspectingASplashReadsTheValuesOfAnOption() throws {
        let path = try makeExecutable("""
        #!/bin/sh
        if [ "$1" = "--version" ]; then echo "Splash 1.7.8-42-g705ad7ac"; exit 0; fi
        if [ "$1" = "serve" ] && [ "$2" = "--help" ]; then
            echo "usage: splash serve [--model M] [--kv-format {int8,bf16,nvfp4}]"
            exit 0
        fi
        exit 2
        """)

        let build = SplashBuild.inspecting(path: path)
        XCTAssertEqual(build.serveChoices["--kv-format"], ["int8", "bf16", "nvfp4"])
        XCTAssertTrue(build.supportsNVFP4KV)
    }

    func testInspectingAnotherProgramSaysSo() throws {
        let path = try makeExecutable("#!/bin/sh\necho 'ds4-server: unknown option'\nexit 0\n")
        XCTAssertEqual(SplashBuild.inspecting(path: path).identity, .notSplash)

        let refuses = try makeExecutable("#!/bin/sh\nexit 3\n")
        XCTAssertEqual(SplashBuild.inspecting(path: refuses).identity, .notSplash)
    }

    func testInspectingAMissingOrNonExecutableFileLearnsNothing() throws {
        XCTAssertEqual(SplashBuild.inspecting(path: "/nonexistent/splash"), .unknown)
        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("llmenubar-plain-\(UUID().uuidString)")
        try Data("x".utf8).write(to: plain)
        addTeardownBlock { try? FileManager.default.removeItem(at: plain) }
        XCTAssertEqual(SplashBuild.inspecting(path: plain.path), .unknown)
    }

    func testASplashThatCannotListItsOptionsIsStillSplash() throws {
        let path = try makeExecutable("""
        #!/bin/sh
        if [ "$1" = "--version" ]; then echo "Splash 1.5.0"; exit 0; fi
        exit 1
        """)
        let build = SplashBuild.inspecting(path: path)
        XCTAssertEqual(build.identity, .splash(version: "1.5.0"))
        XCTAssertTrue(build.serveFlags.isEmpty)
        XCTAssertTrue(build.supports("--mmproj"))
    }

    func testDerivedStateReportsWhyTheExecutableIsRefused() throws {
        var config = ServerConfiguration.Config()
        config.splashPath = try makeExecutable("#!/bin/sh\necho 'Python 3.13'\n")
        config.huggingFaceModel = "a/b"
        XCTAssertEqual(SplashDerivedState.compute(for: config).splashIssue, "Choose splash, not another executable.")

        config.splashPath = "/nonexistent/splash"
        XCTAssertEqual(SplashDerivedState.compute(for: config).splashIssue, SplashLauncher.Issue.notAnExecutable.message)

        config.splashPath = try makeExecutable("#!/bin/sh\necho 'Splash 1.5.0'\n")
        XCTAssertNil(SplashDerivedState.compute(for: config).splashIssue)
    }

    func testFoldersAndEmptyAppsAreExplainedNotJustRefused() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-app-\(UUID().uuidString)")
        let app = directory.appendingPathComponent("Other.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }

        XCTAssertEqual(SplashDerivedState.inspectSplash(atPath: app.path).issue, SplashLauncher.Issue.appWithoutRuntime.message)
        XCTAssertEqual(SplashDerivedState.inspectSplash(atPath: directory.path).issue, SplashLauncher.Issue.folder.message)
        XCTAssertEqual(
            SplashDerivedState.inspectSplash(atPath: directory.appendingPathComponent("none").path).issue,
            SplashLauncher.Issue.notAnExecutable.message
        )
    }

    func testDerivedStateReadsTheLocalFiles() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-derived-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let model = directory.appendingPathComponent("m.gguf")
        try Data("GGUF....".utf8).write(to: model)
        let projector = directory.appendingPathComponent("mmproj.gguf")
        try Data("nope".utf8).write(to: projector)

        var config = ServerConfiguration.Config()
        config.modelSource = .local
        config.modelPath = model.path
        config.visionProjectorPath = projector.path
        config.draftModel = directory.appendingPathComponent("no-draft").path

        let state = SplashDerivedState.compute(for: config, inspecting: TestHost.stubInspection)
        XCTAssertNil(state.modelIssue)
        XCTAssertEqual(state.visionProjectorIssue, "That file is not a GGUF.")
        XCTAssertEqual(state.draftIssue, "Choose the folder of a DFlash2 draft.")

        config.languageOnly = true
        XCTAssertNil(SplashDerivedState.compute(for: config, inspecting: TestHost.stubInspection).visionProjectorIssue)

        config.modelSource = .huggingFace
        XCTAssertNotNil(config.validationErrors(derived: .compute(for: config, inspecting: TestHost.stubInspection))[.draftModel])
        config.draftModel = directory.path
        XCTAssertNil(config.validationErrors(derived: .compute(for: config, inspecting: TestHost.stubInspection))[.draftModel])
    }

    func testOnlyAnEngineWithTheOptionStoresCachedStatesApart() {
        let before = SplashBuild(identity: .splash(version: "1.6.1"), serveFlags: ["--model", "--state-format"])
        let after = SplashBuild(identity: .splash(version: "1.7.0"), serveFlags: ["--model", "--state-format", "--cached-states"])
        XCTAssertFalse(before.hasCachedStatesOption, "1.6.1 stores them in the recurrent state's format")
        XCTAssertTrue(after.hasCachedStatesOption)
        XCTAssertTrue(SplashBuild.unknown.hasCachedStatesOption, "an engine not inspected gets the benefit of the doubt")
    }

    func testUninspectedEngineGetsBenefitOfTheDoubtForWeightsOption() {
        let before = SplashBuild(identity: .splash(version: "1.7.3"), serveFlags: ["--model", "--state-format"])
        let after = SplashBuild(identity: .splash(version: "1.7.4"), serveFlags: ["--model", "--state-format", "--weights"])
        XCTAssertFalse(before.hasWeightsOption, "1.7.3 has no --weights option")
        XCTAssertTrue(after.hasWeightsOption)
        XCTAssertTrue(SplashBuild.unknown.hasWeightsOption, "an engine not inspected gets the benefit of the doubt")
    }
}
