// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

extension SettingsView {
    var requestsPane: some View {
        Form {
            paneIntro(
                "Requests",
                "What the engine does with a request: how much it thinks, the limits requests meet, and how it shares time between them."
            )

            Section("Thinking") {
                Picker("Thinking", selection: $editor.draft.reasoningEffort) {
                    ForEach(ServerConfiguration.ReasoningEffort.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .help("How much the model thinks.")
                Picker("Applies to", selection: $editor.draft.reasoningScope) {
                    ForEach(ServerConfiguration.ReasoningScope.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(editor.draft.reasoningEffort == .modelDefault)
                .help("A request that sets its own effort keeps it, unless this is Every request.")
                if editor.draft.reasoningEffort != .modelDefault, editor.draft.reasoningScope == .everyRequest {
                    Text("Every request thinks at this effort, whatever the client asks. Off stops thinking for clients that ask for it on every turn. A model that decides for itself whether to think, such as Flint, does not start with this.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if ![.modelDefault, .off, .low, .high, .max].contains(editor.draft.reasoningEffort),
                   ModelFamily.isMistral5(draft, localIdentity: derived.localModelIdentity) {
                    Text("Mistral 5 Nano has Low, High (its default) and Max. Splash takes Minimal as Low, Medium as High and Extra high as Max.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if editor.draft.reasoningEffort == .off,
                   ModelFamily.isMuseGlimmer(draft, localIdentity: derived.localModelIdentity) {
                    Text("Muse Glimmer has no setting that turns thinking off. Splash 1.9.3 and later run it at Low for Off. A Thinking tokens limit of 0 still does without.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if editor.draft.reasoningEffort == .off,
                   ModelFamily.isMistral5(draft, localIdentity: derived.localModelIdentity) {
                    Text("Mistral 5 Nano has no setting that turns thinking off. Splash runs it at Low for Off. With a Thinking tokens limit of 0 it still thinks for one token.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let error = validationErrors[.reasoningEffort] {
                    validationLabel(error, for: .reasoningEffort)
                }
                textRow(
                    "Thinking tokens",
                    text: $editor.draft.thinkingTokenBudget,
                    field: .thinkingTokenBudget,
                    prompt: "No limit",
                    note: "Thinking tokens of a request that sets no budget, after which its thinking closes."
                )
                textRow(
                    "Thinking end text",
                    text: $editor.draft.thinkingEndText,
                    field: .thinkingEndText,
                    prompt: "</think>",
                    note: "A sentence that turns to the answer where a thinking budget runs out."
                )
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Strict thinking", selection: $editor.draft.strictThinking) {
                        ForEach(ServerConfiguration.StrictThinking.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Text("Leave it unset unless replies sometimes end with reasoning and no answer or tool call, which a coding agent takes for a finished turn. Qwen4-35B-A3B and Qwen3.8-Flash-Next do this now and then in long turns. A reply cannot end until its thinking closes, so thinking that would have stopped runs on and some replies come out differently; Thinking tokens bounds it. When tools are available holds the requests that offer tools, as an agent's turns do, and needs Splash 1.8.1 or later. Always holds every request and needs Splash 1.7.8 or later. Off needs Splash 1.8.1 or later and overrides SPLASH_STRICT_THINKING, which Engine default leaves to decide. It acts on the Qwen models, not on Inkling, Flint, Muse Glimmer or Mistral 5 Nano.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let error = validationErrors[.strictThinking] {
                        validationLabel(error, for: .strictThinking)
                    }
                }
            }

            Section("Limits") {
                textRow(
                    "Request size",
                    text: $editor.draft.maxRequestSize,
                    field: .maxRequestSize,
                    prompt: "128M",
                    note: "The largest request body, images and PDFs included."
                )
                textRow(
                    "Image pixels",
                    text: $editor.draft.maxImagePixels,
                    field: .maxImagePixels,
                    prompt: "4194304",
                    note: "The most pixels per image after resizing, from \(SplashOptionValues.imagePixelRange.lowerBound) to \(SplashOptionValues.imagePixelRange.upperBound)."
                )
                textRow(
                    "Request timeout",
                    text: $editor.draft.requestTimeout,
                    field: .requestTimeout,
                    prompt: "None",
                    note: "How long a queued or running request lasts before it ends with an error, such as 30m."
                )
                textRow(
                    "Stop grace seconds",
                    text: $editor.draft.shutdownTimeout,
                    field: .shutdownTimeout,
                    prompt: "5",
                    note: "How long running requests get to finish, up to 15 seconds. 0 or off stops immediately and needs Splash 1.8.2 or later."
                )
                textRow(
                    "Requests at once",
                    text: $editor.draft.queueSize,
                    field: .queueSize,
                    prompt: derived.build.supportsQueueSizeAuto ? "Auto" : "32",
                    note: (derived.build.supportsQueueSizeAuto
                        ? "Requests taken at once, running or waiting; more are turned away. Auto takes twice the requests running at once, and at least 32. Auto needs Splash 1.9.0 or later."
                        : "Requests taken at once, running or waiting; more are turned away.")
                        + (derived.build.queueSizeMaximum.map { " At most \(NativeContextWindow.grouped($0))." }
                            ?? " Splash 1.9.3 and later take at most 3,000.")
                )
                textRow(
                    "Running at once",
                    text: $editor.draft.maxConcurrentRequests,
                    field: .maxConcurrentRequests,
                    prompt: "4",
                    note: "Requests the engine runs together, \(derived.build.concurrentRequestRange.lowerBound) to \(derived.build.concurrentRequestRange.upperBound)\(derived.build.concurrentRequestRange.upperBound < 64 ? ", up to 64 with Splash 1.9.0 or later" : ""). More let more clients be answered together, each slower, and take memory that can leave less context. For 32 or more, the 16-bit recurrent state lets memory run more of them."
                )
            }

            Section {
                let expanded = samplingExpanded
                Button {
                    expanded.wrappedValue.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(expanded.wrappedValue ? 90 : 0))
                            .frame(width: 16)
                        Text("Sampling defaults")
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded.wrappedValue ? "Expanded" : "Collapsed")
                .accessibilityHint("Shows or hides the sampling values")

                if expanded.wrappedValue {
                    Text("Values for requests that set none. A blank one keeps the default.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    ForEach(ServerConfiguration.Config.samplingParameters, id: \.name) { parameter in
                        textRow(
                            parameter.title,
                            text: Binding(
                                get: { editor.draft[keyPath: parameter.keyPath] },
                                set: { editor.draft[keyPath: parameter.keyPath] = $0 }
                            ),
                            field: parameter.field,
                            prompt: parameter.defaultText,
                            note: "Takes \(parameter.rule.requirement). \(parameter.defaultNote)",
                            monospaced: true
                        )
                    }
                }
            }

            Section("Behaviour") {
                textRow(
                    "Answering while reading",
                    text: $editor.draft.decodeShare,
                    field: .decodeShare,
                    prompt: "0.5",
                    note: "Decode time owed per unit of prefill time while other requests decode. 0 alternates one command each."
                )
                textRow(
                    "Prompt step time",
                    text: $editor.draft.decodeGap,
                    field: .decodeGap,
                    prompt: "500",
                    note: "The longest, in milliseconds from \(derived.build.decodeGapRange.lowerBound) to \(derived.build.decodeGapRange.upperBound), that a prompt is read at once while other requests are answered. Lower keeps their output smoother and slows that prompt. Needs Splash 1.9.0 or later."
                )
                textRow(
                    "GPU share",
                    text: $editor.draft.gpuShare,
                    field: .gpuShare,
                    prompt: "100",
                    note: "The percent of the time the engine keeps the GPU at work, \(SplashOptionValues.gpuShareRange.lowerBound) to \(SplashOptionValues.gpuShareRange.upperBound). Below 100 the GPU draws less power and the fans may slow down, and answers come about that much slower. Needs Splash 1.8.1 or later."
                )
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Repeatable answers", selection: $editor.draft.verifyRows) {
                        ForEach(ServerConfiguration.VerifyRows.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .help("All checks every row of a draft block, so a mixture-of-experts model repeats its answers as a dense model does.")
                    if let error = validationErrors[.verifyRows] {
                        validationLabel(error, for: .verifyRows)
                    }
                }
            }
        }
    }

    /// Open when a value is set or wrong, and otherwise until the user opens it.
    private var samplingExpanded: Binding<Bool> {
        Binding(
            get: {
                let draft = editor.draft
                let errors = ServerConfiguration.Config.samplingParameters.contains {
                    validationErrors[$0.field] != nil
                }
                return errors || (samplingOpen ?? draft.hasSamplingDefaults)
            },
            set: { samplingOpen = $0 }
        )
    }
}
