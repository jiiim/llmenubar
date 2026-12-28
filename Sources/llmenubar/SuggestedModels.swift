// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Foundation
import SwiftUI

/// One quantization of a suggested model.
struct SuggestedQuant: Equatable, Identifiable, Sendable {
    let variant: String
    /// What the quant holds in memory, in GiB: its GGUF files on Hugging Face,
    /// less the table that Splash reads from the SSD: the PLE table of Qwen4
    /// and Flash Next, whose size differs by quant, from 10.1 to 20.3 GiB in
    /// Qwen4's, and the token table of Mistral 5 Nano. Routed experts are
    /// counted, though Splash can read those from the SSD too where memory is
    /// short.
    let heldGiB: Double
    /// The whole model ID, where the quant is not a variant of its model's
    /// repository: a GGUF of another repository, or an MLX checkpoint, which
    /// `--model` takes without a variant. Nil for a variant of the repository.
    let model: String?

    init(_ variant: String, _ heldGiB: Double, model: String? = nil) {
        self.variant = variant
        self.heldGiB = heldGiB
        self.model = model
    }

    var id: String { variant }

    /// The memory sizes Macs come in, in GB as Apple names them.
    static let macSizes = [16, 18, 24, 32, 36, 48, 64, 96, 128, 192, 256, 512]

    /// What is left for the context, the draft, the vision projector and the
    /// rest of the engine.
    static let spareGiB = 8.0

    /// What the GPU may use of a Mac's memory by default on macOS 26 and
    /// later, in GiB, as Metal reports it on Macs of each size: from 74% at
    /// 16 GB to 91% at 512 GB. Gathered from llama.cpp logs and other reports
    /// in December 2026; some Macs report less.
    static let reportedGPUShareGiB: [Int: Double] = [
        16: 11.84, 24: 17.76, 32: 24.96, 48: 37.44, 64: 51.84,
        96: 77.76, 128: 107.52, 256: 222.72, 512: 464,
    ]

    /// Shares for the sizes with no report, estimated from their neighbours:
    /// 16 and 24 GB both report 74%, 32 and 48 GB both 78%, and 192 GB takes
    /// the lower of 128 GB's 84% and 256 GB's 87%.
    static let estimatedGPUShare: [Int: Double] = [18: 0.74, 36: 0.78, 192: 0.84]

    /// About what the GPU may use of a Mac's memory by default: the reported
    /// figure, else the estimate, else the rule of earlier macOS releases
    /// (two-thirds up to 32 GB, 75% above). It sizes the labels, which
    /// describe other Macs; this Mac's own split uses its measured limit.
    static func gpuShareGiB(ofMacWith size: Int) -> Double {
        if let reported = reportedGPUShareGiB[size] { return reported }
        if let share = estimatedGPUShare[size] { return Double(size) * share }
        return Double(size) * (size <= 32 ? 2.0 / 3.0 : 0.75)
    }

    /// The smallest Mac whose GPU holds the quant with `spareGiB` over, within
    /// what Splash budgets of it, so a label agrees with this Mac's split.
    var memoryGB: Int {
        Self.macSizes.first {
            GPUMemory.splashBudget(ofWorkingSet: Self.gpuShareGiB(ofMacWith: $0), physicalGiB: Double($0))
                >= heldGiB + Self.spareGiB
        } ?? Self.macSizes[Self.macSizes.count - 1]
    }

    /// `UD-Q6_K_XL, 64 GB`: the quant and the Mac memory it needs.
    var menuTitle: String { "\(variant), \(memoryGB) GB" }
}

/// Models offered by name on the setup window and the Model pane, each with
/// every quantization its repository has.
///
/// The list is short on purpose: the Qwen, Inkling, Muse Glimmer and
/// Mistral 5 Nano models Splash serves best, as Unsloth's GGUFs (and the
/// files Splash 1.9.3 suggests of Mistral 5 Nano), and Prism ML's ternary
/// Bonsai models. Anything else is typed in.
struct SuggestedModel: Equatable, Identifiable, Sendable {
    let name: String
    let repository: String
    /// The first Splash release that serves this model; the suggestion is
    /// hidden for an older or unknown engine.
    var minimumSplash: SplashVersion?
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

