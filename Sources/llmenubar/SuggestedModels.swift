// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Foundation
import SwiftUI

/// Models offered by name on the setup window: for each model line, the best
/// known one for each memory size Macs come in, up to the memory this Mac
/// has.
///
/// The list is short on purpose: the Qwen and Inkling models Splash serves
/// best, as Unsloth's GGUFs. Anything else is typed in.
struct SuggestedModel: Equatable, Identifiable, Sendable {
    /// The menu section: the model line, whatever its version.
    let group: String
    let family: String
    let repository: String
    let variant: String
    /// The GGUF's size on disk in binary gigabytes (GiB, 2^30 bytes), shown
    /// with Apple's "GB" label.
    let sizeGiB: Double
    /// The Mac memory tier in binary gigabytes (GiB, 2^30 bytes), shown with
    /// Apple's "GB" label (as in "128 GB Mac"). A Mac with more memory is
    /// offered this model too, beside the better ones its own size has.
    let memoryTierGiB: Int
    /// The first Splash release that serves this model; the suggestion is
    /// hidden for an older or unknown engine.
    var minimumSplash: SplashVersion?
    /// The first Splash release that has a better model for this one's
    /// place; the suggestion is hidden from it on. An engine whose release is
    /// not known is offered it.
    var replacedIn: SplashVersion?

    var id: String { modelID }

    /// What `--model` takes: `owner/repo:VARIANT`.
    var modelID: String { "\(repository):\(variant)" }

    /// `UD-Q4_K_XL, 104 GB` (binary gigabytes with Apple's "GB" label).
    var detail: String { "\(variant), \(Int(sizeGiB.rounded())) GB" }

    /// `128 GB Mac: Qwen3.8 Flash Next, UD-Q4_K_XL, 104 GB` (binary gigabytes
    /// with Apple's "GB" label).
    var menuTitle: String { "\(memoryTierGiB) GB Mac: \(family), \(detail)" }

    static let qwen = "Qwen"
    static let inkling = "Inkling"

    static let flashNext = "Qwen3.8 Flash Next"
    static let dense27B = "Qwen3.8 27B"
    static let qwen4 = "Qwen4-35B-A3B"
    static let inklingMini = "Inkling-2-Mini"
    /// Splash 1.7.2 added Inkling-2-Mini, text only.
    static let inklingRelease = SplashVersion(1, 7, 2)
    /// Splash 1.7.3 added its images and suggests it to 24 GB Macs.
    static let inklingVisionRelease = SplashVersion(1, 7, 3)
    /// Splash 1.7.6 added Qwen4-35B-A3B.
    static let qwen4Release = SplashVersion(1, 7, 6)

