// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

extension SettingsView {
    var memoryPane: some View {
        Form {
            paneIntro(
                "Memory",
                "The engine sizes memory and context automatically, up to the model's native window. Set a limit to leave room for other apps."
            )

            Section("Limits") {
                textRow(
                    "Memory limit",
                    text: $editor.draft.maxMemory,
                    field: .maxMemory,
                    prompt: "Auto",
                    note: "The most Metal memory the engine uses, such as 28G, up to the GPU limit less a small margin."
                )
                textRow(
                    "Context length",
                    text: $editor.draft.maxContext,
                    field: .maxContext,
                    prompt: "Auto",
                    note: NativeContextWindow.note(for: draft, derived: derived)
                )
                textRow(
                    "Free memory when idle",
                    text: $editor.draft.idleRelease,
                    field: .idleRelease,
                    prompt: "10m",
                    note: "How long without a request before the engine frees the model's memory; the next message loads it again. Use off to keep it, or a duration such as 30m."
                )
            }

            Section("Streaming from the SSD") {
                textRow(
                    "Expert memory",
                    text: $editor.draft.expertMemory,
                    field: .expertMemory,
                    prompt: "Auto",
                    note: "RAM for the routed experts of a mixture-of-experts model, such as 16G. The others are read from the SSD. Auto grows the store as memory allows and gives it back when other work needs it; a size fixes it. Use off to load every expert."
                )
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Expert file cache", selection: $editor.draft.expertFileCache) {
                        ForEach(ServerConfiguration.ExpertFileCache.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Text("Reads the streamed experts a decode step waits for through the macOS file cache, so an expert read before comes from memory instead of the SSD. Those pages are outside the memory limit and are dropped when memory is short. A read that finds no page can take longer than one from the SSD. The setting does nothing when every expert is in memory. Needs Splash 1.9.1 or later.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let error = validationErrors[.expertFileCache] {
                        validationLabel(error, for: .expertFileCache)
                    }
                }
                textRow(
                    "PLE table memory",
                    text: $editor.draft.pleMemory,
                    field: .pleMemory,
                    prompt: "Auto",
                    note: "RAM row cache of the PLE table of a Qwen3.8-Flash-Next or Qwen4-35B-A3B model, such as 2G. Use off to load the whole table."
                )
                VStack(alignment: .leading, spacing: 4) {
                    Picker("PLE file cache", selection: $editor.draft.pleFileCache) {
                        ForEach(ServerConfiguration.PLEFileCache.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Text("Reads the rows of a streamed PLE table through the macOS file cache, so a row read before comes from memory instead of the SSD. Those pages are outside the memory limit and are dropped when memory is short. On does it while memory is normal. Auto does it for an MLX checkpoint on a Mac of 48 GB or more, and is Splash 1.8.1's default; Splash 1.8.0 defaults to off. The setting does nothing when PLE table memory is off. Needs Splash 1.8.0 or later; Auto needs 1.8.1.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let error = validationErrors[.pleFileCache] {
                        validationLabel(error, for: .pleFileCache)
                    }
                }
                textRow(
                    "Sparse KV memory",
                    text: $editor.draft.sparseKVMemory,
                    field: .sparseKVMemory,
                    prompt: "Auto",
                    note: "RAM cache of the KV blocks of a block-sparse model whose KV is on the SSD, such as 1200M."
                )
            }

            Section("Precision") {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Weights", selection: $editor.draft.weights) {
                        ForEach(ServerConfiguration.Weights.allCases, id: \.self) {
                            Text($0.title(engineHasOption: derived.build.hasWeightsOption)).tag($0)
                        }
                    }
                    Text("How 16-bit weights load. The original default keeps them as the model's files store them. Auto compresses them to 8 bits, which saves memory and can decode faster, with slightly different output. Splash 1.7.3 and earlier choose by the kind of file.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let error = validationErrors[.weights] {
                        validationLabel(error, for: .weights)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Picker("KV cache", selection: $editor.draft.kvFormat) {
                        ForEach(ServerConfiguration.KVFormat.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .help("How the model keeps what it has read. 16-bit takes twice the memory. 4-bit (NVFP4) takes about 0.6 times the default, for Qwen4-35B-A3B only, on Splash 1.8.0 and later. 4-bit (INT4) is for Muse Glimmer only, on Splash 1.9.1 and later; its sliding windows stay 16-bit, so at short contexts it can take more memory than the default.")
                    if let error = validationErrors[.kvFormat] {
                        validationLabel(error, for: .kvFormat)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Recurrent state", selection: $editor.draft.stateFormat) {
                        ForEach(ServerConfiguration.StateFormat.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .help(derived.build.hasCachedStatesOption
                        ? "16-bit halves the state each running request holds."
                        : "16-bit halves each state, so memory and the SSD cache hold about twice as many.")
                    if let error = validationErrors[.stateFormat] {
                        validationLabel(error, for: .stateFormat)
                    }
                }
                if derived.build.hasCachedStatesOption || draft.cachedStates != .standard {
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("Cached states", selection: $editor.draft.cachedStates) {
                            ForEach(ServerConfiguration.CachedStates.allCases, id: \.self) {
                                Text($0.title(engineHasOption: derived.build.hasCachedStatesOption)).tag($0)
                            }
                        }
                        Text("8-bit stores about a quarter of an fp32 state in memory and on the SSD, and a restored state can differ at near ties. Exact keeps the Recurrent state precision, so a restore is exact.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if let error = validationErrors[.cachedStates] {
                            validationLabel(error, for: .cachedStates)
                        }
                    }
                } else {
                    // This engine keeps cached states as the Recurrent state
                    // above, so there is nothing to choose and no 8-bit default.
                    Text("This engine stores cached states in the Recurrent state precision. Splash 1.7.0 and later can store them as 8-bit codes.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Activations", selection: $editor.draft.activations) {
                        ForEach(ServerConfiguration.Activations.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Text("The model default is Auto, except for Inkling-2 on Splash 1.7.4 and later, Qwen4-35B-A3B on 1.7.6 and later and Muse Glimmer on 1.9.0 and later, where it is 16-bit. Auto rounds activations to 8 bits where the GPU multiplies them twice as fast (M5 and later) and keeps them 16-bit elsewhere. 16-bit keeps every activation 16-bit, for evaluations and parity.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let error = validationErrors[.activations] {
                        validationLabel(error, for: .activations)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Prefill on the GPU alone", isOn: $editor.draft.disableANE)
                        .help("Turns off the Neural Engine for long prompts on a dense model.")
                    if let error = validationErrors[.disableANE] {
                        validationLabel(error, for: .disableANE)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Recalibrate the Neural Engine", isOn: $editor.draft.recalibrateANE)
                        .help("Measures the Neural Engine's share of long prompts again at every start while this is on, instead of taking the one this Mac kept.")
                    if let error = validationErrors[.recalibrateANE] {
                        validationLabel(error, for: .recalibrateANE)
                    }
                }
            }
        }
    }

}
