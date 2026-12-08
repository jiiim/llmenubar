// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Foundation
import SwiftUI

/// One quantization of a suggested model.
struct SuggestedQuant: Equatable, Identifiable, Sendable {
    let variant: String
    /// What the quant holds in memory, in GiB: its GGUF files on Hugging Face,
    /// less the PLE table that Splash reads from the SSD.
    let heldGiB: Double

    init(_ variant: String, _ heldGiB: Double) {
        self.variant = variant
        self.heldGiB = heldGiB
    }

    var id: String { variant }

    /// The memory sizes Macs come in, in GB as Apple names them.
    static let macSizes = [16, 18, 24, 32, 36, 48, 64, 96, 128, 192, 256, 512]

    /// What is left for the context, the draft, the vision projector and the
    /// rest of the engine.
    static let spareGiB = 8.0

    /// About what the GPU may use of a Mac's memory by default.
    static func gpuShareGiB(ofMacWith size: Int) -> Double {
        Double(size) * (size <= 32 ? 2.0 / 3.0 : 0.75)
    }

    /// The smallest Mac whose GPU holds the quant with `spareGiB` over.
    var memoryGB: Int {
        Self.macSizes.first { Self.gpuShareGiB(ofMacWith: $0) >= heldGiB + Self.spareGiB }
            ?? Self.macSizes[Self.macSizes.count - 1]
    }

    /// `UD-Q6_K_XL, 64 GB`: the quant and the Mac memory it needs.
    var menuTitle: String { "\(variant), \(memoryGB) GB" }
}

/// Models offered by name on the setup window and the Model pane, each with
/// every quantization its repository has.
///
/// The list is short on purpose: the Qwen and Inkling models Splash serves
/// best, as Unsloth's GGUFs, and Prism ML's ternary Bonsai models. Anything
/// else is typed in.
struct SuggestedModel: Equatable, Identifiable, Sendable {
    let name: String
    let repository: String
    /// The first Splash release that serves this model; the suggestion is
    /// hidden for an older or unknown engine.
    var minimumSplash: SplashVersion?
    /// The first Splash release that has a better model for this one's
    /// place; the suggestion is hidden from it on. An engine whose release is
    /// not known is offered it.
    var replacedIn: SplashVersion?
    /// Largest first.
    let quants: [SuggestedQuant]

    var id: String { repository }

    /// `Qwen4-35B-A3B (32–64 GB)`: the name, and the Mac memory its smallest
    /// to its largest quant needs.
    var menuTitle: String {
        let sizes = quants.map(\.memoryGB)
        guard let low = sizes.min(), let high = sizes.max() else { return name }
        return low == high ? "\(name) (\(low) GB)" : "\(name) (\(low)–\(high) GB)"
    }

    /// What `--model` takes: `owner/repo:VARIANT`.
    func modelID(_ quant: SuggestedQuant) -> String { "\(repository):\(quant.variant)" }

    static let flashNext = "Qwen3.8 Flash Next"
    static let dense27B = "Qwen3.8 27B"
    static let qwen4 = "Qwen4-35B-A3B"
    static let inklingMini = "Inkling-2-Mini"
    static let bonsai25 = "Ternary Bonsai 2.5 27B"
    static let bonsai2 = "Ternary Bonsai 2 27B"
    /// Splash 1.7.2 added Inkling-2-Mini.
    static let inklingRelease = SplashVersion(1, 7, 2)
    /// Splash 1.7.6 added Qwen4-35B-A3B.
    static let qwen4Release = SplashVersion(1, 7, 6)
    /// Splash 1.7.5 added Ternary Bonsai 2.5.
    static let bonsai25Release = SplashVersion(1, 7, 5)

