// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import XCTest

@testable import llmenubar

final class SplashOptionValuesTests: XCTestCase {
    func testByteCountsFollowTheServerRules() {
        XCTAssertEqual(SplashOptionValues.byteCount("1"), 1)
        XCTAssertEqual(SplashOptionValues.byteCount("1024"), 1_024)
        XCTAssertEqual(SplashOptionValues.byteCount("28G"), 28 * 1_024 * 1_024 * 1_024)
        XCTAssertEqual(SplashOptionValues.byteCount("28g"), 28 * 1_024 * 1_024 * 1_024)
        XCTAssertEqual(SplashOptionValues.byteCount("28GB"), 28 * 1_024 * 1_024 * 1_024)
        XCTAssertEqual(SplashOptionValues.byteCount("28GiB"), 28 * 1_024 * 1_024 * 1_024)
        XCTAssertEqual(SplashOptionValues.byteCount("2.5G"), Decimal(2_684_354_560))
        XCTAssertEqual(SplashOptionValues.byteCount("512M"), 512 * 1_024 * 1_024)
        XCTAssertEqual(SplashOptionValues.byteCount("1200M"), 1_200 * 1_024 * 1_024)
        XCTAssertEqual(SplashOptionValues.byteCount("1.5K"), 1_536)
    }

    func testByteCountsRefuseWhatTheServerRefuses() {
        for text in ["", "0", "0G", "-1G", "G", "1.5", "1.5.2G", "1,5G", "28 G x", "1e3", "B", "28T", "auto",
                     "99999999999999999999G"] {
            XCTAssertNil(SplashOptionValues.byteCount(text), text)
        }
    }

    func testDurations() {
        XCTAssertEqual(SplashOptionValues.seconds("30m"), 1_800)
        XCTAssertEqual(SplashOptionValues.seconds("2h"), 7_200)
        XCTAssertEqual(SplashOptionValues.seconds("90s"), 90)
        XCTAssertEqual(SplashOptionValues.seconds("600"), 600)
        XCTAssertEqual(SplashOptionValues.seconds("0.5m"), 30)
        for text in ["", "0", "0m", "-5m", "m", "10x", "1d", "off", "1m30s"] {
            XCTAssertNil(SplashOptionValues.seconds(text), text)
        }
    }

    func testContextTokens() {
        XCTAssertEqual(SplashOptionValues.contextTokens("100K"), 102_400)
        XCTAssertEqual(SplashOptionValues.contextTokens("100k"), 102_400)
        XCTAssertEqual(SplashOptionValues.contextTokens("1M"), 1_000_000)
        XCTAssertEqual(SplashOptionValues.contextTokens("262144"), 262_144)
        XCTAssertEqual(SplashOptionValues.contextTokens("1010000"), 1_010_000)
        for text in ["", "0", "1048577", "1025K", "2M", "K", "1.5K", "-1", "auto", "99999999999999999999"] {
            XCTAssertNil(SplashOptionValues.contextTokens(text), text)
        }
    }

    func testTheContextCeilingIsThatOfTheEngine() {
        func build(_ version: String) -> SplashBuild { SplashBuild(identity: .splash(version: version), serveFlags: []) }
        let raised = ["1.7.6", "1.7.7", "1.8.0", "2.0.0", "1.7.6-2-g705ad7ac"].map(build)
        let earlier = ["1.6.1", "1.7.0", "1.7.5", "1.7.5-9-g705ad7ac"].map(build)
        let unknown: [SplashBuild] = [.unknown, build("source checkout"), SplashBuild(identity: .notSplash, serveFlags: [])]
        for engine in raised + unknown {
            XCTAssertEqual(SplashOptionValues.maximumContextTokens(for: engine), 1_048_576)
            XCTAssertEqual(SplashOptionValues.contextTokens("1024K", maximum: SplashOptionValues.maximumContextTokens(for: engine)), 1_048_576)
            XCTAssertEqual(SplashOptionValues.contextTokens("1048576", maximum: SplashOptionValues.maximumContextTokens(for: engine)), 1_048_576)
            XCTAssertEqual(SplashOptionValues.cacheHistorySpacing("987K", maximum: SplashOptionValues.maximumContextTokens(for: engine)), 1_010_688)
            XCTAssertNil(SplashOptionValues.contextTokens("1048577", maximum: SplashOptionValues.maximumContextTokens(for: engine)))
            XCTAssertNil(SplashOptionValues.cacheHistorySpacing("2M", maximum: SplashOptionValues.maximumContextTokens(for: engine)))
        }
        for engine in earlier {
            XCTAssertEqual(SplashOptionValues.maximumContextTokens(for: engine), 1_010_000)
            XCTAssertEqual(SplashOptionValues.contextTokens("1010000", maximum: SplashOptionValues.maximumContextTokens(for: engine)), 1_010_000)
            XCTAssertEqual(SplashOptionValues.cacheHistorySpacing("986K", maximum: SplashOptionValues.maximumContextTokens(for: engine)), 1_009_664)
            for text in ["987K", "1010001", "1024K", "1048576"] {
                XCTAssertNil(SplashOptionValues.contextTokens(text, maximum: SplashOptionValues.maximumContextTokens(for: engine)), text)
                XCTAssertNil(SplashOptionValues.cacheHistorySpacing(text, maximum: SplashOptionValues.maximumContextTokens(for: engine)), text)
            }
        }
    }

