// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

extension SettingsView {
    var modelPane: some View {
        Form {
            paneIntro(
                "Model",
                "The engine serves one model at a time, from Hugging Face or from files on this Mac."
            )

            Section("Source") {
                Picker("Model from", selection: $editor.draft.modelSource) {
                    Text("Hugging Face").tag(ServerConfiguration.ModelSource.huggingFace)
                    Text("On this Mac").tag(ServerConfiguration.ModelSource.local)
                }
                .pickerStyle(.segmented)
                .onChange(of: draft.modelSource) { _, _ in requestDerivedRefresh() }
            }

            switch draft.modelSource {
            case .huggingFace:
                Section("Hugging Face") {
                    textRow(
                        "Model",
                        text: $editor.draft.huggingFaceModel,
                        field: .huggingFaceModel,
                        prompt: "owner/repo:VARIANT",
                        note: "For example unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M. The engine downloads it on the first start, with the draft that matches it.",
                        monospaced: true,
                        fullWidth: true,
                        status: {
                            AnyView(ModelDownloadStatusView(
                                model: draft.huggingFaceModel,
                                languageOnly: draft.languageOnly,
                                setting: draft.modelCacheDirectory,
                                environmentText: draft.environment,
                                revision: draft.revision,
                                token: draft.huggingFaceToken,
                                offline: draft.offline,
                                offlineChecksMatch: derived.build.offlineChecksMatch,
                                installedSelection: SplashInstallation.selection(for: draft),
                                installedBases: derived.build.reusesInstalledBaseOffline
                                    ? SplashInstallation.installedBases(for: draft) : [],
                                tableRule: derived.build.sharedTableRule,
                                records: derived.build.assemblyRecords,
                                projectors: derived.build.projectorPrecisions
                            ))
                        },
                        trailing: {
                            AnyView(HStack(spacing: 8) {
                                ModelSuggestionsMenu(model: $editor.draft.huggingFaceModel, build: derived.build,
                                                     maxMemory: editor.candidate(from: editor.draft).maxMemory)
                                recentModelsMenu
                            })
                        }
                    )
                    textRow(
                        "Revision",
                        text: $editor.draft.revision,
                        field: .revision,
                        prompt: "Default branch",
                        note: "A branch, tag or commit of the repository."
                    )
                    HubTokenField(token: draft.huggingFaceToken, offline: draft.offline) {
                        secretRow(
                            "Access token",
                            text: $editor.draft.huggingFaceToken,
                            field: .huggingFaceToken,
                            prompt: "From hf auth login",
                            note: "For a private or gated model. Blank uses the token that hf auth login saved. The token is kept in your keychain."
                        )
                    }
                    textRow(
                        "Draft",
                        text: $editor.draft.draftModel,
                        field: .draftModel,
                        prompt: "Chosen by the engine",
                        note: "Enter a DFlash2 draft repository as owner/repo, or choose a draft folder on this Mac.",
                        monospaced: true,
                        fullWidth: true,
                        status: {
                            AnyView(ModelDownloadStatusView(
                                model: draft.usesDraftRepository ? draft.draftModel : "",
                                subject: .draft,
                                setting: draft.modelCacheDirectory,
                                environmentText: draft.environment,
                                revision: draft.draftRevision,
                                token: draft.huggingFaceToken,
                                offline: draft.offline,
                                offlineChecksMatch: derived.build.offlineChecksMatch,
                                installedSelection: SplashInstallation.selection(for: draft),
                                installedBases: derived.build.reusesInstalledBaseOffline
                                    ? SplashInstallation.installedBases(for: draft) : [],
                                tableRule: derived.build.sharedTableRule,
                                records: derived.build.assemblyRecords,
                                projectors: derived.build.projectorPrecisions
                            ))
                        },
                        trailing: {
                            AnyView(HStack(spacing: 8) {
                                Button("Choose Folder…") { choosePath(field: .draft) }
                                recentPathsMenu("Draft", field: .draft)
                            })
                        }
                    )
                    if draft.usesDraftRepository {
                        textRow(
                            "Draft revision",
                            text: $editor.draft.draftRevision,
                            field: .draftRevision,
                            prompt: "Default branch",
                            note: "A branch, tag or commit of the draft repository."
                        )
                    }
                }
            case .local:
                Section("Files on this Mac") {
                    pathRow(
                        "Model",
                        field: .model,
                        errorKey: .modelPath,
                        help: "A GGUF file, or the folder of a GGUF or MLX model. For a split GGUF, choose its first part."
                    )
                    pathRow(
                        "Vision projector",
                        field: .visionProjector,
                        errorKey: .visionProjectorPath,
                        help: draft.languageOnly
                            ? "Not used while Text only is on."
                            : "The GGUF projector (mmproj) that lets a GGUF model read images and PDFs. Without one, a GGUF model serves text only."
                    )
                    pathRow(
                        "Draft",
                        field: .draft,
                        errorKey: .draftModel,
                        help: "The folder of a DFlash2 draft. Without one, the engine uses the model family's draft from the Hugging Face cache."
                    )
                }
            }

            if draft.modelSource == .huggingFace {
                Section("Download location") {
                    ModelStorageView(
                        model: draft.huggingFaceModel,
                        setting: draft.modelCacheDirectory,
                        environmentText: draft.environment
                    )
                    HStack {
                        Button("Choose Folder…") {
                            let start = ModelCache.effectiveLocation(
                                setting: draft.modelCacheDirectory, environmentText: draft.environment
                            ).path
                            if let folder = ModelCacheFolderPanel.choose(startingAt: start) {
                                draft.modelCacheDirectory = folder
                            }
                        }
                        Button("Use Default Location") { draft.modelCacheDirectory = "" }
                            .disabled(draft.modelCacheDirectory.isEmpty)
                            .help("Download to the default location, or the Hugging Face setting this app inherits")
                    }
                    if let error = validationErrors[.modelCacheDirectory] {
                        validationLabel(error, for: .modelCacheDirectory)
                    }
                }
            }

            // Only a Qwen4-35B-A3B model loops. A model whose family cannot be
            // told from its name defers to Splash, and an adapter already set
            // stays in view, with the reason Apply refuses it, so it is never a
            // hidden part of the command.
            if ModelFamily.allowsLoopAdapter(draft, localIdentity: derived.localModelIdentity)
                || !draft.loopAdapterPath.isEmpty {
                Section("Loop adapter") {
                    textRow(
                        "Adapter",
                        text: $editor.draft.loopAdapterPath,
                        field: .loopAdapterPath,
                        prompt: "None",
                        note: "A looped Qwen4 adapter, loaded over the model's own weights. Pick one from Suggestions, or enter owner/repo:folder, for the engine to download it (Splash 1.7.8 or later), or choose its folder on this Mac (1.7.7 or later).",
                        monospaced: true,
                        fullWidth: true,
                        status: {
                            AnyView(ModelDownloadStatusView(
                                model: draft.loopAdapterPath,
                                subject: .loopAdapter,
                                setting: draft.modelSource == .huggingFace ? draft.modelCacheDirectory : "",
                                environmentText: draft.environment,
                                token: draft.modelSource == .huggingFace ? draft.huggingFaceToken : "",
                                offline: draft.offline,
                                offlineChecksMatch: derived.build.offlineChecksMatch
                            ))
                        },
                        trailing: {
                            AnyView(HStack(spacing: 8) {
                                LoopAdapterSuggestionsMenu(adapter: $editor.draft.loopAdapterPath, build: derived.build)
                                Button("Choose Folder…") { choosePath(field: .loopAdapter) }
                            })
                        }
                    )
                    Button("Use None") { editor.draft.loopAdapterPath = ""; requestDerivedRefresh() }
                        .disabled(draft.loopAdapterPath.isEmpty)
                }
            }

            Section("LoRA adapter") {
                pathRow(
                    "Adapter",
                    field: .lora,
                    errorKey: .loraPath,
                    help: "The folder of a PEFT LoRA adapter, which holds adapter_config.json and adapter_model.safetensors. Splash applies it as the model runs and leaves the model's own files as they are. Use an adapter trained for this model; Splash applies none to Inkling 2 or Mistral 5 Nano. Needs Splash 1.8.1 or later."
                )
                Button("Use None") { editor.draft.loraPath = ""; requestDerivedRefresh() }
                    .disabled(draft.loraPath.isEmpty)
            }

            Section("Chat template") {
                pathRow(
                    "Template file",
                    field: .chatTemplate,
                    errorKey: .chatTemplatePath,
                    help: "A Jinja chat template to render every request with, in place of the model's own. The engine reads it once at startup and refuses one that cannot render a conversation."
                )
                Button("Use the Model's Own") { editor.draft.chatTemplatePath = ""; requestDerivedRefresh() }
                    .disabled(draft.chatTemplatePath.isEmpty)
            }

            Section("Options") {
                toggleRow(
                    "Text only",
                    isOn: $editor.draft.languageOnly,
                    problem: validationErrors[.languageOnly],
                    note: "Skips vision preparation and loading. Image and PDF input is refused, and less memory is used."
                )
                .onChange(of: draft.languageOnly) { _, _ in requestDerivedRefresh() }
                toggleRow(
                    "Work offline",
                    isOn: $editor.draft.offline,
                    problem: validationErrors[.offline] ?? (draft.offline ? derived.offlineSummary(for: draft) : nil),
                    note: "Each start of a Hugging Face model asks Hugging Face, for up to 5 seconds, whether the model or its draft has a newer version, and downloads what changed. On, the engine starts the copy already downloaded and asks nothing, so the model must be downloaded already. Files on this Mac contact Hugging Face only for a loop adapter named as a repository."
                )
            }
        }
    }

}