    // Largest model first. Every quantized GGUF of each repository, read from
    // Hugging Face on 2026-12-07. Splash refuses a GGUF that is mostly
    // unquantized, so BF16 is left out, and of Bonsai's packings it serves
    // PQ2_0 alone. Qwen4-35B-A3B takes Qwen3.8 27B's place from Splash 1.7.6;
    // an older engine, or one whose release is not known, is offered the 27B.
    static let all: [SuggestedModel] = [
        .init(name: flashNext, repository: "unsloth/Qwen3.8-Flash-Next-GGUF", quants: [
            .init("Q8_0", 124.63), .init("UD-Q6_K_XL", 106.88), .init("UD-Q5_K_XL", 96.75),
            .init("UD-Q4_K_XL", 76.87), .init("UD-IQ4_XS", 60.42), .init("UD-Q3_K_XL", 56.50),
            .init("UD-IQ3_XXS", 51.06), .init("UD-Q2_K_XL", 47.29), .init("UD-IQ2_XS", 43.80),
            .init("UD-Q2_0", 38.88), .init("UD-IQ1_M", 36.51), .init("UD-IQ1_S", 35.00),
        ]),
        .init(name: qwen4, repository: "unsloth/Qwen4-35B-A3B-GGUF", minimumSplash: qwen4Release, quants: [
            .init("UD-Q8_K_XL", 37.75), .init("Q8_0", 35.61), .init("UD-Q6_K_XL", 28.36),
            .init("UD-Q6_K", 27.18), .init("UD-Q5_K_XL", 25.93), .init("UD-Q5_K_M", 25.16),
            .init("UD-Q5_K_S", 24.12), .init("UD-Q4_K_XL", 23.02), .init("UD-Q4_K_M", 22.04),
            .init("UD-Q4_K_S", 21.10), .init("UD-IQ4_NL", 20.10), .init("UD-IQ4_XS", 19.11),
            .init("UD-Q3_K_XL", 18.03), .init("UD-IQ3_S", 17.03), .init("UD-IQ3_XXS", 16.03),
            .init("UD-Q2_K_XL", 15.05), .init("UD-IQ2_M", 14.06), .init("UD-IQ2_S", 13.06),
            .init("UD-IQ2_XS", 12.06), .init("UD-IQ2_XXS", 11.06), .init("UD-IQ1_M", 10.08),
            .init("UD-IQ1_S", 9.08),
        ]),
        .init(name: dense27B, repository: "unsloth/Qwen3.8-27B-GGUF", replacedIn: qwen4Release, quants: [
            .init("UD-Q8_K_XL", 29.30), .init("Q8_0", 27.05), .init("UD-Q8_K_L", 26.12),
            .init("UD-Q6_K_XL", 23.56), .init("UD-Q6_K_L", 22.52), .init("UD-Q6_K_M", 21.50),
            .init("UD-Q6_K", 20.47), .init("UD-Q5_K_XL", 19.54), .init("UD-Q5_K_M", 18.51),
            .init("UD-Q5_K_S", 17.48), .init("UD-Q4_K_XL", 16.45), .init("Q4_1", 16.34),
            .init("UD-Q4_K_M", 15.43), .init("Q4_0", 14.95), .init("UD-Q4_K_S", 14.30),
            .init("UD-IQ4_XS", 13.37), .init("UD-Q3_K_XL", 12.24), .init("UD-IQ3_S", 11.21),
            .init("UD-IQ3_XXS", 10.18), .init("UD-Q2_K_XL", 9.27), .init("UD-IQ2_S", 7.84),
            .init("UD-IQ2_XS", 7.10), .init("UD-IQ2_XXS", 6.71), .init("UD-IQ1_M", 6.27),
            .init("UD-IQ1_S", 5.77),
        ]),
        .init(name: inklingMini, repository: "unsloth/Inkling-2-Mini-GGUF", minimumSplash: inklingRelease, quants: [
            .init("UD-Q8_K_XL", 21.30), .init("UD-Q4_K_XL", 16.42), .init("UD-Q4_K_M", 15.47),
            .init("UD-IQ4_XS", 14.65), .init("UD-Q3_K_XL", 12.70), .init("UD-IQ3_XXS", 10.86),
            .init("UD-Q2_K_XL", 8.51), .init("UD-IQ2_XXS", 7.90), .init("UD-IQ1_M", 7.47),
            .init("UD-IQ1_S", 7.23),
        ]),
        .init(name: bonsai25, repository: "prism-ml/Ternary-Bonsai-2.5-27B-GGUF", minimumSplash: bonsai25Release, quants: [
            .init("PQ2_0", 6.76),
        ]),
        .init(name: bonsai2, repository: "prism-ml/Ternary-Bonsai-2-27B-gguf", quants: [
            .init("PQ2_0", 6.71),
        ]),
    ]

    /// The models for the engine `build`. One the engine is too old for, or
    /// may be too old for, is left out, and so is one the engine has a better
    /// model for.
    static func available(build: SplashBuild) -> [SuggestedModel] {
        all.filter { model in
            (model.minimumSplash.map { build.isAtLeast($0) } ?? true)
                && !(model.replacedIn.map { build.isAtLeast($0) } ?? false)
        }
    }

    /// The quants split at what a Mac of `memoryGB` has: those it has the
    /// memory for, and those that need more. Both are offered.
    func quants(forMacWith memoryGB: Int) -> (fitting: [SuggestedQuant], larger: [SuggestedQuant]) {
        (quants.filter { $0.memoryGB <= memoryGB }, quants.filter { $0.memoryGB > memoryGB })
    }

    /// This Mac's memory in GB, as Apple names it.
    static func memoryGB(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Int {
        Int((Double(physicalMemory) / Double(1 << 30)).rounded())
    }
}

/// The suggestions as a menu that fills a model field, one submenu a model.
struct ModelSuggestionsMenu: View {
    @Binding var model: String
    /// The engine the suggestions are for.
    let build: SplashBuild

    var body: some View {
        let memory = SuggestedModel.memoryGB()
        Menu("Suggestions") {
            ForEach(SuggestedModel.available(build: build)) { suggestion in
                Menu(suggestion.menuTitle) {
                    let quants = suggestion.quants(forMacWith: memory)
                    buttons(for: quants.fitting, of: suggestion)
                    // Under a heading rather than greyed out: they can still
                    // be picked.
                    if !quants.larger.isEmpty {
                        Section("Tight or too big for this Mac's \(memory) GB") {
                            buttons(for: quants.larger, of: suggestion)
                        }
                    }
                }
            }
        }
        .fixedSize()
        .help("Each quantization with the Mac memory it needs. This Mac has \(memory) GB.")
    }

    private func buttons(for quants: [SuggestedQuant], of suggestion: SuggestedModel) -> some View {
        ForEach(quants) { quant in
            Button(quant.menuTitle) { model = suggestion.modelID(quant) }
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