    func testCacheHistorySpacing() {
        XCTAssertEqual(SplashOptionValues.cacheHistorySpacing("4K"), 4_096)
        XCTAssertEqual(SplashOptionValues.cacheHistorySpacing("4096"), 4_096)
        XCTAssertEqual(SplashOptionValues.cacheHistorySpacing("8k"), 8_192)
        XCTAssertEqual(SplashOptionValues.cacheHistorySpacing("16K"), 16_384)
        XCTAssertEqual(SplashOptionValues.cacheHistorySpacing("986K"), 1_009_664)
        XCTAssertEqual(SplashOptionValues.cacheHistorySpacing("1M"), 1_000_000)
        XCTAssertEqual(SplashOptionValues.cacheHistorySpacing("1010000"), 1_010_000)
        XCTAssertEqual(SplashOptionValues.cacheHistorySpacing("1048576"), 1_048_576)
        for text in ["", "0", "4095", "3K", "1048577", "2M", "K", "1.5K", "-4K", "auto",
                     "99999999999999999999"] {
            XCTAssertNil(SplashOptionValues.cacheHistorySpacing(text), text)
        }
    }

    func testWholeNumbersAndDecimals() {
        XCTAssertEqual(SplashOptionValues.wholeNumber("0"), 0)
        XCTAssertEqual(SplashOptionValues.wholeNumber("32"), 32)
        XCTAssertNil(SplashOptionValues.wholeNumber("-1"))
        XCTAssertNil(SplashOptionValues.wholeNumber("1.5"))
        XCTAssertNil(SplashOptionValues.wholeNumber(""))
        XCTAssertEqual(SplashOptionValues.nonnegativeDecimal("0.5"), 0.5)
        XCTAssertEqual(SplashOptionValues.nonnegativeDecimal("0"), 0)
        XCTAssertEqual(SplashOptionValues.nonnegativeDecimal("2"), 2)
        XCTAssertNil(SplashOptionValues.nonnegativeDecimal("-0.5"))
        XCTAssertNil(SplashOptionValues.nonnegativeDecimal("nan"))
        XCTAssertNil(SplashOptionValues.nonnegativeDecimal("inf"))
        XCTAssertNil(SplashOptionValues.nonnegativeDecimal("1,5"))
        for text in ["+0.5", "1e-1", ".5", "5e-1", "1_0.5"] {
            XCTAssertNotNil(SplashOptionValues.nonnegativeDecimal(text), text)
        }
        for text in ["+5", "1_0", "0", " 7 "] {
            XCTAssertNotNil(SplashOptionValues.nonnegativeInteger(text), text)
        }
        for text in ["-1", "1.5", "", "1__0"] {
            XCTAssertNil(SplashOptionValues.nonnegativeInteger(text), text)
        }
        XCTAssertNotNil(SplashOptionValues.nonnegativeInteger("1" + String(repeating: "0", count: 4_299)))
        XCTAssertNil(SplashOptionValues.nonnegativeInteger("1" + String(repeating: "0", count: 4_300)),
                     "Python reads at most 4300 digits")
    }

    func testAutoIsRecognizedInAnyCase() {
        XCTAssertTrue(SplashOptionValues.isAuto("auto"))
        XCTAssertTrue(SplashOptionValues.isAuto(" AUTO "))
        XCTAssertFalse(SplashOptionValues.isAuto("automatic"))
    }

    func testListsAreSplitAtCommasAndTrimmed() {
        XCTAssertEqual(SplashOptionValues.items("a, b ,, c"), ["a", "b", "c"])
        XCTAssertEqual(SplashOptionValues.items(""), [])
        XCTAssertEqual(SplashOptionValues.items(" , "), [])
    }

    func testModelAliases() {
        for name in ["gpt-4o", "my/model", "qwen:27b", "a.b", "-local", "-x", "--model", "-"] {
            XCTAssertTrue(SplashOptionValues.isModelAlias(name), name)
        }
        for name in ["", "has space", "a?b", "a#b", "a%b", "a\\b", "/x", "x/", "a//b", ".", "..", "a/../b", "tab\tname"] {
            XCTAssertFalse(SplashOptionValues.isModelAlias(name), name)
        }
    }

    func testOrigins() {
        for origin in ["*", "http://localhost:3000", "https://example.com", "tauri://localhost", "app+x://host", "http://[::1]:8000", "https://[1:2:3:4:5:6:7:8]", "https://[::ffff:1.2.3.4]", "https://[2001:db8::1]:8443", "http://a.example:65535"] {
            XCTAssertTrue(SplashOptionValues.isOrigin(origin), origin)
        }
        for origin in ["", "localhost", "http://", "http://a/b", "://x", "http://a b", "1http://x", "http://a?x=1", "http://a#f", "http://u@a", "http://*.a.com", "http://a:", "http://a:port", "http://a:70000", "http://a:1:2", "http://[::1", "https://[oops]", "https://[1:2]", "https://[:::]", "https://[1::2::3]", "https://[1:2:3:4:5:6:7:8:9]", "https://[12345::1]", "https://[]", "https://[1.2.3.4]", "http://[::1]x", "http://:80", "http://é.example"] {
            XCTAssertFalse(SplashOptionValues.isOrigin(origin), origin)
        }
    }

    func testAboveZeroRequirementShowsTheBoundItEnforces() {
        XCTAssertEqual(SplashOptionValues.SamplingRule.aboveZero(upTo: 1).requirement, "a number above 0 and up to 1")
        XCTAssertEqual(SplashOptionValues.SamplingRule.aboveZero(upTo: 10).requirement, "a number above 0 and up to 10")
        XCTAssertEqual(SplashOptionValues.SamplingRule.aboveZero(upTo: 2.5).requirement, "a number above 0 and up to 2.5")
        XCTAssertEqual(
            SplashOptionValues.SamplingRule.aboveZero(upTo: Double(Float.greatestFiniteMagnitude)).requirement,
            "a number above 0 and up to 3.4028235e38"
        )
    }
}
