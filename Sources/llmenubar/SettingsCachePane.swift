// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

extension SettingsView {
    var cachePane: some View {
        Form {
            paneIntro(
                "SSD Cache",
                "The engine keeps the prompts it has read on the SSD, so a conversation can go on where it left off."
            )

            Section("Size") {
                textRow(
                    "Cache size",
                    text: $editor.draft.maxCacheDisk,
                    field: .maxCacheDisk,
                    prompt: "Auto",
                    note: "Auto follows the disk's free space, up to 32G. Use a size such as 16G, or 0 to turn the cache off."
                )
                if !editor.draftTurnsCacheOff {
                    textRow(
                        "Writes a day",
                        text: $editor.draft.maxCacheDiskWrites,
                        field: .maxCacheDiskWrites,
                        prompt: "No limit",
                        note: "The most the cache writes in a day, such as 200G, to spare the SSD."
                    )
                    textRow(
                        "Earlier turns",
                        text: $editor.draft.cacheHistorySpacing,
                        field: .cacheHistorySpacing,
                        prompt: "8K",
                        note: "How many tokens apart the cache keeps the points of earlier turns, from 4K to \(SplashOptionValues.maximumContextTokens(for: derived.build)). Editing or retrying a turn recomputes from the nearest point, at most about this many tokens. A smaller spacing recomputes less and writes more to the SSD."
                    )
                }
            }

            if !editor.draftTurnsCacheOff {
                Section("Keeping the cache") {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Keep after stopping", isOn: $editor.draft.persistentCache)
                            .help(derived.build.encryptsCache
                                ? "The next start of the model goes on from the prompts and recent replies it kept, encrypted. Off by default. A cache of an earlier release starts empty once."
                                : derived.build.keepsReplies
                                ? "The next start of the model goes on from the prompts and recent replies it kept. Off by default."
                                : "The next start of the model goes on from the prompts it kept. Off by default.")
                        if let error = validationErrors[.persistentCache] {
                            validationLabel(error, for: .persistentCache)
                        }
                    }
                    if draft.persistentCache {
                        pathRow(
                            "Cache folder",
                            field: .cacheDirectory,
                            errorKey: .cacheDirectory,
                            help: "Where the cache lives. Blank uses ~/Library/Caches/Splash/prefix-cache. "
                                + (derived.build.encryptsCache
                                    ? "The cache holds prompt text and the tokens of recent replies, encrypted, and the first model started deletes the unencrypted caches of earlier releases from this folder."
                                    : derived.build.keepsReplies
                                    ? "The cache holds prompt text and the tokens of recent replies, unencrypted, so the folder is created for you alone."
                                    : "The cache holds prompt text, so the folder is created for you alone.")
                        )
                    }
                }
            }
        }
    }

}
