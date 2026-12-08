// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import XCTest
@testable import llmenubar

final class SuggestedModelsTests: XCTestCase {
    private func build(_ version: String) -> SplashBuild {
        SplashBuild(identity: .splash(version: version), serveFlags: [])
    }

    private func names(_ build: SplashBuild) -> [String] {
        SuggestedModel.available(build: build).map(\.name)
    }

    private func model(_ name: String) throws -> SuggestedModel {
        try XCTUnwrap(SuggestedModel.all.first { $0.name == name })
    }

    func testTheModelsFollowTheEnginesRelease() {
        let flash = SuggestedModel.flashNext, qwen4 = SuggestedModel.qwen4
        let dense = SuggestedModel.dense27B, inkling = SuggestedModel.inklingMini
        let bonsai25 = SuggestedModel.bonsai25, bonsai2 = SuggestedModel.bonsai2
        for version in ["1.7.6", "1.7.8", "1.7.6-2-g705ad7ac", "1.10.0", "2.0.0"] {
            XCTAssertEqual(names(build(version)), [flash, qwen4, dense, inkling, bonsai25, bonsai2], version)
        }
        for version in ["1.7.5", "1.7.5-9-g705ad7ac"] {
            XCTAssertEqual(names(build(version)), [flash, dense, inkling, bonsai25, bonsai2], version)
        }
        XCTAssertEqual(names(build("1.7.2")), [flash, dense, inkling, bonsai2])
        // A build after 1.7.1 may come before 1.7.2.
        for version in ["1.6.1", "1.7.1", "1.7.1-42-g705ad7ac", "source checkout"] {
            XCTAssertEqual(names(build(version)), [flash, dense, bonsai2], version)
        }
        XCTAssertEqual(names(.unknown), [flash, dense, bonsai2])
        XCTAssertEqual(names(SplashBuild(identity: .notSplash, serveFlags: [])), [flash, dense, bonsai2])
    }

    func testTheModelsAreListedLargestFirst() {
        let largest = SuggestedModel.all.compactMap { $0.quants.map(\.heldGiB).max() }
        XCTAssertEqual(largest, largest.sorted(by: >))
    }

    func testAModelsTitleGivesTheMemoryItsQuantsNeed() {
        XCTAssertEqual(SuggestedModel.all.map(\.menuTitle), [
            "Qwen3.8 Flash Next (64–192 GB)",
            "Qwen4-35B-A3B (32–64 GB)",
            "Qwen3.8 27B (24–64 GB)",
            "Inkling-2-Mini (24–48 GB)",
            "Ternary Bonsai 2.5 27B (24 GB)",
            "Ternary Bonsai 2 27B (24 GB)",
        ])
    }

    func testEveryQuantOfEachRepositoryIsListedOnce() {
        XCTAssertEqual(SuggestedModel.all.map(\.quants.count), [12, 22, 25, 10, 1, 1])
        for model in SuggestedModel.all {
            XCTAssertEqual(Set(model.quants.map(\.variant)).count, model.quants.count, model.name)
            XCTAssertEqual(model.quants.map(\.heldGiB), model.quants.map(\.heldGiB).sorted(by: >), model.name)
        }
    }

    func testAQuantNeedsTheSmallestMacWhoseGPUHoldsItWithRoomToSpare() throws {
        let qwen4 = try model(SuggestedModel.qwen4)
        let expected: [(Int, String, String)] = [
            (32, "UD-IQ1_S", "UD-IQ2_S"), (36, "UD-IQ2_M", "UD-Q3_K_XL"),
            (48, "UD-IQ4_XS", "UD-Q6_K"), (64, "UD-Q6_K_XL", "UD-Q8_K_XL"),
        ]
        for (memory, smallest, largest) in expected {
            let quants = qwen4.quants.filter { $0.memoryGB == memory }
            XCTAssertEqual(quants.last?.variant, smallest, "\(memory) GB")
            XCTAssertEqual(quants.first?.variant, largest, "\(memory) GB")
        }
        XCTAssertEqual(Set(qwen4.quants.map(\.memoryGB)), [32, 36, 48, 64])
        XCTAssertEqual(SuggestedQuant("edge", 8).memoryGB, 24, "16 GiB of a 24 GB Mac holds 8 and 8 over")
        XCTAssertEqual(SuggestedQuant("edge", 8.01).memoryGB, 32)
    }