    // Sizes are the sum of each variant's files on Hugging Face. Each model
    // leaves its tier at least a tenth over its size for the context and
    // macOS, except Qwen4-35B-A3B at 24 GB. Splash refuses a GGUF that is
    // mostly unquantized, so BF16 is never offered and the 256 GB model is
    // also the best for 512 GB. Each group has one model for each of its
    // tiers; Inkling-2-Mini's largest GGUF, UD-Q8_K_XL, is also the best for
    // every Mac above 48 GB. Splash 1.7.3 suggests Inkling-2-Mini's
    // UD-IQ3_XXS to 24 GB Macs, which 1.7.2 had not measured, and UD-Q4_K_M
    // from 36 GB.
    //
    // Qwen4-35B-A3B's UD-Q4_K_M is Splash 1.7.6's suggestion for every Mac
    // from 24 GB, though the file is larger than that memory: the engine
    // streams its experts and its 11.5 GB PLE table from the SSD. The tiers
    // above it hold UD-Q5_K_XL from 48 GB, the largest quant that keeps the
    // tenth free, and UD-Q6_K_XL from 64 GB. UD-Q8_K_XL's files would fit
    // there too, but without the PLE table its weights are about 9 GiB larger,
    // memory that long contexts need. Splash has measured and recommends only
    // UD-Q4_K_M. From Splash 1.7.6 these are the Qwen models for the Macs
    // below Flash Next's 96 GB; an older engine, or one whose release is not
    // known, is offered the Qwen3.8 27B models it served best instead.
    static let all: [SuggestedModel] = [
        .init(group: qwen, family: flashNext, repository: "unsloth/Qwen3.8-Flash-Next-GGUF", variant: "Q8_0", sizeGiB: 185.6, memoryTierGiB: 256),
        .init(group: qwen, family: flashNext, repository: "unsloth/Qwen3.8-Flash-Next-GGUF", variant: "UD-Q6_K_XL", sizeGiB: 157.5, memoryTierGiB: 192),
        .init(group: qwen, family: flashNext, repository: "unsloth/Qwen3.8-Flash-Next-GGUF", variant: "UD-Q4_K_XL", sizeGiB: 103.7, memoryTierGiB: 128),
        .init(group: qwen, family: flashNext, repository: "unsloth/Qwen3.8-Flash-Next-GGUF", variant: "UD-IQ3_XXS", sizeGiB: 77.9, memoryTierGiB: 96),
        .init(group: qwen, family: dense27B, repository: "unsloth/Qwen3.8-27B-GGUF", variant: "UD-Q8_K_XL", sizeGiB: 29.3, memoryTierGiB: 64, replacedIn: qwen4Release),
        .init(group: qwen, family: dense27B, repository: "unsloth/Qwen3.8-27B-GGUF", variant: "UD-Q6_K", sizeGiB: 20.5, memoryTierGiB: 48, replacedIn: qwen4Release),
        .init(group: qwen, family: dense27B, repository: "unsloth/Qwen3.8-27B-GGUF", variant: "UD-Q4_K_M", sizeGiB: 15.4, memoryTierGiB: 32, replacedIn: qwen4Release),
        .init(group: qwen, family: dense27B, repository: "unsloth/Qwen3.8-27B-GGUF", variant: "UD-IQ3_XXS", sizeGiB: 10.2, memoryTierGiB: 24, replacedIn: qwen4Release),
        .init(group: qwen, family: qwen4, repository: "unsloth/Qwen4-35B-A3B-GGUF", variant: "UD-Q6_K_XL", sizeGiB: 48.63, memoryTierGiB: 64, minimumSplash: qwen4Release),
        .init(group: qwen, family: qwen4, repository: "unsloth/Qwen4-35B-A3B-GGUF", variant: "UD-Q5_K_XL", sizeGiB: 40.23, memoryTierGiB: 48, minimumSplash: qwen4Release),
        .init(group: qwen, family: qwen4, repository: "unsloth/Qwen4-35B-A3B-GGUF", variant: "UD-Q4_K_M", sizeGiB: 32.77, memoryTierGiB: 24, minimumSplash: qwen4Release),
        .init(group: inkling, family: inklingMini, repository: "unsloth/Inkling-2-Mini-GGUF", variant: "UD-Q8_K_XL", sizeGiB: 21.3, memoryTierGiB: 48, minimumSplash: inklingRelease),
        .init(group: inkling, family: inklingMini, repository: "unsloth/Inkling-2-Mini-GGUF", variant: "UD-Q4_K_M", sizeGiB: 15.47, memoryTierGiB: 36, minimumSplash: inklingRelease),
        .init(group: inkling, family: inklingMini, repository: "unsloth/Inkling-2-Mini-GGUF", variant: "UD-IQ3_XXS", sizeGiB: 10.86, memoryTierGiB: 24, minimumSplash: inklingVisionRelease),
    ]

