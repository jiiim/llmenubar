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

    func testTheHelpDecidesWhetherTheKVCacheTakesMuseGlimmersFourBitFormat() {
        func build(_ version: String, _ choices: [String: Set<String>] = [:]) -> SplashBuild {
            SplashBuild(identity: .splash(version: version), serveFlags: ["--model", "--kv-format"], serveChoices: choices)
        }
        let withQ4: [String: Set<String>] = ["--kv-format": ["int8", "bf16", "nvfp4", "q4_gs32_zpf16"]]
        let without: [String: Set<String>] = ["--kv-format": ["int8", "bf16", "nvfp4"]]
        XCTAssertTrue(build("1.9.0-12-gabcdef0", withQ4).supportsQ4KV, "a build between releases that has it")
        XCTAssertTrue(build("1.9.1", withQ4).supportsQ4KV)
        XCTAssertFalse(build("1.9.0", without).supportsQ4KV)
        XCTAssertFalse(build("1.9.2", without).supportsQ4KV, "the list decides over the number")
        // No list: the release number stands for it.
        XCTAssertFalse(build("1.9.0").supportsQ4KV)
        XCTAssertFalse(build("1.9.0-12-gabcdef0").supportsQ4KV)
        XCTAssertTrue(build("1.9.1").supportsQ4KV)
        XCTAssertTrue(build("source checkout").supportsQ4KV, "a release not known is left to Splash")
        XCTAssertTrue(SplashBuild.unknown.supportsQ4KV)
        // The help of 1.9.1 lists it in braces, as the usage and the option do.
        let help = """
        usage: splash serve [--kv-format {int8,bf16,nvfp4,q4_gs32_zpf16}]
          --kv-format {int8,bf16,nvfp4,q4_gs32_zpf16}
                                target KV cache storage (default: int8)
          --expert-file-cache {off,on}
                                whether the reads of streamed experts
        """
        let choices = SplashBuild.parseServeChoices(fromHelp: help)
        XCTAssertEqual(choices["--kv-format"], ["int8", "bf16", "nvfp4", "q4_gs32_zpf16"])
        XCTAssertEqual(choices["--expert-file-cache"], ["off", "on"])
        XCTAssertTrue(SplashBuild.parseServeFlags(fromHelp: help).contains("--expert-file-cache"))
    }

    func testAQuantizedDraftComesWithSplash191() {
        func build(_ version: String) -> SplashBuild {
            SplashBuild(identity: .splash(version: version), serveFlags: ["--model", "--draft-model"])
        }
        XCTAssertFalse(build("1.9.0").supportsQuantizedDraft)
        XCTAssertFalse(build("1.9.0-12-gabcdef0").supportsQuantizedDraft, "a build before the release")
        XCTAssertFalse(build("1.6.1").supportsQuantizedDraft)
        XCTAssertTrue(build("1.9.1").supportsQuantizedDraft)
        XCTAssertTrue(build("source checkout").supportsQuantizedDraft, "a release not known is left to Splash")
        XCTAssertTrue(SplashBuild.unknown.supportsQuantizedDraft)
    }

    func testThePersistentCacheKeepsRepliesFromSplash192() {
        func build(_ version: String) -> SplashBuild {
            SplashBuild(identity: .splash(version: version), serveFlags: ["--model", "--persistent-cache"])
        }
        XCTAssertFalse(build("1.9.1").keepsReplies)
        XCTAssertTrue(build("1.9.2").keepsReplies)
        XCTAssertTrue(build("1.10.0").keepsReplies)
        XCTAssertTrue(build("source checkout").keepsReplies, "a release not known shows the warning")
        XCTAssertTrue(SplashBuild.unknown.keepsReplies)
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

    /// The part of Splash 1.9.0's help that states a limit.
    private static let help190 = """
    usage: splash serve [-h] --model OWNER/REPO[:VARIANT]
                        [--max-concurrent-requests REQUESTS]
                        [--decode-share SHARE] [--decode-gap MS]
                        [--gpu-share PERCENT]

    requests:
      --queue-size REQUESTS
                            requests admitted at once, running or waiting, at
                            least --max-concurrent-requests; more get 503
                            (default: auto, twice --max-concurrent-requests and at
                            least 32)
      --max-concurrent-requests REQUESTS
                            requests the engine runs at once, 1 to 64; more let
                            more clients be answered together, each slower, and
                            take memory for their states and arenas: where that
                            streams more of the weights or leaves less context
                            than four would, the start logs both, and /status
                            reports four's context; for 32 or more, --state-format
                            bf16 lets memory run more of them (default: 4)
      --decode-share SHARE  decode time owed per unit of prefill time while other
                            requests decode: higher keeps their output faster
                            (default: 0.5; 0 alternates one command each)
      --decode-gap MS       the longest a prompt's prefill runs at once while
                            other requests decode, in milliseconds from 1 to
                            30000: their wait between tokens stays within about it
                            and one decode cycle (default: 500)
      --gpu-share PERCENT   the share of the time the engine keeps the GPU at
                            work, 50 to 100: below 100 each command owes a pause
    """

    func testTheLimitsTheHelpStatesAreRead() {
        XCTAssertEqual(
            SplashBuild.parseServeRanges(fromHelp: Self.help190),
            ["--max-concurrent-requests": 1...64, "--decode-gap": 1...30_000]
        )
        let eight = """
          --max-concurrent-requests REQUESTS
                                requests the engine runs at once, 1 to 8; more let
          --decode-gap MS       the longest a prompt's prefill runs at once, in milliseconds from 1 to
                                30000: their wait
        """
        XCTAssertEqual(
            SplashBuild.parseServeRanges(fromHelp: eight),
            ["--max-concurrent-requests": 1...8, "--decode-gap": 1...30_000]
        )
        XCTAssertEqual(SplashBuild.parseServeRanges(fromHelp: "usage: splash serve [--decode-gap MS]"), [:])
        XCTAssertEqual(SplashBuild.parseServeRanges(fromHelp: ""), [:])
        XCTAssertEqual(
            SplashBuild.parseServeRanges(
                fromHelp: "  --decode-gap MS       the wait\n                        --max-memory is separate, from 1 to 30000\n"),
            ["--decode-gap": 1...30_000],
            "a wrapped line that starts like an option does not end the description"
        )
        XCTAssertEqual(
            SplashBuild.parseServeRanges(fromHelp: "  --decode-gap MS\n   from 9 to 3\n"), [:],
            "a range that runs backwards is no range"
        )
    }

    func testAnEnginesLimitsComeFromItsHelpThenItsRelease() {
        func build(_ version: String, ranges: [String: ClosedRange<Int>] = [:]) -> SplashBuild {
            SplashBuild(identity: .splash(version: version), serveFlags: ["--model"], serveRanges: ranges)
        }
        XCTAssertEqual(build("1.8.2").concurrentRequestRange, 1...8)
        XCTAssertEqual(build("1.8.1-12-gabcdef0").concurrentRequestRange, 1...8)
        XCTAssertEqual(build("1.9.0").concurrentRequestRange, 1...64)
        XCTAssertEqual(build("source checkout").concurrentRequestRange, 1...64, "a release not known is left to Splash")
        XCTAssertEqual(SplashBuild.unknown.concurrentRequestRange, 1...64)
        XCTAssertEqual(
            build("1.8.2", ranges: ["--max-concurrent-requests": 1...16]).concurrentRequestRange, 1...16,
            "the help decides over the release number"
        )
        XCTAssertEqual(build("1.9.0").decodeGapRange, 1...30_000)
        XCTAssertEqual(build("1.9.0", ranges: ["--decode-gap": 1...2_000]).decodeGapRange, 1...2_000)
    }

    func testAutoForTheRequestQueueComesWithSplash190() {
        func build(_ version: String) -> SplashBuild {
            SplashBuild(identity: .splash(version: version), serveFlags: ["--model", "--queue-size"])
        }
        XCTAssertFalse(build("1.8.2").supportsQueueSizeAuto)
        XCTAssertFalse(build("1.8.2-5-gabcdef0").supportsQueueSizeAuto, "a build before the release")
        XCTAssertTrue(build("1.9.0").supportsQueueSizeAuto)
        XCTAssertTrue(build("source checkout").supportsQueueSizeAuto, "a release not known is left to Splash")
        XCTAssertTrue(SplashBuild.unknown.supportsQueueSizeAuto)
        XCTAssertTrue(SplashBuild(identity: .splash(version: "1.9.0"), serveFlags: []).offlineChecksMatch)
        XCTAssertTrue(SplashBuild(identity: .splash(version: "1.9.1"), serveFlags: []).offlineChecksMatch)
        XCTAssertTrue(SplashBuild(identity: .splash(version: "1.9.2"), serveFlags: []).offlineChecksMatch)
        XCTAssertTrue(SplashBuild(identity: .splash(version: "1.9.3"), serveFlags: []).offlineChecksMatch)
        XCTAssertFalse(SplashBuild(identity: .splash(version: "1.9.4"), serveFlags: []).offlineChecksMatch, "a release not read")
        XCTAssertFalse(SplashBuild(identity: .splash(version: "1.9.2-3-gabcdef0"), serveFlags: []).offlineChecksMatch)
    }

    /// The help of Splash 1.9.3 states what `--queue-size` takes at most.
    func testTheRequestQueueTakesAtMost3000FromSplash193() {
        let help = """
        usage: splash serve [--queue-size REQUESTS]

          --max-request-size SIZE
                                maximum HTTP request body size, e.g. 128M (default:
                                128M); shared input budget is max(512M, twice this
                                limit)
          --queue-size REQUESTS
                                requests admitted at once, running or waiting, at
                                least --max-concurrent-requests and at most 3000;
                                more get 503 (default: auto, twice --max-concurrent-
                                requests and at least 32)
          --max-concurrent-requests REQUESTS
                                requests the engine runs at once, 1 to 64; at most 9
        """
        XCTAssertEqual(SplashBuild.parseServeMaximums(fromHelp: help), ["--queue-size": 3000])
        XCTAssertEqual(SplashBuild.parseServeMaximums(fromHelp: "usage: splash serve [--queue-size N]"), [:])
        XCTAssertEqual(SplashBuild.parseServeMaximums(fromHelp: ""), [:])
        func build(_ version: String, maximums: [String: Int] = [:]) -> SplashBuild {
            SplashBuild(identity: .splash(version: version), serveFlags: ["--queue-size"], serveMaximums: maximums)
        }
        XCTAssertNil(build("1.9.2").queueSizeMaximum, "the old engines took any number")
        XCTAssertNil(build("1.9.2-5-gabcdef0").queueSizeMaximum, "a build before the release")
        XCTAssertNil(build("1.6.1").queueSizeMaximum)
        XCTAssertEqual(build("1.9.3").queueSizeMaximum, 3000)
        XCTAssertEqual(build("1.10.0").queueSizeMaximum, 3000)
        XCTAssertNil(build("source checkout").queueSizeMaximum, "a release not known is left to Splash")
        XCTAssertNil(SplashBuild.unknown.queueSizeMaximum)
        XCTAssertEqual(
            build("1.9.2-5-gabcdef0", maximums: ["--queue-size": 3000]).queueSizeMaximum, 3000,
            "a build between releases that states the limit has it"
        )
        XCTAssertEqual(build("1.9.3", maximums: ["--queue-size": 4000]).queueSizeMaximum, 4000, "the help decides")
    }

    func testInspectingASplashReadsTheQueueLimitOfItsHelp() throws {
        let path = try makeExecutable("""
        #!/bin/sh
        if [ "$1" = "--version" ]; then echo "Splash 1.9.3"; exit 0; fi
        if [ "$1" = "serve" ] && [ "$2" = "--help" ]; then
            echo "  --queue-size REQUESTS"
            echo "                        requests admitted at once, at least --max-concurrent-requests"
            echo "                        and at most 3000; more get 503"
            exit 0
        fi
        exit 2
        """)
        XCTAssertEqual(SplashBuild.inspecting(path: path).serveMaximums, ["--queue-size": 3000])
    }

    /// From 1.9.3 a Qwen model takes a GGUF vision projector of Q8_0 weights
    /// where its repository has none of BF16, F32 or F16.
    func testQwenTakesAQ8ProjectorFromSplash193() {
        func precisions(_ version: String?) -> [SplashModel.GGUFProjectorPrecision] {
            (version.map { SplashBuild(identity: .splash(version: $0), serveFlags: []) } ?? .unknown).projectorPrecisions
        }
        for version in ["1.6.1", "1.7.8", "1.9.2", "1.9.2-5-gabcdef0"] {
            XCTAssertEqual(precisions(version), [.bf16, .f32, .f16], version)
        }
        for version in ["1.9.3", "1.10.0", "source checkout", nil] {
            XCTAssertEqual(precisions(version), [.bf16, .f32, .f16, .q8_0], version ?? "an engine not inspected")
        }
    }

    /// Splash 1.9.3 encrypts the SSD cache, the persistent one included.
    func testTheSSDCacheIsEncryptedFromSplash193() {
        func encrypts(_ version: String) -> Bool {
            SplashBuild(identity: .splash(version: version), serveFlags: []).encryptsCache
        }
        XCTAssertFalse(encrypts("1.9.2"))
        XCTAssertFalse(encrypts("1.9.2-9-gabcdef0"))
        XCTAssertTrue(encrypts("1.9.3"))
        XCTAssertTrue(encrypts("1.10.0"))
        XCTAssertFalse(encrypts("source checkout"), "a release not known keeps the warning")
        XCTAssertFalse(SplashBuild.unknown.encryptsCache)
    }

    /// Splash 1.9.2 makes `--activations auto` the default of Qwen4-35B-A3B
    /// and Muse Glimmer; only Inkling-2 keeps 16-bit.
    func testTheActivationsNoteFollowsTheEnginesDefault() {
        func note(_ version: String?) -> String {
            let build = version.map { SplashBuild(identity: .splash(version: $0), serveFlags: []) } ?? .unknown
            return ServerConfiguration.Activations.note(for: build)
        }
        let newest = "The model default is Auto, except for Inkling-2, where it is 16-bit."
        for version in ["1.9.2", "1.9.3", "2.0.0", "source checkout", nil] {
            XCTAssertTrue(note(version).hasPrefix(newest), version ?? "an engine not inspected")
            XCTAssertFalse(note(version).contains("Muse Glimmer"), version ?? "")
        }
        for version in ["1.7.6", "1.9.0", "1.9.1", "1.9.1-5-gabcdef0"] {
            let text = note(version)
            XCTAssertTrue(text.contains("Qwen4-35B-A3B on 1.7.6 to 1.9.1"), version)
            XCTAssertTrue(text.contains("Muse Glimmer on 1.9.0 and 1.9.1"), version)
            XCTAssertFalse(text.hasPrefix(newest), version)
        }
    }

    func testInspectingASplashReadsTheLimitsOfItsHelp() throws {
        let path = try makeExecutable("""
        #!/bin/sh
        if [ "$1" = "--version" ]; then echo "Splash 1.9.0"; exit 0; fi
        if [ "$1" = "serve" ] && [ "$2" = "--help" ]; then
            echo "  --max-concurrent-requests REQUESTS"
            echo "                        requests the engine runs at once, 1 to 64; more let"
            echo "  --decode-gap MS       in milliseconds from 1 to 30000: their wait"
            exit 0
        fi
        exit 2
        """)
        let build = SplashBuild.inspecting(path: path)
        XCTAssertEqual(build.serveRanges, ["--max-concurrent-requests": 1...64, "--decode-gap": 1...30_000])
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