    /// What `--model` takes: `owner/repo:VARIANT`, or the quant's own ID.
    func modelID(_ quant: SuggestedQuant) -> String { quant.model ?? "\(repository):\(quant.variant)" }

    static let flashNext = "Qwen3.8 Flash Next"
    static let dense27B = "Qwen3.8 27B"
    static let qwen4 = "Qwen4-35B-A3B"
    static let inklingMini = "Inkling-2-Mini"
    static let museGlimmer = "Muse-Glimmer-1.5-30B"
    static let mistral5Nano = "Mistral-5-Nano"
    static let bonsai25 = "Ternary Bonsai 2.5 27B"
    static let bonsai2 = "Ternary Bonsai 2 27B"
    /// Splash 1.7.2 added Inkling-2-Mini.
    static let inklingRelease = SplashVersion(1, 7, 2)
    /// Splash 1.9.0 added Muse Glimmer 1.5.
    static let museGlimmerRelease = SplashVersion(1, 9, 0)
    /// Splash 1.9.3 added Mistral 5 Nano.
    static let mistral5NanoRelease = SplashVersion(1, 9, 3)
    /// Splash 1.7.6 added Qwen4-35B-A3B.
    static let qwen4Release = SplashVersion(1, 7, 6)
    /// Splash 1.7.5 added Ternary Bonsai 2.5.
    static let bonsai25Release = SplashVersion(1, 7, 5)

