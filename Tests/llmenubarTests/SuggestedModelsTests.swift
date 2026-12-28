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
        let muse = SuggestedModel.museGlimmer, mistral = SuggestedModel.mistral5Nano
        for version in ["1.9.3", "1.9.3-2-g705ad7ac", "1.10.0", "2.0.0"] {
            XCTAssertEqual(names(build(version)), [flash, mistral, qwen4, dense, muse, inkling, bonsai25, bonsai2], version)
        }
        for version in ["1.9.0", "1.9.0-2-g705ad7ac", "1.9.2", "1.9.2-5-g705ad7ac"] {
            XCTAssertEqual(names(build(version)), [flash, qwen4, dense, muse, inkling, bonsai25, bonsai2], version)
        }
        for version in ["1.7.6", "1.7.8", "1.7.6-2-g705ad7ac", "1.8.2", "1.8.2-5-g705ad7ac"] {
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
            "Mistral-5-Nano (48–96 GB)",
            "Qwen4-35B-A3B (32–64 GB)",
            "Qwen3.8 27B (24–64 GB)",
            "Muse-Glimmer-1.5-30B (32–48 GB)",
            "Inkling-2-Mini (24–48 GB)",
            "Ternary Bonsai 2.5 27B (24 GB)",
            "Ternary Bonsai 2 27B (24 GB)",
        ])
    }

    func testEveryQuantOfEachRepositoryIsListedOnce() {
        // Mistral 5 Nano's are Unsloth's six and the two files of other
        // repositories that Splash 1.9.3 suggests.
        XCTAssertEqual(SuggestedModel.all.map(\.quants.count), [12, 8, 22, 25, 14, 10, 1, 1])
        for model in SuggestedModel.all {
            XCTAssertEqual(Set(model.quants.map(\.variant)).count, model.quants.count, model.name)
            XCTAssertEqual(model.quants.map(\.heldGiB), model.quants.map(\.heldGiB).sorted(by: >), model.name)
        }
    }

    func testAQuantNeedsTheSmallestMacWhoseGPUHoldsItWithRoomToSpare() throws {
        let qwen4 = try model(SuggestedModel.qwen4)
        let expected: [(Int, String, String)] = [
            (32, "UD-IQ1_S", "UD-Q2_K_XL"), (36, "UD-IQ3_XXS", "UD-Q3_K_XL"),
            (48, "UD-IQ4_XS", "UD-Q6_K_XL"), (64, "Q8_0", "UD-Q8_K_XL"),
        ]
        for (memory, smallest, largest) in expected {
            let quants = qwen4.quants.filter { $0.memoryGB == memory }
            XCTAssertEqual(quants.last?.variant, smallest, "\(memory) GB")
            XCTAssertEqual(quants.first?.variant, largest, "\(memory) GB")
        }
        XCTAssertEqual(Set(qwen4.quants.map(\.memoryGB)), [32, 36, 48, 64])
        // A 24 GB Mac: 17.76 GiB for the GPU, 16.76 of it Splash's.
        XCTAssertEqual(SuggestedQuant("edge", 8.75).memoryGB, 24, "8.75 and 8 over fit in 16.76")
        XCTAssertEqual(SuggestedQuant("edge", 8.77).memoryGB, 32)
        // A size with no report takes its neighbours' share; any other size
        // the earlier rule.
        XCTAssertEqual(SuggestedQuant.gpuShareGiB(ofMacWith: 18), 13.32, accuracy: 0.001)
        XCTAssertEqual(SuggestedQuant.gpuShareGiB(ofMacWith: 36), 28.08, accuracy: 0.001)
        XCTAssertEqual(SuggestedQuant.gpuShareGiB(ofMacWith: 192), 161.28, accuracy: 0.001)
        XCTAssertEqual(SuggestedQuant.gpuShareGiB(ofMacWith: 128), 107.52)
        XCTAssertEqual(SuggestedQuant.gpuShareGiB(ofMacWith: 8), 8 * 2.0 / 3.0, accuracy: 0.001)
        let dense = try model(SuggestedModel.dense27B)
        XCTAssertEqual(dense.quants.first { $0.variant == "UD-Q5_K_M" }?.memoryGB, 36)
    }

    func testQuantsThatNeedMoreThanTheMacHasAreKeptApartNotDropped() throws {
        let qwen4 = try model(SuggestedModel.qwen4)
        let split = qwen4.quants(forMacWith: 48)
        XCTAssertEqual(split.fitting.first?.variant, "UD-Q6_K_XL")
        XCTAssertEqual(split.larger.map(\.variant), ["UD-Q8_K_XL", "Q8_0"])
        XCTAssertEqual(split.fitting.count + split.larger.count, qwen4.quants.count)
        let small = qwen4.quants(forMacWith: 16)
        XCTAssertTrue(small.fitting.isEmpty)
        XCTAssertEqual(small.larger, qwen4.quants)
    }

    func testSplashKeepsBackTheLargerOfOneGiBAndTwoPercent() {
        XCTAssertEqual(GPUMemory.splashMargin(ofWorkingSet: 10.67), 1)
        XCTAssertEqual(GPUMemory.splashMargin(ofWorkingSet: 107.52), 2.1504, accuracy: 1e-9)
        XCTAssertEqual(GPUMemory.splashBudget(ofWorkingSet: 107.52, physicalGiB: 128), 105.3696, accuracy: 1e-9)
        // A raised limit on a 64 GB Mac: automatically, Splash leaves 10% of
        // the Mac's memory unwired; an explicit limit is capped by the
        // working set alone.
        XCTAssertEqual(GPUMemory.splashBudget(ofWorkingSet: 61, physicalGiB: 64), 57.6, accuracy: 1e-9)
        XCTAssertEqual(GPUMemory.splashBudget(ofWorkingSet: 61, physicalGiB: 64, maxMemoryGiB: 60), 59.78, accuracy: 1e-9)
        XCTAssertEqual(GPUMemory.splashBudget(ofWorkingSet: 61, physicalGiB: 64, maxMemoryGiB: 28), 28)
        XCTAssertEqual(GPUMemory.maxMemoryGiB("28G")!, 28, accuracy: 1e-9)
        XCTAssertNil(GPUMemory.maxMemoryGiB(""))
        XCTAssertNil(GPUMemory.maxMemoryGiB("auto"))
        XCTAssertNil(GPUMemory.maxMemoryGiB("lots"))
        XCTAssertEqual(GPUMemory.text(107.52), "107.5")
    }

    func testTheGPULimitIsWhatASplashStartedNowWouldSee() {
        let metal: UInt64 = 115_448_725_504 // 107.52 GiB
        let raised: UInt64 = 125_829_120_000
        func limit(_ current: Int?, launch: Int?, read: Int?, _ bytes: UInt64?) -> Double? {
            GPUMemory.workingSetGiB(currentWiredLimitMB: current, launchWiredLimitMB: launch, metalRead: (read, bytes))
        }
        XCTAssertEqual(limit(0, launch: 0, read: 0, metal)!, 107.52, accuracy: 0.01)
        XCTAssertEqual(limit(120_000, launch: 0, read: 0, metal)!, 117.1875, accuracy: 1e-9, "a limit set after launch")
        XCTAssertEqual(limit(120_000, launch: 120_000, read: 120_000, raised)!, 117.1875, accuracy: 1e-9)
        XCTAssertNil(limit(0, launch: 120_000, read: 120_000, raised),
                     "a limit removed after launch: the default is not known")
        XCTAssertNil(limit(0, launch: 120_000, read: 0, raised),
                     "removed before Metal was asked here, but the app may have fixed the figure already")
        XCTAssertNil(limit(nil, launch: nil, read: nil, metal))
        XCTAssertNil(limit(0, launch: 0, read: 0, nil), "no GPU")
    }

    func testThisMacsSplitFollowsItsGPULimit() throws {
        let test = SuggestedModel(
            name: "Test", repository: "owner/test",
            quants: [SuggestedQuant("big", 98), SuggestedQuant("edge", 90), SuggestedQuant("small", 40)]
        )
        // 100 GiB: a budget of 98 GiB, which holds 90 with 8 to spare.
        let split = test.quants(forGPUWith: 100, physicalGiB: 128)
        XCTAssertEqual(split.fitting.map(\.variant), ["edge", "small"])
        XCTAssertEqual(split.larger.map(\.variant), ["big"])
        XCTAssertEqual(test.quants(forGPUWith: 99.9, physicalGiB: 128).fitting.map(\.variant), ["small"], "just below the edge")
        XCTAssertEqual(test.quants(forGPUWith: 120, physicalGiB: 128).larger, [], "a raised limit holds them all")

        let qwen4 = try model(SuggestedModel.qwen4)
        XCTAssertEqual(qwen4.quants(memoryGB: 48, gpuWorkingSetGiB: nil, physicalGiB: 48).larger,
                       qwen4.quants(forMacWith: 48).larger, "no GPU: the labels' rule")
        XCTAssertEqual(qwen4.quants(memoryGB: 48, gpuWorkingSetGiB: 107.52, physicalGiB: 128).larger, [])
    }

    func testAQuantOverSplashsAutomaticBudgetDoesNotFit() throws {
        let flashNext = try model(SuggestedModel.flashNext)
        let quant = try XCTUnwrap(flashNext.quants.first { $0.variant == "UD-IQ3_XXS" })
        // 61 GiB for the GPU on a 64 GB Mac: 57.6 GiB automatically.
        XCTAssertGreaterThan(quant.heldGiB + SuggestedQuant.spareGiB, 57.6)
        XCTAssertLessThan(quant.heldGiB + SuggestedQuant.spareGiB, 59.78)
        XCTAssertTrue(flashNext.quants(forGPUWith: 61, physicalGiB: 64).larger.contains(quant))
        XCTAssertTrue(flashNext.quants(forGPUWith: 61, physicalGiB: 64, maxMemoryGiB: 60).fitting.contains(quant),
                      "an explicit limit above the floor")
    }

    func testWithNoGPULimitTheMemoryLimitStillHolds() throws {
        let flashNext = try model(SuggestedModel.flashNext)
        XCTAssertEqual(flashNext.quants(memoryGB: 128, gpuWorkingSetGiB: 107.52, physicalGiB: 128, maxMemoryGiB: 28)
                           .fitting, [])
        XCTAssertEqual(flashNext.quants(memoryGB: 128, gpuWorkingSetGiB: nil, physicalGiB: 128, maxMemoryGiB: 28)
                           .fitting, [], "the fallback keeps the Memory limit")
        XCTAssertEqual(SuggestedModel.largerHeading(memoryGB: 128, gpuWorkingSetGiB: nil, physicalGiB: 128, maxMemoryGiB: 28),
                       "Tight or too big for the Memory limit of 28.0 GB")
        // Without a limit, the fallback splits as the labels do.
        for model in SuggestedModel.all {
            for memory in SuggestedQuant.macSizes {
                XCTAssertEqual(model.quants(memoryGB: memory, gpuWorkingSetGiB: nil, physicalGiB: Double(memory)).larger,
                               model.quants(forMacWith: memory).larger, "\(model.name), \(memory) GB")
            }
        }
    }

    func testTheHeadingAndHelpNameTheGPULimitWhenThereIsOne() {
        XCTAssertEqual(SuggestedModel.largerHeading(memoryGB: 64, gpuWorkingSetGiB: 61, physicalGiB: 64),
                       "Tight or too big for the engine's automatic limit of 57.6 GB")
        XCTAssertEqual(SuggestedModel.largerHeading(memoryGB: 64, gpuWorkingSetGiB: 61, physicalGiB: 64, maxMemoryGiB: 60),
                       "Tight or too big for this Mac's GPU limit of 61.0 GB", "a Memory limit replaces the cap")
        XCTAssertEqual(SuggestedModel.largerHeading(memoryGB: 128, gpuWorkingSetGiB: 107.52, physicalGiB: 128, maxMemoryGiB: 28),
                       "Tight or too big for the Memory limit of 28.0 GB")
        XCTAssertEqual(SuggestedModel.largerHeading(memoryGB: 128, gpuWorkingSetGiB: 107.52, physicalGiB: 128, maxMemoryGiB: 120),
                       "Tight or too big for this Mac's GPU limit of 107.5 GB", "a limit above the GPU's does not hold")
        XCTAssertEqual(SuggestedModel.largerHeading(memoryGB: 128, gpuWorkingSetGiB: 107.52, physicalGiB: 128),
                       "Tight or too big for this Mac's GPU limit of 107.5 GB")
        XCTAssertEqual(SuggestedModel.largerHeading(memoryGB: 128, gpuWorkingSetGiB: nil, physicalGiB: 128),
                       "Tight or too big for this Mac's 128 GB")
        XCTAssertEqual(SuggestedModel.menuHelp(memoryGB: 128, gpuWorkingSetGiB: 107.52),
                       "Each quantization with the Mac memory it needs. This Mac has 128 GB, of which macOS lets the GPU use 107.5 GB.")
        XCTAssertEqual(SuggestedModel.menuHelp(memoryGB: 16, gpuWorkingSetGiB: nil),
                       "Each quantization with the Mac memory it needs. This Mac has 16 GB.")
    }

    func testMenuTitlesNameTheQuantAndTheMemoryItNeeds() throws {
        let qwen4 = try model(SuggestedModel.qwen4)
        let quant = try XCTUnwrap(qwen4.quants.first { $0.variant == "UD-Q8_K_XL" })
        XCTAssertEqual(quant.menuTitle, "UD-Q8_K_XL, 64 GB")
        XCTAssertEqual(qwen4.modelID(quant), "unsloth/Qwen4-35B-A3B-GGUF:UD-Q8_K_XL")
        XCTAssertEqual(SuggestedModel.memoryGB(physicalMemory: 128 << 30), 128)
    }

    /// Mistral 5 Nano's list is its repository's GGUFs and, of two other
    /// repositories, the files Splash 1.9.3 suggests.
    func testMistral5NanoIsSuggestedForTheMacThatHoldsItWhole() throws {
        let mistral = try model(SuggestedModel.mistral5Nano)
        XCTAssertEqual(mistral.minimumSplash, SplashVersion(1, 9, 3))
        XCTAssertEqual(mistral.repository, "unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF")
        let own = "unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF:"
        XCTAssertEqual(
            mistral.quants.map(mistral.modelID),
            [
                "mlx-community/NemoChonk-Nano-95B-A7B-Preview-oQ4e-mtp",
                own + "UD-Q8_K_XL", own + "UD-Q4_K_XL", own + "UD-Q3_K_XL",
                own + "UD-IQ3_XXS", own + "UD-Q2_K_XL",
                "ISTA-DASLab/NemoChonk-Nano-95B-A7B-Preview-GSQ-RCO-GGUF:IQ3_XXS",
                own + "UD-IQ2_XXS",
            ]
        )
        XCTAssertEqual(mistral.quants.map(\.menuTitle), [
            "oQ4e-mtp (MLX), 96 GB", "UD-Q8_K_XL, 96 GB", "UD-Q4_K_XL, 96 GB", "UD-Q3_K_XL, 96 GB",
            "UD-IQ3_XXS, 64 GB", "UD-Q2_K_XL, 64 GB", "IQ3_XXS (ISTA-DASLab), 64 GB", "UD-IQ2_XXS, 48 GB",
        ])
        // Every file is a model of its own family, in a name the app reads as one.
        for quant in mistral.quants {
            XCTAssertTrue(ModelFamily.isMistral5(config(model: mistral.modelID(quant))), mistral.modelID(quant))
        }
    }

    /// Each Mac size is offered as fitting what it holds whole; Splash runs
    /// this model on less by streaming experts from the SSD, which no
    /// suggestion counts on.
    func testMistral5NanoFitsByMacSize() throws {
        let mistral = try model(SuggestedModel.mistral5Nano)
        let fitting = SuggestedQuant.macSizes.map { mistral.quants(forMacWith: $0).fitting.count }
        XCTAssertEqual(SuggestedQuant.macSizes, [16, 18, 24, 32, 36, 48, 64, 96, 128, 192, 256, 512])
        XCTAssertEqual(fitting, [0, 0, 0, 0, 0, 1, 4, 8, 8, 8, 8, 8])
    }

    private func config(model: String) -> ServerConfiguration.Config {
        var config = ServerConfiguration.Config()
        config.huggingFaceModel = model
        return config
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
