// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

@testable import llmenubar

/// Configurations that between them set every option the app sends to
/// `splash serve`, taking both sides of each mutually exclusive pair.
enum EveryOption {
    typealias Config = ServerConfiguration.Config

    static func configurations() -> [Config] {
        func allCommonOptions() -> Config {
            var config = Config()
            config.splashPath = TestHost.splashPath
            config.huggingFaceModel = "unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M"
            config.allowedHosts = "example.local"
            config.allowedOrigins = "https://example.com"
            config.chatPageEnabled = false
            config.maxMemory = "32G"
            config.maxContext = "128K"
            config.pleMemory = "4G"
            config.pleFileCache = .on
            config.expertMemory = "8G"
            config.expertFileCache = .on
            config.sparseKVMemory = "2G"
            config.weights = .auto
            config.kvFormat = .bf16
            config.stateFormat = .bf16
            config.cachedStates = .exact
            config.activations = .bf16
            config.idleRelease = "10m"
            config.disableANE = true
            config.recalibrateANE = true
            config.maxCacheDisk = "40G"
            config.maxCacheDiskWrites = "200G"
            config.cacheHistorySpacing = "8K"
            config.persistentCache = true
            config.cacheDirectory = "/tmp/cache"
            config.servedModelNames = "alias-a"
            config.announceServedName = true
            config.reasoningEffort = .high
            config.thinkingTokenBudget = "4096"
            config.thinkingEndText = "</think>"
            config.strictThinking = .auto
            config.chatTemplatePath = "/tmp/chat.jinja"
            config.loopAdapterPath = "owner/adapter:mlx/default_t3"
            config.loraPath = "/tmp/lora"
            config.gpuShare = "75"
            config.maxRequestSize = "16M"
            config.maxImagePixels = "1000000"
            config.requestTimeout = "60s"
            config.shutdownTimeout = "15s"
            config.queueSize = "4"
            config.maxConcurrentRequests = "2"
            config.decodeShare = "0.5"
            config.decodeGap = "250"
            config.samplingTemperature = "0.7"
            config.samplingTopP = "0.9"
            config.samplingTopK = "40"
            config.samplingMinP = "0.05"
            config.samplingPresencePenalty = "0.1"
            config.samplingFrequencyPenalty = "0.1"
            config.samplingRepetitionPenalty = "1.1"
            config.verifyRows = .all
            config.allowIdleSleep = true
            return config
        }

        // Cover both sides of every mutually exclusive option pair.
        var hub = allCommonOptions()
        hub.modelSource = .huggingFace
        hub.revision = "main"
        hub.draftModel = "owner/draft"
        hub.draftRevision = "v1"
        hub.languageOnly = true
        hub.offline = true
        hub.reasoningScope = .requestsWithoutOne

        var local = allCommonOptions()
        local.modelSource = .local
        local.modelPath = "/models/m.gguf"
        local.visionProjectorPath = "/models/mmproj.gguf"
        local.draftModel = "/models/draft"
        local.languageOnly = false
        local.offline = false
        local.reasoningScope = .everyRequest

        return [hub, local]
    }
}