    func testQuantsThatNeedMoreThanTheMacHasAreKeptApartNotDropped() throws {
        let qwen4 = try model(SuggestedModel.qwen4)
        let split = qwen4.quants(forMacWith: 48)
        XCTAssertEqual(split.fitting.first?.variant, "UD-Q6_K")
        XCTAssertEqual(split.larger.map(\.variant), ["UD-Q8_K_XL", "Q8_0", "UD-Q6_K_XL"])
        XCTAssertEqual(split.fitting.count + split.larger.count, qwen4.quants.count)
        let small = qwen4.quants(forMacWith: 16)
        XCTAssertTrue(small.fitting.isEmpty)
        XCTAssertEqual(small.larger, qwen4.quants)
    }

    func testMenuTitlesNameTheQuantAndTheMemoryItNeeds() throws {
        let qwen4 = try model(SuggestedModel.qwen4)
        let quant = try XCTUnwrap(qwen4.quants.first { $0.variant == "UD-Q6_K_XL" })
        XCTAssertEqual(quant.menuTitle, "UD-Q6_K_XL, 64 GB")
        XCTAssertEqual(qwen4.modelID(quant), "unsloth/Qwen4-35B-A3B-GGUF:UD-Q6_K_XL")
        XCTAssertEqual(SuggestedModel.memoryGB(physicalMemory: 128 << 30), 128)
    }

    func testNoModelIsUnquantized() {
        // Splash refuses a GGUF that is mostly BF16, F16 or F32.
        for model in SuggestedModel.all {
            XCTAssertFalse(model.quants.contains { ["BF16", "F16", "F32"].contains($0.variant) }, model.name)
        }
    }

    func testEveryModelIDIsOneTheAppAccepts() {
        for model in SuggestedModel.all {
            for quant in model.quants {
                XCTAssertTrue(SplashModel.isModelID(model.modelID(quant)), model.modelID(quant))
            }
        }
    }
}

final class SuggestedLoopAdapterTests: XCTestCase {
    func testTheSuggestionsAreTheTwoAndThreePassFoldersAsTheEngineTakesThem() {
        XCTAssertEqual(
            SuggestedLoopAdapter.all.map(\.value),
            ["sliderforthewin/Looped-Qwen4-35B-A3B:mlx/default_t2", "sliderforthewin/Looped-Qwen4-35B-A3B:mlx/default_t3"]
        )
        XCTAssertEqual(SuggestedLoopAdapter.all.map(\.title), ["Two passes", "Three passes"])
        for suggestion in SuggestedLoopAdapter.all {
            XCTAssertTrue(SplashOptionValues.isHubLoopAdapter(suggestion.value), suggestion.value)
        }
    }

    func testTheyAreOfferedOnlyToAnEngineThatDownloadsAnAdapter() {
        let flags: Set<String> = ["--model", "--loop-adapter"]
        let older = SplashBuild(identity: .splash(version: "1.7.7"), serveFlags: flags)
        let newer = SplashBuild(identity: .splash(version: "1.7.8"), serveFlags: flags.union(["--strict-thinking"]))
        let unknown = SplashBuild(identity: .splash(version: "1.7.8"), serveFlags: [])
        XCTAssertFalse(SuggestedLoopAdapter.isOffered(by: older))
        XCTAssertTrue(SuggestedLoopAdapter.isOffered(by: newer))
        XCTAssertTrue(SuggestedLoopAdapter.isOffered(by: unknown), "an engine not inspected is given the benefit of the doubt")
    }
}

final class SplashInstallTests: XCTestCase {
    func testKindsFollowThePath() {
        XCTAssertEqual(SplashInstall.kind(ofPath: "/opt/homebrew/bin/splash"), .homebrew)
        XCTAssertEqual(SplashInstall.kind(ofPath: "/usr/local/bin/splash"), .homebrew)
        XCTAssertEqual(SplashInstall.kind(ofPath: "/Users/x/.local/bin/splash"), .command)
        XCTAssertEqual(SplashInstall.kind(ofPath: "/Applications/Splash.app"), .desktopApp)
        XCTAssertEqual(SplashInstall.kind(ofPath: "/Users/x/Applications/Splash.app"), .desktopApp)
    }

    func testTheInstallCommandAndReleasesPage() {
        XCTAssertEqual(SplashInstall.projectURL.absoluteString, "https://github.com/incoai/splash")
        XCTAssertEqual(SplashInstall.homebrewInstallCommand, "brew install incoai/tap/splash")
        XCTAssertEqual(SplashInstall.releasesURL.absoluteString, "https://github.com/incoai/splash/releases")
        XCTAssertEqual(
            SplashInstall.documentationURL.absoluteString,
            "https://github.com/incoai/splash/blob/main/README.md"
        )
    }
}