    /// The suggestions for a Mac with `physicalMemory` bytes and the engine
    /// `build`, the one for its own memory size first. A model the engine is
    /// too old for, or may be too old for, is left out, and so is one the
    /// engine has a better model for.
    static func available(
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
        build: SplashBuild
    ) -> [SuggestedModel] {
        let gibibytes = Double(physicalMemory) / Double(1 << 30)
        return all.filter { model in
            Double(model.memoryTierGiB) <= gibibytes + 0.5
                && (model.minimumSplash.map { build.isAtLeast($0) } ?? true)
                && !(model.replacedIn.map { build.isAtLeast($0) } ?? false)
        }
    }

    /// The suggestions of `available` by section, in the order the sections
    /// first appear in `all`, without the sections that have none.
    static func sections(
        physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
        build: SplashBuild
    ) -> [(title: String, models: [SuggestedModel])] {
        let models = available(physicalMemory: physicalMemory, build: build)
        var titles: [String] = []
        for model in models where !titles.contains(model.group) { titles.append(model.group) }
        return titles.map { title in (title, models.filter { $0.group == title }) }
    }

    /// `128 GB` (binary gigabytes, `physicalMemory / 2^30`, as Apple names memory).
    static func memoryDescription(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> String {
        "\(Int((Double(physicalMemory) / Double(1 << 30)).rounded())) GB"
    }
}

/// The suggestions as a menu that fills a model field. Hidden on a Mac too
/// small for any of them; the field still takes any model.
struct ModelSuggestionsMenu: View {
    @Binding var model: String
    /// The engine the suggestions are for.
    let build: SplashBuild

    var body: some View {
        let sections = SuggestedModel.sections(build: build)
        if !sections.isEmpty {
            Menu("Suggestions") {
                ForEach(sections, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.models) { suggestion in
                            Button(suggestion.menuTitle) { model = suggestion.modelID }
                        }
                    }
                }
            }
            .fixedSize()
            .help("The best known model for each memory size up to this Mac's \(SuggestedModel.memoryDescription())")
        }
    }
}

/// A looped Qwen4 adapter offered by name: one folder of the Looped
/// Qwen4-35B-A3B repository, which Splash 1.7.8 downloads. An older engine
/// takes a folder on this Mac only.
struct SuggestedLoopAdapter: Equatable, Identifiable, Sendable {
    let title: String
    /// The folder in the repository.
    let folder: String

    static let repository = "sliderforthewin/Looped-Qwen4-35B-A3B"

    var id: String { value }

    /// What `--loop-adapter` takes: `OWNER/REPO:FOLDER`.
    var value: String { "\(Self.repository):\(folder)" }

    /// Two passes generate faster; three make the most of the loop.
    static let all: [SuggestedLoopAdapter] = [
        .init(title: "Two passes", folder: "mlx/default_t2"),
        .init(title: "Three passes", folder: "mlx/default_t3"),
    ]

    /// Whether the engine downloads an adapter named by repository.
    static func isOffered(by build: SplashBuild) -> Bool { build.supportsHubLoopAdapter }
}

/// The adapters as a menu that fills the adapter field. The field still takes
/// a folder on this Mac, which an engine since 1.7.7 reads.
struct LoopAdapterSuggestionsMenu: View {
    @Binding var adapter: String
    let build: SplashBuild

    var body: some View {
        let offered = SuggestedLoopAdapter.isOffered(by: build)
        let current = adapter.trimmingCharacters(in: .whitespaces)
        Menu("Suggestions") {
            ForEach(SuggestedLoopAdapter.all) { suggestion in
                Button {
                    adapter = suggestion.value
                } label: {
                    if current == suggestion.value {
                        Label(suggestion.title, systemImage: "checkmark")
                    } else {
                        Text(suggestion.title)
                    }
                }
            }
        }
        .fixedSize()
        .disabled(!offered)
        .help(offered
            ? "A looped adapter from \(SuggestedLoopAdapter.repository), which the engine downloads"
            : "Needs Splash 1.7.8 or later. This engine takes an adapter folder on this Mac.")
    }
}