    // Largest model first. Every quantized GGUF of each repository, read from
    // Hugging Face on 2026-12-07 (Muse Glimmer's on 2026-12-19; Qwen4's,
    // re-uploaded, and Mistral 5 Nano's on 2026-12-28). Splash before 1.8.1 refuses a GGUF that is
    // mostly unquantized, so BF16 is left out, and of Bonsai's packings it
    // serves PQ2_0 alone.
    static let all: [SuggestedModel] = [
        .init(name: flashNext, repository: "unsloth/Qwen3.8-Flash-Next-GGUF", quants: [
            .init("Q8_0", 124.63), .init("UD-Q6_K_XL", 106.88), .init("UD-Q5_K_XL", 96.75),
            .init("UD-Q4_K_XL", 76.87), .init("UD-IQ4_XS", 60.42), .init("UD-Q3_K_XL", 56.50),
            .init("UD-IQ3_XXS", 51.06), .init("UD-Q2_K_XL", 47.29), .init("UD-IQ2_XS", 43.80),
            .init("UD-Q2_0", 38.88), .init("UD-IQ1_M", 36.51), .init("UD-IQ1_S", 35.00),
        ]),
        // Every GGUF of Unsloth's repository, and the two files of other
        // repositories that Splash 1.9.3 suggests: ISTA-DASLab's IQ3_XXS and
        // mlx-community's oQ4e, whose figure is its safetensors less the token
        // table. A Mac that holds only some of the experts streams the rest,
        // which Splash does for this model from 24 GB; the labels, as for
        // every model, are for the Mac that holds the quant whole.
        .init(name: mistral5Nano, repository: "unsloth/NemoChonk-Nano-95B-A7B-Preview-GGUF", minimumSplash: mistral5NanoRelease, quants: [
            .init("oQ4e-mtp (MLX)", 53.63, model: "mlx-community/NemoChonk-Nano-95B-A7B-Preview-oQ4e-mtp"),
            .init("UD-Q8_K_XL", 52.54), .init("UD-Q4_K_XL", 48.92), .init("UD-Q3_K_XL", 45.86),
            .init("UD-IQ3_XXS", 38.04), .init("UD-Q2_K_XL", 35.18),
            .init("IQ3_XXS (ISTA-DASLab)", 32.97, model: "ISTA-DASLab/NemoChonk-Nano-95B-A7B-Preview-GSQ-RCO-GGUF:IQ3_XXS"),
            .init("UD-IQ2_XXS", 24.50),
        ]),
        .init(name: qwen4, repository: "unsloth/Qwen4-35B-A3B-GGUF", minimumSplash: qwen4Release, quants: [
            .init("UD-Q8_K_XL", 38.79), .init("Q8_0", 35.61), .init("UD-Q6_K_XL", 28.36),
            .init("UD-Q6_K", 27.18), .init("UD-Q5_K_XL", 25.93), .init("UD-Q5_K_M", 25.16),
            .init("UD-Q5_K_S", 24.12), .init("UD-Q4_K_XL", 23.37), .init("UD-Q4_K_M", 22.04),
            .init("UD-Q4_K_S", 21.10), .init("UD-IQ4_NL", 20.10), .init("UD-IQ4_XS", 19.11),
            .init("UD-Q3_K_XL", 18.03), .init("UD-IQ3_S", 17.10), .init("UD-IQ3_XXS", 16.11),
            .init("UD-Q2_K_XL", 15.05), .init("UD-IQ2_M", 14.06), .init("UD-IQ2_S", 13.06),
            .init("UD-IQ2_XS", 12.11), .init("UD-IQ2_XXS", 11.55), .init("UD-IQ1_M", 10.68),
            .init("UD-IQ1_S", 9.66),
        ]),
        .init(name: dense27B, repository: "unsloth/Qwen3.8-27B-GGUF", quants: [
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
        .init(name: museGlimmer, repository: "unsloth/Muse-Glimmer-1.5-30B-GGUF", minimumSplash: museGlimmerRelease, quants: [
            .init("Q8_0", 27.58), .init("UD-Q6_K_XL", 24.44), .init("UD-Q5_K_XL", 20.28),
            .init("UD-Q5_K_L", 18.41), .init("UD-Q5_K_M", 17.88), .init("UD-Q4_K_XL", 14.61),
            .init("UD-IQ4_XS", 14.60), .init("UD-Q3_K_XL", 13.15), .init("UD-IQ3_M", 12.44),
            .init("UD-IQ3_XXS", 12.22), .init("UD-Q2_K_XL", 11.59), .init("UD-IQ2_M", 11.41),
            .init("UD-IQ2_XS", 10.72), .init("UD-IQ2_XXS", 10.00),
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
    /// may be too old for, is left out.
    static func available(build: SplashBuild) -> [SuggestedModel] {
        all.filter { model in model.minimumSplash.map { build.isAtLeast($0) } ?? true }
    }

    /// The quants split at what a Mac of `memoryGB` has: those it has the
    /// memory for, and those that need more. Both are offered.
    func quants(forMacWith memoryGB: Int) -> (fitting: [SuggestedQuant], larger: [SuggestedQuant]) {
        (quants.filter { $0.memoryGB <= memoryGB }, quants.filter { $0.memoryGB > memoryGB })
    }

    /// The quants split at Splash's budget on this Mac: a quant fits when it
    /// and `SuggestedQuant.spareGiB` fit in it.
    func quants(forGPUWith workingSetGiB: Double, physicalGiB: Double = GPUMemory.physicalGiB,
                maxMemoryGiB: Double? = nil) -> (fitting: [SuggestedQuant], larger: [SuggestedQuant]) {
        let budget = GPUMemory.splashBudget(ofWorkingSet: workingSetGiB, physicalGiB: physicalGiB,
                                            maxMemoryGiB: maxMemoryGiB)
        let fits: (SuggestedQuant) -> Bool = { $0.heldGiB + SuggestedQuant.spareGiB <= budget }
        return (quants.filter(fits), quants.filter { !fits($0) })
    }

    /// This Mac's split, with the Memory limit: by its GPU limit when it is
    /// known, else by the labels' figure for a Mac of its size, which splits
    /// as the labels do.
    func quants(memoryGB: Int, gpuWorkingSetGiB: Double?, physicalGiB: Double = GPUMemory.physicalGiB,
                maxMemoryGiB: Double? = nil) -> (fitting: [SuggestedQuant], larger: [SuggestedQuant]) {
        quants(forGPUWith: gpuWorkingSetGiB ?? SuggestedQuant.gpuShareGiB(ofMacWith: memoryGB),
               physicalGiB: physicalGiB, maxMemoryGiB: maxMemoryGiB)
    }

    /// The heading over the quants that need more than this Mac has: what
    /// holds Splash back, the Memory limit or, automatically, its cap at 90%
    /// of the Mac's memory; else the GPU limit, or the Mac's memory when that
    /// limit is not known.
    static func largerHeading(memoryGB: Int, gpuWorkingSetGiB: Double?, physicalGiB: Double = GPUMemory.physicalGiB,
                              maxMemoryGiB: Double? = nil) -> String {
        let workingSet = gpuWorkingSetGiB ?? SuggestedQuant.gpuShareGiB(ofMacWith: memoryGB)
        let recommended = workingSet - GPUMemory.splashMargin(ofWorkingSet: workingSet)
        if let limit = maxMemoryGiB {
            if limit < recommended {
                return "Tight or too big for the Memory limit of \(GPUMemory.text(limit)) GB"
            }
        } else if physicalGiB * 0.9 < recommended {
            return "Tight or too big for the engine's automatic limit of \(GPUMemory.text(physicalGiB * 0.9)) GB"
        }
        guard let gpu = gpuWorkingSetGiB else { return "Tight or too big for this Mac's \(memoryGB) GB" }
        return "Tight or too big for this Mac's GPU limit of \(GPUMemory.text(gpu)) GB"
    }

    /// The menu's help: what the labels mean and what this Mac has.
    static func menuHelp(memoryGB: Int, gpuWorkingSetGiB: Double?) -> String {
        let intro = "Each quantization with the Mac memory it needs."
        guard let gpu = gpuWorkingSetGiB else { return "\(intro) This Mac has \(memoryGB) GB." }
        return "\(intro) This Mac has \(memoryGB) GB, of which macOS lets the GPU use \(GPUMemory.text(gpu)) GB."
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
    /// The Memory limit (`--max-memory`) the suggestions are for; empty for
    /// auto.
    var maxMemory = ""
    /// The GPU limit, kept current: `sysctl iogpu.wired_limit_mb` can change
    /// it while the app runs, and the engine's next start uses the new one.
    /// The menu's content is not rebuilt when it opens, so the limit is read
    /// again when the pointer reaches the menu (before its tooltip or a
    /// click), when the app becomes active, and as any menu opens. Nothing
    /// polls: a closed Settings window is hidden, not destroyed, and a
    /// polling task would keep waking the app.
    @State private var gpu = GPUMemory.recommendedWorkingSetGiB()

    var body: some View {
        let memory = SuggestedModel.memoryGB()
        let limit = GPUMemory.maxMemoryGiB(maxMemory)
        Menu("Suggestions") {
            ForEach(SuggestedModel.available(build: build)) { suggestion in
                Menu(suggestion.menuTitle) {
                    let quants = suggestion.quants(memoryGB: memory, gpuWorkingSetGiB: gpu, maxMemoryGiB: limit)
                    buttons(for: quants.fitting, of: suggestion)
                    // Under a heading rather than greyed out: they can still
                    // be picked.
                    if !quants.larger.isEmpty {
                        Section(SuggestedModel.largerHeading(memoryGB: memory, gpuWorkingSetGiB: gpu, maxMemoryGiB: limit)) {
                            buttons(for: quants.larger, of: suggestion)
                        }
                    }
                }
            }
        }
        .fixedSize()
        .help(SuggestedModel.menuHelp(memoryGB: memory, gpuWorkingSetGiB: gpu))
        .onAppear { refreshGPULimit() }
        .onHover { inside in if inside { refreshGPULimit() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshGPULimit()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            refreshGPULimit()
        }
    }

    private func refreshGPULimit() {
        let now = GPUMemory.recommendedWorkingSetGiB()
        if now != gpu { gpu = now }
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
