// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import CryptoKit
import XCTest

@testable import llmenubar

/// Drives a real `splash serve` through `ServerManager`: start, reach running,
/// serve one request, stop. It loads a model, so it runs only when asked:
///
///     LLMENUBAR_LIVE_SPLASH=/opt/homebrew/bin/splash \
///     LLMENUBAR_LIVE_MODEL=unsloth/Qwen3.8-27B-GGUF:UD-Q4_K_M \
///     swift test --filter LiveSplashTests
///
/// The model must already be installed: the launch is offline. To serve it
/// with a loop adapter (Splash 1.7.7 and later, a Qwen4-35B-A3B model), add
/// `LLMENUBAR_LIVE_LOOP_ADAPTER=/path/to/mlx/default_t3`.
@MainActor
final class LiveSplashTests: XCTestCase {
    @MainActor private final class HTTPResult {
        var status: Int?
        var finished = false
        var value: (Int?, String)?
    }

    private func spin(timeout: TimeInterval, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
    }

    func testStartServeOneRequestAndStop() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let splash = environment["LLMENUBAR_LIVE_SPLASH"],
              let model = environment["LLMENUBAR_LIVE_MODEL"]
        else { throw XCTSkip("set LLMENUBAR_LIVE_SPLASH and LLMENUBAR_LIVE_MODEL to run against a real Splash") }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suiteName = "llmenubar-live-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))

        let configuration = ServerConfiguration(defaults: defaults)
        var config = ServerConfiguration.Config()
        config.splashPath = splash
        config.huggingFaceModel = model
        config.offline = true
        config.port = 8_791
        config.maxMemory = environment["LLMENUBAR_LIVE_MEMORY"] ?? "24G"
        config.loopAdapterPath = environment["LLMENUBAR_LIVE_LOOP_ADAPTER"] ?? ""
        config.logPath = directory.appendingPathComponent("splash.log").path
        configuration.replace(with: config)
        configuration.setShowsPerformanceInMenuBar(true)

        let derived = SplashDerivedState.compute(for: configuration.snapshot())
        XCTAssertNil(derived.splashIssue)
        XCTAssertTrue(derived.build.isSplash)
        XCTAssertEqual(configuration.snapshot().validationErrors(derived: derived), [:])

        let manager = ServerManager(
            config: configuration,
            healthChecker: HealthChecker(fastInterval: 1, steadyInterval: 2),
            notificationSink: { _, _ in }
        )
        var sawRate: Double?
        let cancellable = manager.$performance.sink { performance in
            if performance.phase == .generation, let rate = performance.tokensPerSecond { sawRate = rate }
        }
        defer {
            cancellable.cancel()
            manager.stop()
        }

        manager.start()
        XCTAssertEqual(manager.status, .starting)
        let startTimeout = TimeInterval(environment["LLMENUBAR_LIVE_TIMEOUT"] ?? "") ?? 240
        spin(timeout: startTimeout) {
            if case .running = manager.status { return true }
            if case .error = manager.status { return true }
            return false
        }
        guard case .running(let pid) = manager.status else {
            let tail = (try? String(contentsOfFile: config.logPath, encoding: .utf8))
                .map { String($0.suffix(3_000)) } ?? "(no log)"
            return XCTFail("did not reach running: \(manager.status)\n--- log tail ---\n\(tail)")
        }
        XCTAssertGreaterThan(pid, 0)

        // One request, so the log has a start and an end line to read.
        var request = URLRequest(url: URL(string: "http://127.0.0.1:8791/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("""
        {"model":"\(model)","messages":[{"role":"user","content":"Say hi."}],"max_tokens":16,"reasoning_effort":"none"}
        """.utf8)
        let responseState = HTTPResult()
        URLSession.shared.dataTask(with: request) { _, response, _ in
            DispatchQueue.main.async {
                responseState.status = (response as? HTTPURLResponse)?.statusCode
                responseState.finished = true
            }
        }.resume()
        spin(timeout: 60) { responseState.finished }
        XCTAssertEqual(responseState.status, 200)

        spin(timeout: 10) { sawRate != nil && manager.lastServerUsageAt != nil }
        XCTAssertNotNil(sawRate, "the request's generation rate should reach the menu-bar display")
        XCTAssertNotNil(manager.lastServerUsageAt)

        manager.stop()
        XCTAssertEqual(manager.status, .stopping)
        spin(timeout: 30) { manager.status == .stopped }
        XCTAssertEqual(manager.status, .stopped, "an intentional stop must end as Stopped, not as a crash")

        let log = try String(contentsOfFile: config.logPath, encoding: .utf8)
        XCTAssertTrue(log.contains("Ready ·"))
        XCTAssertTrue(log.contains("Done ·"))
        if let keep = environment["LLMENUBAR_LIVE_KEEP_LOG"] {
            try log.write(toFile: keep, atomically: true, encoding: .utf8)
        }
    }

    /// The options of 1.7.0 are flagged exactly where the engine's own help
    /// does not list them: reported on an earlier Splash, silent on 1.7.0.
    ///
    ///     LLMENUBAR_LIVE_SPLASH=/path/to/splash swift test \
    ///         --filter LiveSplashTests/testTheNewOptionsAreFlaggedOnlyWhereTheEngineLacksThem
    func testTheNewOptionsAreFlaggedOnlyWhereTheEngineLacksThem() throws {
        guard let splash = ProcessInfo.processInfo.environment["LLMENUBAR_LIVE_SPLASH"]
        else { throw XCTSkip("set LLMENUBAR_LIVE_SPLASH to run against a real Splash") }

        var base = ServerConfiguration.Config()
        base.splashPath = splash
        // A loop adapter is refused for any other model.
        base.huggingFaceModel = "owner/Qwen4-35B-A3B-GGUF:Q4"
        let derived = SplashDerivedState.compute(for: base)
        XCTAssertTrue(derived.build.isSplash)
        XCTAssertFalse(derived.build.serveFlags.isEmpty, "the engine's help should have been read")
        XCTAssertEqual(base.validationErrors(derived: derived), [:], "the defaults ask for nothing new")

        var cachedStates = base
        cachedStates.cachedStates = .exact
        var everyRequest = base
        everyRequest.reasoningEffort = .low
        everyRequest.reasoningScope = .everyRequest
        var requestsWithoutOne = base
        requestsWithoutOne.reasoningEffort = .low
        var template = base
        template.chatTemplatePath = "/tmp/chat.jinja"
        var loopAdapter = base
        loopAdapter.loopAdapterPath = "/tmp/default_t3"
        var strictThinking = base
        strictThinking.strictThinking = .on
        var lora = base
        lora.loraPath = "/tmp/lora"
        var gpuShare = base
        gpuShare.gpuShare = "75"
        var decodeGap = base
        decodeGap.decodeGap = "250"
        var hubLoopAdapter = base
        hubLoopAdapter.loopAdapterPath = "owner/repo:mlx/default_t3"
        var socket = base
        socket.host = "unix:/tmp/llmb.sock"
        var concurrent = base
        concurrent.maxConcurrentRequests = "8"
        var sampling = base
        sampling.applySampling("temperature=0.7")
        var recalibrate = base
        recalibrate.recalibrateANE = true
        var pleFileCache = base
        pleFileCache.pleFileCache = .on
        var expertFileCache = base
        expertFileCache.expertFileCache = .on

        let cases: [(name: String, config: ServerConfiguration.Config, flag: String,
                     field: ServerConfiguration.Config.Field)] = [
            ("cached states", cachedStates, "--cached-states", .cachedStates),
            ("effort for every request", everyRequest, "--reasoning-effort", .reasoningEffort),
            ("chat template", template, "--chat-template-file", .chatTemplatePath),
            ("loop adapter", loopAdapter, "--loop-adapter", .loopAdapterPath),
            ("strict thinking", strictThinking, "--strict-thinking", .strictThinking),
            // A repository is a value of `--loop-adapter`; it stands on
            // `--strict-thinking`, which came with it.
            ("a repository's loop adapter", hubLoopAdapter, "--strict-thinking", .loopAdapterPath),
            // The socket is a value of `--host`, which every Splash lists; it
            // stands on `--reasoning-effort`, which came with it.
            ("UNIX socket", socket, "--reasoning-effort", .host),
            ("concurrent requests", concurrent, "--max-concurrent-requests", .maxConcurrentRequests),
            ("sampling defaults", sampling, "--sampling-default", .samplingTemperature),
            ("recalibrate the Neural Engine", recalibrate, "--recalibrate-ane", .recalibrateANE),
            ("PLE file cache", pleFileCache, "--ple-file-cache", .pleFileCache),
            ("expert file cache", expertFileCache, "--expert-file-cache", .expertFileCache),
            ("LoRA adapter", lora, "--lora", .loraPath),
            ("GPU share", gpuShare, "--gpu-share", .gpuShare),
            ("prompt step time", decodeGap, "--decode-gap", .decodeGap),
        ]
        for item in cases {
            let flagged = item.config.validationErrors(derived: derived)[item.field]
            XCTAssertEqual(
                flagged != nil, !derived.build.serveFlags.contains(item.flag),
                "\(item.name): flagged \(flagged ?? "no") on Splash \(derived.build.displayVersion ?? "?")"
            )
        }
        XCTAssertNil(
            requestsWithoutOne.validationErrors(derived: derived)[.reasoningEffort],
            "an effort for requests that set none is older than 1.7.0 and needs nothing new"
        )

        // The 4-bit KV cache is flagged only where the engine's help does not
        // list it among the values of `--kv-format`.
        var fourBit = base
        fourBit.kvFormat = .nvfp4
        let listed = derived.build.serveChoices["--kv-format"]?.contains("nvfp4") == true
        XCTAssertEqual(
            fourBit.validationErrors(derived: derived)[.kvFormat] == nil, listed,
            "4-bit KV cache on Splash \(derived.build.displayVersion ?? "?"), help lists it: \(listed)"
        )
        XCTAssertEqual(derived.build.supportsNVFP4KV, listed)

        // Muse Glimmer's 4-bit format the same way. A model the app cannot
        // name is left to Splash, so only the engine's help is in question.
        var museFourBit = base
        museFourBit.huggingFaceModel = "unsloth/Muse-Glimmer-1.5-30B-GGUF:UD-Q4_K_XL"
        museFourBit.kvFormat = .q4gs32zpf16
        let q4Listed = derived.build.serveChoices["--kv-format"]?.contains("q4_gs32_zpf16") == true
        XCTAssertEqual(
            museFourBit.validationErrors(derived: derived)[.kvFormat] == nil, q4Listed,
            "Muse Glimmer's 4-bit KV cache on Splash \(derived.build.displayVersion ?? "?"), help lists it: \(q4Listed)"
        )
        XCTAssertEqual(derived.build.supportsQ4KV, q4Listed)
    }

    /// What the app accepts for the options of 1.7.1 is what Splash's own
    /// parser accepts: a value the app passes gets on to the model, which does
    /// not exist; a value the app refuses is one the parser refuses.
    ///
    ///     LLMENUBAR_LIVE_SPLASH=/path/to/splash swift test \
    ///         --filter LiveSplashTests/testTheAppAcceptsTheValuesOfSplash171ExactlyAsSplashDoes
    func testTheAppAcceptsTheValuesOfSplash171ExactlyAsSplashDoes() throws {
        guard let splash = ProcessInfo.processInfo.environment["LLMENUBAR_LIVE_SPLASH"]
        else { throw XCTSkip("set LLMENUBAR_LIVE_SPLASH to run against a real Splash") }
        guard case .success(let launcher) = SplashLauncher.resolve(path: splash) else {
            return XCTFail("not a Splash: \(splash)")
        }
        var base = ServerConfiguration.Config()
        base.splashPath = splash
        base.huggingFaceModel = "owner/does-not-exist:Q4"
        base.offline = true
        base.port = 8_795
        let derived = SplashDerivedState.compute(for: base)
        guard derived.build.serveFlags.contains("--sampling-default") else {
            throw XCTSkip("this Splash predates the options of 1.7.1")
        }

        func engineRefuses(_ config: ServerConfiguration.Config) throws -> Bool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: launcher.executable)
            process.arguments = launcher.leadingArguments + SplashCommand.arguments(configuration: config)
            process.environment = SplashCommand.launchEnvironment(configuration: config, launcher: launcher)
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return !output.contains("cannot resolve")
        }

        var checked = 0
        func compare(_ label: String, _ edit: (inout ServerConfiguration.Config) -> Void,
                     field: ServerConfiguration.Config.Field) throws {
            var config = base
            edit(&config)
            // The engine's own limits count: the concurrent requests it takes
            // run from 1 to 8 before Splash 1.9.0 and to 64 from it.
            let appRefuses = config.validationErrors(derived: derived)[field] != nil
            let engine = try engineRefuses(config)
            XCTAssertEqual(appRefuses, engine, "\(label): the app refuses \(appRefuses), Splash \(engine)")
            checked += 1
        }
        let sampling = [
            "temperature=0", "temperature=2", "temperature=2.1", "temperature=-1", "temperature=abc", "temperature=nan",
            "top_p=1", "top_p=0", "top_p=2", "top_k=0", "top_k=-1", "top_k=40", "top_k=1.5",
            "min_p=0", "min_p=1", "min_p=1.5", "presence_penalty=-2", "presence_penalty=3",
            "frequency_penalty=2", "frequency_penalty=-2.5", "repetition_penalty=1.1", "repetition_penalty=0",
            "temperature=1e0", "temperature=1E-1", "temperature=.5", "temperature=1.", "temperature=+1",
            "temperature=1_0e-1", "temperature=1e-400", "temperature=1e999", "temperature=inf", "temperature=0x1",
            "temperature=1__0", "temperature=_1", "temperature=1_", "temperature=1e", "temperature=e1",
            "temperature=.", "temperature=", "temperature=１", "top_k=+5", "top_k=1_0", "top_k=-0", "top_k=-01",
            "top_k=-2", "top_k=5.0", "top_k=1e1", "top_k=99999999999999999999", "top_k=-99999999999999999999",
            "top_p=1e-45", "top_p=1.5e-45", "top_p=5e-324", "repetition_penalty=3.4e38",
            "repetition_penalty=3.5e38", "repetition_penalty=1e-45", "repetition_penalty=1.5e-45",
        ]
        for text in sampling {
            let name = String(text.prefix { $0 != "=" })
            let parameter = try XCTUnwrap(ServerConfiguration.Config.samplingParameters.first { $0.name == name })
            try compare(text, { $0.applySampling(text) }, field: parameter.field)
        }
        let whole = ["0", "1", "4", "8", "9", "x", "2.5", "+3", "03", "４", " 5", "3_0", "1_0", "1e0", "-1"]
        for text in whole + ["64", "65"] {
            try compare("concurrent \(text)", { $0.maxConcurrentRequests = text }, field: .maxConcurrentRequests)
        }
        for text in ["0", "1", "32", "+3", "１", "1_0", "x", "-1", "1.5"] {
            try compare("queue \(text)", { $0.queueSize = text }, field: .queueSize)
        }
        try compare("recalibrate", { $0.recalibrateANE = true }, field: .recalibrateANE)
        try compare("recalibrate with the Neural Engine off", { $0.recalibrateANE = true; $0.disableANE = true },
                    field: .recalibrateANE)
        XCTAssertEqual(checked, sampling.count + whole.count + 2 + 9 + 2)
    }

    /// Splash accepts every stop grace the app accepts and refuses those past
    /// its range, and it gets past the other options of 1.7.4.
    ///
    ///     LLMENUBAR_LIVE_SPLASH=/path/to/splash swift test \
    ///         --filter LiveSplashTests/testTheOptionsOfSplash174AreTakenAsTheAppSendsThem
    func testTheOptionsOfSplash174AreTakenAsTheAppSendsThem() throws {
        guard let splash = ProcessInfo.processInfo.environment["LLMENUBAR_LIVE_SPLASH"]
        else { throw XCTSkip("set LLMENUBAR_LIVE_SPLASH to run against a real Splash") }
        guard case .success(let launcher) = SplashLauncher.resolve(path: splash) else {
            return XCTFail("not a Splash: \(splash)")
        }
        var base = ServerConfiguration.Config()
        base.splashPath = splash
        base.huggingFaceModel = "owner/does-not-exist:Q4"
        base.offline = true
        base.port = 8_793
        guard SplashDerivedState.compute(for: base).build.serveFlags.contains("--shutdown-timeout") else {
            throw XCTSkip("this Splash predates the options of 1.7.4")
        }

        func engineRefuses(_ config: ServerConfiguration.Config) throws -> Bool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: launcher.executable)
            process.arguments = launcher.leadingArguments + SplashCommand.arguments(configuration: config)
            process.environment = SplashCommand.launchEnvironment(configuration: config, launcher: launcher)
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return !output.contains("cannot resolve")
        }

        for (text, refused) in [("0", false), ("00", false), ("1", false), ("05", false), ("15", false),
                                ("2.5s", false), (".25m", false), ("off", false), ("15.001s", true),
                                ("16", true), ("-1", true), ("x", true)] {
            var config = base
            config.shutdownTimeout = text
            XCTAssertEqual(config.validationErrors()[.shutdownTimeout] != nil, refused, "the app, stop grace \(text)")
            XCTAssertEqual(try engineRefuses(config), refused, "Splash, stop grace \(text)")
        }
        var config = base
        config.weights = .auto
        config.draftRevision = "main"
        config.activations = .auto
        XCTAssertFalse(try engineRefuses(config), "weights, draft revision and activations")
    }

    /// Splash 1.7.5 accepts every history spacing the app accepts and refuses
    /// those outside its range, and turning the SSD cache off leaves off the
    /// cache's other options so Splash never refuses them together.
    ///
    ///     LLMENUBAR_LIVE_SPLASH=/path/to/splash swift test \
    ///         --filter LiveSplashTests/testTheOptionsOfSplash175AreTakenAsTheAppSendsThem
    func testTheOptionsOfSplash175AreTakenAsTheAppSendsThem() throws {
        guard let splash = ProcessInfo.processInfo.environment["LLMENUBAR_LIVE_SPLASH"]
        else { throw XCTSkip("set LLMENUBAR_LIVE_SPLASH to run against a real Splash") }
        guard case .success(let launcher) = SplashLauncher.resolve(path: splash) else {
            return XCTFail("not a Splash: \(splash)")
        }
        var base = ServerConfiguration.Config()
        base.splashPath = splash
        base.huggingFaceModel = "owner/does-not-exist:Q4"
        base.offline = true
        base.port = 8_796
        guard SplashDerivedState.compute(for: base).build.serveFlags.contains("--cache-history-spacing") else {
            throw XCTSkip("this Splash predates the options of 1.7.5")
        }

        func engineRefuses(_ config: ServerConfiguration.Config) throws -> Bool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: launcher.executable)
            process.arguments = launcher.leadingArguments + SplashCommand.arguments(configuration: config)
            process.environment = SplashCommand.launchEnvironment(configuration: config, launcher: launcher)
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return !output.contains("cannot resolve")
        }

        let derived = SplashDerivedState.compute(for: base)
        let raised = derived.build.isAtLeast(SplashOptionValues.raisedMaximumRelease)
        for (text, refused) in [("4K", false), ("4096", false), ("8k", false), ("16K", false),
                                ("8_192", false), ("+8K", false), ("４k", false), ("8__192", true),
                                ("986K", false), ("1M", false), ("1010000", false),
                                ("0", true), ("4095", true), ("3K", true), ("987K", !raised),
                                ("1010001", !raised), ("1024K", !raised), ("1048576", !raised),
                                ("1048577", true), ("2M", true), ("8.5K", true), ("auto", true)] {
            var config = base
            config.cacheHistorySpacing = text
            XCTAssertEqual(config.validationErrors(derived: derived)[.cacheHistorySpacing] != nil, refused, "the app, history spacing \(text)")
            XCTAssertEqual(try engineRefuses(config), refused, "Splash, history spacing \(text)")
        }

        for (text, refused) in [("100K", false), ("1M", false), ("1010000", false), ("1024K", !raised), ("1048576", !raised),
                                ("1048577", true), ("2M", true)] {
            var config = base
            config.maxContext = text
            // The engine checks the argument, then each model's own limit; the
            // app knows Qwen4-35B-A3B's 1,048,576 and the 1,010,000 of the others.
            var qwen4 = config
            qwen4.huggingFaceModel = "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"
            XCTAssertEqual(qwen4.validationErrors(derived: derived)[.maxContext] != nil, refused, "the app, context \(text)")
            XCTAssertEqual(try engineRefuses(config), refused, "Splash, context \(text)")
        }

        var localDraft = base
        localDraft.draftModel = FileManager.default.temporaryDirectory.path
        localDraft.draftRevision = "unused"
        XCTAssertNil(localDraft.validationErrors(derived: .compute(for: localDraft))[.draftModel])
        XCTAssertFalse(try engineRefuses(localDraft), "Hub model with a local draft folder")

        var cacheOff = base
        cacheOff.maxCacheDisk = "0"
        cacheOff.maxCacheDiskWrites = "200G"
        cacheOff.cacheHistorySpacing = "16K"
        cacheOff.persistentCache = true
        cacheOff.cacheDirectory = "/tmp/cache"
        XCTAssertEqual(cacheOff.validationErrors(), [:])
        XCTAssertFalse(try engineRefuses(cacheOff), "turning the SSD cache off omits the cache's other options")
    }

    /// `--host unix:PATH` is a value of an option every Splash lists, so the
    /// app reads support for it from another option that arrived with it. Ask
    /// the real parser: an engine without it fails to bind the host at once; one
    /// with it gets on to the model, which does not exist.
    func testTheEngineTakesASocketHostExactlyWhenTheAppSaysItDoes() throws {
        guard let splash = ProcessInfo.processInfo.environment["LLMENUBAR_LIVE_SPLASH"]
        else { throw XCTSkip("set LLMENUBAR_LIVE_SPLASH to run against a real Splash") }
        guard case .success(let launcher) = SplashLauncher.resolve(path: splash) else {
            return XCTFail("not a Splash: \(splash)")
        }
        var config = ServerConfiguration.Config()
        config.splashPath = splash
        config.huggingFaceModel = "owner/does-not-exist:Q4"
        config.offline = true
        config.port = 8_794
        config.host = "unix:/tmp/llmb-parse-\(UUID().uuidString.prefix(8)).sock"
        let derived = SplashDerivedState.compute(for: config)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: launcher.executable)
        process.arguments = launcher.leadingArguments + SplashCommand.arguments(configuration: config)
        process.environment = SplashCommand.launchEnvironment(configuration: config, launcher: launcher)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(
            !output.contains("cannot bind unix:"), derived.build.supportsUnixSocket,
            "Splash \(derived.build.displayVersion ?? "?") said: \(output.prefix(300))"
        )
    }

    /// Splash 1.7.7's argument parser takes a loop adapter folder if it holds
    /// `loop_adapter_mlx.json`; the engine then stops the server for a folder
    /// without `loop_adapter_mlx.safetensors`. The app refuses every folder the
    /// parser refuses, and also the one without the weights. Ask the real
    /// parser: it rejects the folder at the arguments, or gets on to the model,
    /// which does not exist. An engine without the option is skipped.
    func testTheAppRefusesEveryLoopAdapterFolderTheEngineParserRefuses() throws {
        guard let splash = ProcessInfo.processInfo.environment["LLMENUBAR_LIVE_SPLASH"]
        else { throw XCTSkip("set LLMENUBAR_LIVE_SPLASH to run against a real Splash") }
        guard case .success(let launcher) = SplashLauncher.resolve(path: splash) else {
            return XCTFail("not a Splash: \(splash)")
        }
        var config = ServerConfiguration.Config()
        config.splashPath = splash
        config.huggingFaceModel = "owner/does-not-exist:Q4"
        config.offline = true
        config.port = 8_795
        guard SplashDerivedState.compute(for: config).build.serveFlags.contains("--loop-adapter")
        else { throw XCTSkip("this Splash has no --loop-adapter") }

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmb-adapter-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: root) }
        let bare = root.appendingPathComponent("bare")
        let manifestOnly = root.appendingPathComponent("manifest-only")
        let complete = root.appendingPathComponent("default_t3")
        for folder in [bare, manifestOnly, complete] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for folder in [manifestOnly, complete] {
            try Data("{}".utf8).write(to: folder.appendingPathComponent(SplashOptionValues.loopAdapterManifest))
        }
        try Data().write(to: complete.appendingPathComponent(SplashOptionValues.loopAdapterWeights))

        for (folder, parserRefuses, appRefuses) in [(bare, true, true), (manifestOnly, false, true), (complete, false, false)] {
            config.loopAdapterPath = folder.path
            XCTAssertEqual(
                SplashDerivedState.compute(for: config).loopAdapterIssue != nil, appRefuses,
                "app: \(folder.lastPathComponent)"
            )

            let process = Process()
            process.executableURL = URL(fileURLWithPath: launcher.executable)
            process.arguments = launcher.leadingArguments + SplashCommand.arguments(configuration: config)
            process.environment = SplashCommand.launchEnvironment(configuration: config, launcher: launcher)
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            XCTAssertEqual(
                output.contains("must name a folder holding \(SplashOptionValues.loopAdapterManifest)"), parserRefuses,
                "\(folder.lastPathComponent): Splash said: \(output.suffix(300))"
            )
        }
    }

    /// Splash 1.7.8 adds `--strict-thinking` and `OWNER/REPO:FOLDER` for
    /// `--loop-adapter`. The app refuses every repository adapter value Splash's
    /// parser refuses, plus malformed inner paths (`//`, `.`, globs) that
    /// Splash's Hub loader rejects when reading the adapter files.
    func testTheOptionsOfSplash178AreTakenAsTheAppSendsThem() throws {
        guard let splash = ProcessInfo.processInfo.environment["LLMENUBAR_LIVE_SPLASH"]
        else { throw XCTSkip("set LLMENUBAR_LIVE_SPLASH to run against a real Splash") }
        guard case .success(let launcher) = SplashLauncher.resolve(path: splash) else {
            return XCTFail("not a Splash: \(splash)")
        }
        var base = ServerConfiguration.Config()
        base.splashPath = splash
        base.huggingFaceModel = "owner/Qwen4-35B-A3B-does-not-exist:Q4"
        base.offline = true
        base.port = 8_797
        let derived = SplashDerivedState.compute(for: base)
        guard derived.build.supports("--strict-thinking") else {
            throw XCTSkip("this Splash predates the options of 1.7.8")
        }

        func parserRefuses(_ config: ServerConfiguration.Config) throws -> Bool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: launcher.executable)
            process.arguments = launcher.leadingArguments + SplashCommand.arguments(configuration: config)
            process.environment = SplashCommand.launchEnvironment(configuration: config, launcher: launcher)
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return !output.contains("cannot resolve")
        }

        var strict = base
        strict.strictThinking = .on
        XCTAssertNil(strict.validationErrors(derived: derived)[.strictThinking])
        XCTAssertFalse(try parserRefuses(strict), "--strict-thinking")

        let cases: [(adapter: String, parserRefuses: Bool, appRefuses: Bool)] = [
            ("owner/repo:mlx/default_t2", false, false),
            ("owner/repo:/mlx/default_t2/", false, false),
            ("owner/repo:", true, true),
            ("owner/repo:/", true, true),
            ("owner/repo:../x", true, true),
            ("owner/repo:mlx/..", true, true),
            ("owner/repo:mlx//default_t2/", false, true),
            ("owner/repo:./mlx/default_t2", false, true),
            ("owner/repo:mlx/a*b", false, true),
        ]
        var onlineDerived = derived
        onlineDerived.offlineIssues = [:]
        for item in cases {
            var config = base
            config.offline = false
            config.loopAdapterPath = item.adapter
            XCTAssertEqual(
                config.validationErrors(derived: onlineDerived)[.loopAdapterPath] != nil, item.appRefuses,
                "app: \(item.adapter)"
            )
            config.offline = true
            XCTAssertEqual(try parserRefuses(config), item.parserRefuses, "Splash parser: \(item.adapter)")
        }
    }

    /// Splash 1.8.1's values for `--strict-thinking`, `--ple-file-cache` and
    /// `--gpu-share`: the app passes exactly the values Splash's parser takes,
    /// and refuses the ones it refuses. An engine without them is skipped.
    ///
    ///     LLMENUBAR_LIVE_SPLASH=/path/to/splash swift test \
    ///         --filter LiveSplashTests/testTheOptionsOfSplash181AreTakenAsTheAppSendsThem
    func testTheOptionsOfSplash181AreTakenAsTheAppSendsThem() throws {
        guard let splash = ProcessInfo.processInfo.environment["LLMENUBAR_LIVE_SPLASH"]
        else { throw XCTSkip("set LLMENUBAR_LIVE_SPLASH to run against a real Splash") }
        guard case .success(let launcher) = SplashLauncher.resolve(path: splash) else {
            return XCTFail("not a Splash: \(splash)")
        }
        var base = ServerConfiguration.Config()
        base.splashPath = splash
        base.huggingFaceModel = "owner/Qwen4-35B-A3B-does-not-exist:Q4"
        base.offline = true
        base.port = 8_799
        let derived = SplashDerivedState.compute(for: base)
        guard derived.build.supports("--gpu-share") else { throw XCTSkip("this Splash predates the options of 1.8.1") }

        /// Splash's parser refuses a value with `error: argument`; one it takes
        /// gets on to the model, which does not exist.
        func parserRefuses(_ config: ServerConfiguration.Config) throws -> Bool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: launcher.executable)
            process.arguments = launcher.leadingArguments + SplashCommand.arguments(configuration: config)
            process.environment = SplashCommand.launchEnvironment(configuration: config, launcher: launcher)
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return output.contains("error: argument")
        }
        func check(_ name: String, _ config: ServerConfiguration.Config, field: ServerConfiguration.Config.Field) throws {
            let appRefuses = config.validationErrors(derived: derived)[field] != nil
            XCTAssertEqual(appRefuses, try parserRefuses(config), name)
        }

        for mode in ServerConfiguration.StrictThinking.allCases {
            var config = base
            config.strictThinking = mode
            try check("strict thinking \(mode)", config, field: .strictThinking)
            XCTAssertNil(config.validationErrors(derived: derived)[.strictThinking], "\(mode)")
        }
        for cache in ServerConfiguration.PLEFileCache.allCases {
            var config = base
            config.pleFileCache = cache
            try check("PLE file cache \(cache)", config, field: .pleFileCache)
            XCTAssertNil(config.validationErrors(derived: derived)[.pleFileCache], "\(cache)")
        }
        for share in ["50", "75", "100", "49", "101", "0", "abc", "7.5"] {
            var config = base
            config.gpuShare = share
            try check("GPU share \(share)", config, field: .gpuShare)
        }
    }

    /// Splash 1.9.0's values for `--decode-gap`, `--queue-size` and
    /// `--max-concurrent-requests`: the app passes exactly the values Splash's
    /// parser takes, and refuses the ones it refuses, by the limits the
    /// engine's help states. An engine without `--decode-gap` is skipped.
    ///
    ///     LLMENUBAR_LIVE_SPLASH=/path/to/splash swift test \
    ///         --filter LiveSplashTests/testTheOptionsOfSplash190AreTakenAsTheAppSendsThem
    func testTheOptionsOfSplash190AreTakenAsTheAppSendsThem() throws {
        guard let splash = ProcessInfo.processInfo.environment["LLMENUBAR_LIVE_SPLASH"]
        else { throw XCTSkip("set LLMENUBAR_LIVE_SPLASH to run against a real Splash") }
        guard case .success(let launcher) = SplashLauncher.resolve(path: splash) else {
            return XCTFail("not a Splash: \(splash)")
        }
        var base = ServerConfiguration.Config()
        base.splashPath = splash
        base.huggingFaceModel = "owner/Qwen4-35B-A3B-does-not-exist:Q4"
        base.offline = true
        base.port = 8_798
        let derived = SplashDerivedState.compute(for: base)
        guard derived.build.supports("--decode-gap") else { throw XCTSkip("this Splash predates the options of 1.9.0") }
        XCTAssertEqual(derived.build.decodeGapRange, 1...30_000, "the help's range")
        XCTAssertNotNil(derived.build.serveRanges["--max-concurrent-requests"], "the help's range")

        /// Splash's parser refuses a value with `error: argument`; one it takes
        /// gets on to the model, which does not exist.
        func parserRefuses(_ config: ServerConfiguration.Config) throws -> Bool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: launcher.executable)
            process.arguments = launcher.leadingArguments + SplashCommand.arguments(configuration: config)
            process.environment = SplashCommand.launchEnvironment(configuration: config, launcher: launcher)
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return output.contains("error: argument")
        }
        func check(_ name: String, _ edit: (inout ServerConfiguration.Config) -> Void,
                   field: ServerConfiguration.Config.Field) throws {
            var config = base
            edit(&config)
            let appRefuses = config.validationErrors(derived: derived)[field] != nil
            XCTAssertEqual(appRefuses, try parserRefuses(config), name)
        }

        for gap in ["1", "500", "30000", "0", "30001", "-1", "x", "0.5", "1e3", "+5", "05", "１０", " 250 ", "1_0", "1__0"] {
            try check("decode gap \(gap)", { $0.decodeGap = gap }, field: .decodeGap)
        }
        for size in ["auto", "AUTO", " Auto ", "1", "32", "0", "-1", "x", "1.5", "+3", "1_0", "auto1"] {
            try check("queue size \(size)", { $0.queueSize = size }, field: .queueSize)
        }
        for count in ["1", "8", "9", "32", "64", "65", "0", "x"] {
            try check("concurrent requests \(count)", { $0.maxConcurrentRequests = count }, field: .maxConcurrentRequests)
        }
    }

    /// Splash 1.9.3's limit of `--queue-size`: the app passes exactly the
    /// numbers Splash's parser takes, by the limit the engine's help states.
    /// An engine whose help states none is skipped.
    ///
    ///     LLMENUBAR_LIVE_SPLASH=/path/to/splash swift test \
    ///         --filter LiveSplashTests/testTheOptionsOfSplash193AreTakenAsTheAppSendsThem
    func testTheOptionsOfSplash193AreTakenAsTheAppSendsThem() throws {
        guard let splash = ProcessInfo.processInfo.environment["LLMENUBAR_LIVE_SPLASH"]
        else { throw XCTSkip("set LLMENUBAR_LIVE_SPLASH to run against a real Splash") }
        guard case .success(let launcher) = SplashLauncher.resolve(path: splash) else {
            return XCTFail("not a Splash: \(splash)")
        }
        var base = ServerConfiguration.Config()
        base.splashPath = splash
        base.huggingFaceModel = "owner/NemoChonk-does-not-exist:Q4"
        base.offline = true
        base.port = 8_796
        let derived = SplashDerivedState.compute(for: base)
        guard derived.build.serveMaximums["--queue-size"] != nil else {
            throw XCTSkip("this Splash states no limit of --queue-size")
        }
        XCTAssertEqual(derived.build.queueSizeMaximum, SplashBuild.queueSizeLimit, "the help's limit")

        /// Splash's parser refuses a value with `error: argument`; one it takes
        /// gets on to the model, which does not exist.
        func parserRefuses(_ config: ServerConfiguration.Config) throws -> Bool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: launcher.executable)
            process.arguments = launcher.leadingArguments + SplashCommand.arguments(configuration: config)
            process.environment = SplashCommand.launchEnvironment(configuration: config, launcher: launcher)
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return output.contains("error: argument")
        }
        for size in ["1", "2999", "3000", "+3000", "3001", "4096", "100000", "auto", "0", "-1"] {
            var config = base
            config.queueSize = size
            let appRefuses = config.validationErrors(derived: derived)[.queueSize] != nil
            XCTAssertEqual(appRefuses, try parserRefuses(config), "queue size \(size)")
        }
    }

    /// Splash 1.9.1's values for `--expert-file-cache` and `--kv-format`: the
    /// app passes exactly the values Splash's parser takes, and flags the 4-bit
    /// formats only where the engine's help does not list them. An engine
    /// without `--expert-file-cache` is skipped.
    ///
    ///     LLMENUBAR_LIVE_SPLASH=/path/to/splash swift test \
    ///         --filter LiveSplashTests/testTheOptionsOfSplash191AreTakenAsTheAppSendsThem
    func testTheOptionsOfSplash191AreTakenAsTheAppSendsThem() throws {
        guard let splash = ProcessInfo.processInfo.environment["LLMENUBAR_LIVE_SPLASH"]
        else { throw XCTSkip("set LLMENUBAR_LIVE_SPLASH to run against a real Splash") }
        guard case .success(let launcher) = SplashLauncher.resolve(path: splash) else {
            return XCTFail("not a Splash: \(splash)")
        }
        var base = ServerConfiguration.Config()
        base.splashPath = splash
        base.huggingFaceModel = "owner/Muse-Glimmer-1.5-does-not-exist:Q4"
        base.offline = true
        base.port = 8_797
        let derived = SplashDerivedState.compute(for: base)
        guard derived.build.supports("--expert-file-cache") else { throw XCTSkip("this Splash predates the options of 1.9.1") }

        /// Splash's parser refuses a value with `error: argument`; one it takes
        /// gets on to the model, which does not exist.
        func parserRefuses(_ config: ServerConfiguration.Config) throws -> Bool {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: launcher.executable)
            process.arguments = launcher.leadingArguments + SplashCommand.arguments(configuration: config)
            process.environment = SplashCommand.launchEnvironment(configuration: config, launcher: launcher)
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return output.contains("error: argument")
        }
        func check(_ name: String, _ config: ServerConfiguration.Config, field: ServerConfiguration.Config.Field) throws {
            let appRefuses = config.validationErrors(derived: derived)[field] != nil
            XCTAssertEqual(appRefuses, try parserRefuses(config), name)
        }

        for cache in ServerConfiguration.ExpertFileCache.allCases {
            var config = base
            config.expertFileCache = cache
            try check("expert file cache \(cache)", config, field: .expertFileCache)
            XCTAssertNil(config.validationErrors(derived: derived)[.expertFileCache], "\(cache)")
        }
        XCTAssertTrue(derived.build.supportsQ4KV, "the help lists Muse Glimmer's 4-bit KV cache")
        for format in [ServerConfiguration.KVFormat.standard, .int8, .bf16, .q4gs32zpf16] {
            var config = base
            config.kvFormat = format
            try check("KV cache \(format) of Muse Glimmer", config, field: .kvFormat)
            XCTAssertNil(config.validationErrors(derived: derived)[.kvFormat], "\(format)")
        }
        var qwen4 = base
        qwen4.huggingFaceModel = "owner/Qwen4-35B-A3B-does-not-exist:Q4"
        qwen4.kvFormat = .nvfp4
        try check("NVFP4 KV cache of Qwen4", qwen4, field: .kvFormat)
        for names in ["local-qwen, -local", "--model", "has space"] {
            var config = base
            config.servedModelNames = names
            try check("model names \(names)", config, field: .servedModelNames)
        }
    }

    /// Splash refuses a launch that carries an effort for every request and the
    /// variable for requests that set none, or the reverse. The app drops the
    /// variable of the kind it does not send, so the real parser must get past
    /// the arguments. The model does not exist, so the run ends there, in
    /// seconds, with Splash's complaint about the model and not about effort.
    /// The options the engine lists in `serve --help` must each be one the app
    /// sends, or one it deliberately does not (`--help`; the key travels in
    /// `SPLASH_API_KEY` so that it stays out of the process list). An option a
    /// newer Splash adds then fails this test instead of going unnoticed.
    func testEveryOptionTheEngineListsIsOneTheAppKnows() throws {
        guard let splash = ProcessInfo.processInfo.environment["LLMENUBAR_LIVE_SPLASH"]
        else { throw XCTSkip("set LLMENUBAR_LIVE_SPLASH to run against a real Splash") }
        guard case .success(let launcher) = SplashLauncher.resolve(path: splash) else {
            return XCTFail("not a Splash: \(splash)")
        }
        let help = try XCTUnwrap(
            SplashBuild.run(launcher.executable, launcher.leadingArguments + ["serve", "--help"],
                            environment: launcher.environment, timeout: 10),
            "the engine's help should have been read"
        )
        XCTAssertEqual(help.status, 0)
        // An option is declared at the start of a line, after two spaces; a wrapped
        // line of a description holds one inside its text, cut at its hyphen.
        let declaration = try NSRegularExpression(pattern: "^  (--[a-z][a-z0-9]*(?:-[a-z0-9]+)*)", options: .anchorsMatchLines)
        let range = NSRange(help.output.startIndex..., in: help.output)
        let listed = Set(declaration.matches(in: help.output, range: range).compactMap { match in
            Range(match.range(at: 1), in: help.output).map { String(help.output[$0]) }
        })
        // The oldest supported release, 1.6.1, declares 39 options.
        XCTAssertGreaterThan(listed.count, 30, "the declarations should have been found: \(listed.count)")
        XCTAssertTrue(listed.isSuperset(of: ["--model", "--port", "--max-cache-disk"]), "an option that starts another's name is still listed")

        var known: Set<String> = ["--help", "--api-key"]
        for config in EveryOption.configurations() {
            let quiet = LocalNetworkNames(hostName: nil, ipv4: nil)
            known.formUnion(
                SplashCommand.arguments(configuration: config, networkNames: { quiet })
                    .filter { $0.hasPrefix("--") }
                    .map { String($0.split(separator: "=", maxSplits: 1)[0]) }
            )
        }
        XCTAssertEqual(
            listed.subtracting(known), [],
            "Splash lists options the app does not send; add them to Settings and to EveryOption"
        )
    }

    func testAnEffortChosenHereIsNotRefusedForTheOtherKindsVariable() throws {
        guard let splash = ProcessInfo.processInfo.environment["LLMENUBAR_LIVE_SPLASH"]
        else { throw XCTSkip("set LLMENUBAR_LIVE_SPLASH to run against a real Splash") }
        guard case .success(let launcher) = SplashLauncher.resolve(path: splash) else {
            return XCTFail("not a Splash: \(splash)")
        }
        let derived = SplashDerivedState.compute(for: {
            var config = ServerConfiguration.Config()
            config.splashPath = splash
            return config
        }())
        try XCTSkipUnless(derived.build.supports("--reasoning-effort"), "this Splash has one kind of effort only")

        for scope in ServerConfiguration.ReasoningScope.allCases {
            var config = ServerConfiguration.Config()
            config.splashPath = splash
            config.huggingFaceModel = "owner/does-not-exist:Q4"
            config.offline = true
            config.port = 8_793
            config.reasoningEffort = .low
            config.reasoningScope = scope
            let inherited = ProcessInfo.processInfo.environment.merging([
                "SPLASH_DEFAULT_REASONING_EFFORT": "medium",
                "SPLASH_REASONING_EFFORT": "high",
            ]) { $1 }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: launcher.executable)
            process.arguments = launcher.leadingArguments + SplashCommand.arguments(configuration: config)
            process.environment = SplashCommand.launchEnvironment(configuration: config, launcher: launcher, inheriting: inherited)
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            XCTAssertFalse(output.contains("sets the effort of requests that set none"), "\(scope): \(output.prefix(400))")
            XCTAssertFalse(output.contains("usage: splash"), "\(scope): the arguments were refused: \(output.prefix(400))")
        }
    }

    /// Splash 1.7.0's options through the app: a UNIX socket in place of a port,
    /// one effort for every request, and exact cached states. The app's own
    /// health check reaches `running` through the socket, and the model list
    /// the engine serves says what it was told.
    ///
    ///     LLMENUBAR_LIVE_SPLASH=... LLMENUBAR_LIVE_MODEL=... \
    ///     [LLMENUBAR_LIVE_TEMPLATE=/path/to/chat.jinja] \
    ///     swift test --filter LiveSplashTests/testServeOnAUnixSocketWithTheNewOptions
    func testServeOnAUnixSocketWithTheNewOptions() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let splash = environment["LLMENUBAR_LIVE_SPLASH"],
              let model = environment["LLMENUBAR_LIVE_MODEL"]
        else { throw XCTSkip("set LLMENUBAR_LIVE_SPLASH and LLMENUBAR_LIVE_MODEL to run against a real Splash") }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-live-socket-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suiteName = "llmenubar-live-socket-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))

        // Short: a socket path holds at most 103 bytes.
        let socket = "/tmp/llmb-live-\(UUID().uuidString.prefix(8)).sock"
        let configuration = ServerConfiguration(defaults: defaults)
        var config = ServerConfiguration.Config()
        config.splashPath = splash
        config.huggingFaceModel = model
        config.offline = true
        config.host = "unix:" + socket
        config.port = 8_792
        config.reasoningEffort = .low
        config.reasoningScope = .everyRequest
        config.cachedStates = .exact
        // The options of 1.7.1, where the engine has them.
        let serves171 = SplashDerivedState.compute(for: config).build.serveFlags.contains("--sampling-default")
        if serves171 {
            config.maxConcurrentRequests = "2"
            config.applySampling("temperature=0.5, top_k=40")
            config.recalibrateANE = true
        }
        // A template of the model's family, when one is given: Splash refuses
        // one that cannot render a conversation, so serving proves it did.
        let template = environment["LLMENUBAR_LIVE_TEMPLATE"]
        if let template { config.chatTemplatePath = PathText.storingAbsolute(template) }
        config.maxMemory = environment["LLMENUBAR_LIVE_MEMORY"] ?? "24G"
        config.logPath = directory.appendingPathComponent("splash.log").path
        configuration.replace(with: config)

        let derived = SplashDerivedState.compute(for: configuration.snapshot())
        XCTAssertNil(derived.splashIssue)
        XCTAssertNil(derived.chatTemplateIssue)
        try XCTSkipUnless(derived.build.supportsUnixSocket, "this needs Splash 1.7.0 or later")
        XCTAssertEqual(configuration.snapshot().validationErrors(derived: derived), [:])

        let manager = ServerManager(
            config: configuration,
            healthChecker: HealthChecker(fastInterval: 1, steadyInterval: 2),
            notificationSink: { _, _ in }
        )
        defer { manager.stop() }

        manager.start()
        // While the model loads the engine holds the socket's lock though
        // nothing accepts yet, and a second launch must see the socket as taken.
        spin(timeout: 60) { UnixSocket.isLockHeld(for: socket) }
        XCTAssertTrue(UnixSocket.isLockHeld(for: socket), "the engine takes PATH.lock as it starts")
        if !UnixSocket.isAccepting(at: socket) {
            XCTAssertFalse(PortWaiter.isListenPortAvailable(host: "unix:" + socket, port: config.port),
                           "a loading engine holds the socket")
        }
        let startTimeout = TimeInterval(environment["LLMENUBAR_LIVE_TIMEOUT"] ?? "") ?? 240
        spin(timeout: startTimeout) {
            if case .running = manager.status { return true }
            if case .error = manager.status { return true }
            return false
        }
        guard case .running = manager.status else {
            let tail = (try? String(contentsOfFile: config.logPath, encoding: .utf8))
                .map { String($0.suffix(3_000)) } ?? "(no log)"
            return XCTFail("did not reach running over the socket: \(manager.status)\n--- log tail ---\n\(tail)")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: socket), "the engine made the socket")
        XCTAssertEqual(UnixSocket.status(at: socket, target: "/v1/models", timeout: 5), .success(200))

        let curl = Process()
        curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        curl.arguments = ["-s", "--unix-socket", socket, "http://localhost/v1/models"]
        let pipe = Pipe()
        curl.standardOutput = pipe
        try curl.run()
        curl.waitUntilExit()
        let body = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(body.contains("\"reasoning\""), "the model list reports what efforts do: \(body.prefix(400))")

        manager.stop()
        spin(timeout: 30) { manager.status == .stopped }
        XCTAssertEqual(manager.status, .stopped)
        spin(timeout: 5) { !FileManager.default.fileExists(atPath: socket) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: socket), "the engine removes its socket as it exits")
        XCTAssertFalse(UnixSocket.isLockHeld(for: socket), "and lets go of the lock")
        XCTAssertTrue(PortWaiter.isListenPortAvailable(host: "unix:" + socket, port: config.port))

        let log = try String(contentsOfFile: config.logPath, encoding: .utf8)
        XCTAssertTrue(log.contains("--reasoning-effort low"), "the launch line names the option")
        XCTAssertTrue(log.contains("--cached-states exact"))
        if serves171 {
            XCTAssertTrue(log.contains("--max-concurrent-requests 2"))
            XCTAssertTrue(log.contains("--sampling-default temperature=0.5 --sampling-default top_k=40"))
            XCTAssertTrue(log.contains("--recalibrate-ane"))
        }
        // The app stores a path in its own spelling: `/private/var` is `/var`.
        if template != nil {
            XCTAssertTrue(log.contains("--chat-template-file " + PathText.expandingTilde(config.chatTemplatePath)))
        }
        XCTAssertTrue(log.contains("--host unix:" + socket))
    }

    /// The same, for the settings a hand-typed command line carries: local
    /// files with a projector and a draft, a name of the user's own, listening
    /// on every interface, an API key, and an environment variable.
    ///
    ///     LLMENUBAR_LIVE_SPLASH=... LLMENUBAR_LIVE_LOCAL_MODEL=/models/m.gguf \
    ///     LLMENUBAR_LIVE_LOCAL_MMPROJ=/models/mmproj.gguf \
    ///     LLMENUBAR_LIVE_LOCAL_DRAFT=/models/draft-folder \
    ///     swift test --filter LiveSplashTests
    ///
    /// Splash prepares local files by reading each one once, so the first run
    /// on large files takes a while.
    func testLocalFilesWithProjectorKeyAndEnvironment() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let splash = environment["LLMENUBAR_LIVE_SPLASH"],
              let model = environment["LLMENUBAR_LIVE_LOCAL_MODEL"],
              let projector = environment["LLMENUBAR_LIVE_LOCAL_MMPROJ"],
              let draft = environment["LLMENUBAR_LIVE_LOCAL_DRAFT"]
        else { throw XCTSkip("set the LLMENUBAR_LIVE_LOCAL_* variables to run local files against a real Splash") }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-live-local-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suiteName = "llmenubar-live-local-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))

        let key = "llm-live-test-key"
        let name = "local/llmenubar-live"
        var config = ServerConfiguration.Config()
        config.splashPath = splash
        config.modelSource = .local
        config.modelPath = model
        config.localModelName = name
        config.visionProjectorPath = projector
        config.draftModel = draft
        config.offline = true
        config.host = "0.0.0.0"
        config.port = 8_792
        config.apiKey = key
        config.environment = "SPLASH_CRASH_TRACE=1"
        config.maxMemory = environment["LLMENUBAR_LIVE_MEMORY"] ?? "24G"
        config.logPath = directory.appendingPathComponent("splash.log").path
        let configuration = ServerConfiguration(defaults: defaults)
        configuration.replace(with: config)

        let derived = SplashDerivedState.compute(for: configuration.snapshot())
        XCTAssertEqual(configuration.snapshot().validationErrors(derived: derived), [:])

        let manager = ServerManager(
            config: configuration,
            healthChecker: HealthChecker(fastInterval: 1, steadyInterval: 2),
            notificationSink: { _, _ in }
        )
        defer { manager.stop() }

        manager.start()
        let startTimeout = TimeInterval(environment["LLMENUBAR_LIVE_TIMEOUT"] ?? "") ?? 600
        spin(timeout: startTimeout) {
            if case .running = manager.status { return true }
            if case .error = manager.status { return true }
            return false
        }
        guard case .running = manager.status else {
            let tail = (try? String(contentsOfFile: config.logPath, encoding: .utf8))
                .map { String($0.suffix(3_000)) } ?? "(no log)"
            return XCTFail("did not reach running: \(manager.status)\n--- log tail ---\n\(tail)")
        }

        func get(_ path: String, key: String?) -> (status: Int?, body: String) {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:8792\(path)")!)
            if let key { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            let result = HTTPResult()
            URLSession.shared.dataTask(with: request) { data, response, _ in
                DispatchQueue.main.async {
                    result.value = ((response as? HTTPURLResponse)?.statusCode, String(decoding: data ?? Data(), as: UTF8.self))
                }
            }.resume()
            spin(timeout: 30) { result.value != nil }
            return result.value ?? (nil, "")
        }

        XCTAssertEqual(get("/health", key: nil).status, 200, "health stays open so the app can watch it")
        XCTAssertEqual(get("/ready", key: nil).status, 200)
        XCTAssertEqual(get("/v1/models", key: nil).status, 401, "the API requires the key")
        XCTAssertEqual(get("/v1/models", key: "wrong").status, 401)
        let models = get("/v1/models", key: key)
        XCTAssertEqual(models.status, 200)
        XCTAssertTrue(models.body.contains("\"\(name)\""), "the model is served under the chosen name")
        XCTAssertTrue(models.body.contains("pdf"), "the projector gives the model image and PDF input")

        manager.stop()
        spin(timeout: 60) { manager.status == .stopped }
        XCTAssertEqual(manager.status, .stopped)

        let log = try String(contentsOfFile: config.logPath, encoding: .utf8)
        XCTAssertFalse(log.contains(key), "the key must not be written to the log")
        XCTAssertTrue(log.contains("env:  SPLASH_CRASH_TRACE=1 SPLASH_API_KEY=REDACTED"))
        XCTAssertTrue(log.contains("--host 0.0.0.0"))
    }

    // MARK: - Mirrored Splash source fingerprints

    /// SHA-256 of the `install/` files whose rules and tables LLMenuBar
    /// mirrors (offline cache checks, assembly layout, GGUF architectures, and
    /// model families), computed from the files at each Splash release's tag
    /// that `SplashBuild.offlineChecksVerified` names. 1.7.8's `assembly.py`,
    /// `models.py` and `gguf.py` have 1.8.0's digests. Of 1.8.1's changes to
    /// them, those LLMenuBar mirrors are `assembly._well_formed`, which takes
    /// a third source named `tokenizer`, and `families.py`, which adds the
    /// tokenizer release; its hub, upstream and models changes leave the
    /// reads of `_cached_commits`, `snapshot_of`, `select_gguf`, `_keeping_table`,
    /// `read_projector` and `selection_link` as they were.
    private static let verifiedSplashFingerprints: [(release: SplashVersion, files: [(file: String, sha256: String)])] = [
        (SplashVersion(1, 8, 0), [
            ("hub.py", "9cb295bf06666bb9b9f1170f9ec6649765071d72cafc6f43ab5d823434a4dad0"),
            ("upstream.py", "cb76c29830e640522ca724dab276a4acddde997fc116c987b1517a4e0c062412"),
            ("assembly.py", "a5fe21acf2afecbd0bac7dd35d039d6b6922456bcb57bd6503a4c56e47aef410"),
            ("models.py", "2c27412d8e6e9d7ec35cc3d4d3fb4107970b4f73b7290617fb1f56497b6f5706"),
            ("gguf.py", "d53789302a2c8ee507bd3039a22264724d471065d0886269aab37679575b29e6"),
            ("families.py", "aa11521dae304434176f055dc4a928dc9c49598e643387c40a18353ba2172691"),
        ]),
        (SplashVersion(1, 8, 1), [
            ("hub.py", "caaae7d918c71e3f2f85159f5b767e9ce2bb628c262fb2df45e4c9e07db46a6a"),
            ("upstream.py", "59535cbad4540e17605de7c14f7b57087cda2b7768a054d1890ca7f3a9ed04a4"),
            ("assembly.py", "5f871d7eaf7c8b5e885ebe0e291574d07cb0161b0a406353a9ed4fff76edd66f"),
            ("models.py", "97121b1597796bf2ab8567fd53feb5ce2f355ab47cf3bee3d798902c91552b5a"),
            ("gguf.py", "e2138c1d0b686f9a97f8b0fa23b56f268bf7e4acb65229dbcd3ae9baa188c9da"),
            ("families.py", "e5678c61509efad966a406d5019af0825bae42641abc7958d82ee4bb61007aaf"),
        ]),
        // 1.8.2 left all six files as they were in 1.8.1.
        (SplashVersion(1, 8, 2), [
            ("hub.py", "caaae7d918c71e3f2f85159f5b767e9ce2bb628c262fb2df45e4c9e07db46a6a"),
            ("upstream.py", "59535cbad4540e17605de7c14f7b57087cda2b7768a054d1890ca7f3a9ed04a4"),
            ("assembly.py", "5f871d7eaf7c8b5e885ebe0e291574d07cb0161b0a406353a9ed4fff76edd66f"),
            ("models.py", "97121b1597796bf2ab8567fd53feb5ce2f355ab47cf3bee3d798902c91552b5a"),
            ("gguf.py", "e2138c1d0b686f9a97f8b0fa23b56f268bf7e4acb65229dbcd3ae9baa188c9da"),
            ("families.py", "e5678c61509efad966a406d5019af0825bae42641abc7958d82ee4bb61007aaf"),
        ]),
        // 1.9.0 changed five of the six files (models.py is as it was). Of its
        // changes, those LLMenuBar mirrors are `assembly._well_formed` and
        // `verify_files`, whose file records no longer hold a change time
        // (an earlier release's, left in a record, is ignored), and
        // `upstream.companion_named`, which leaves a `dflash-*.gguf` out of a
        // repository's targets. Its Muse Glimmer family (families.py, gguf.py,
        // and upstream's projector types and Q4_1 weights) is mirrored only
        // where a checkpoint decides what a start needs: it serves text where
        // its tower is missing (`text_fallback`, so no GGUF projector is
        // required), and an MLX checkpoint's `vision_adapter.*` and
        // `vision_projection.*` count as the tower's (ModelCache). Its hub
        // changes leave the reads of `_cached_commits`, `snapshot_of`,
        // `_keeping_table`, `read_projector` for the families the app knows
        // and `selection_link` as they were.
        (SplashVersion(1, 9, 0), [
            ("hub.py", "b6bce2903c32375efa31afc2351f0bb4ccfa080eda01137dcb9303651ef98c91"),
            ("upstream.py", "0c3f82b10a31cdb91f0a06a468cacc9881722e0fb184bc2d83a6576645390565"),
            ("assembly.py", "221c69e681e618ec04cc0adf6a3cd3ea4087ef01d9d64d53d086a7b3a060f1a9"),
            ("models.py", "97121b1597796bf2ab8567fd53feb5ce2f355ab47cf3bee3d798902c91552b5a"),
            ("gguf.py", "5a8c14119c538ff28483d2c6a103505c172254eff089043744057fea8c697ff3"),
            ("families.py", "8721753db2907fba1f251fa62460181091c75adffc0c7b4e2f7620653404b39f"),
        ]),
        // 1.9.1 changed `hub.py` alone, in `take_system_proxy`, which keeps
        // the entries of the system's proxy exceptions that httpx cannot read
        // out of `no_proxy`; the reads of `_cached_commits`, `snapshot_of`,
        // `_keeping_table`, `read_projector` and `selection_link` are as they
        // were. The other five files are as 1.9.0 has them. `components.py`,
        // which is not mirrored beyond the draft's file names, checks a
        // quantized draft's tensors against its `quantization_config`.
        (SplashVersion(1, 9, 1), [
            ("hub.py", "8f3125917ae58765fcfb71595bd445dcc69aa7a88163ab4d2d7c088bcb8900b6"),
            ("upstream.py", "0c3f82b10a31cdb91f0a06a468cacc9881722e0fb184bc2d83a6576645390565"),
            ("assembly.py", "221c69e681e618ec04cc0adf6a3cd3ea4087ef01d9d64d53d086a7b3a060f1a9"),
            ("models.py", "97121b1597796bf2ab8567fd53feb5ce2f355ab47cf3bee3d798902c91552b5a"),
            ("gguf.py", "5a8c14119c538ff28483d2c6a103505c172254eff089043744057fea8c697ff3"),
            ("families.py", "8721753db2907fba1f251fa62460181091c75adffc0c7b4e2f7620653404b39f"),
        ]),
        // 1.9.2 changed all six. Of its changes, those LLMenuBar mirrors are
        // `assembly._well_formed`, which takes `tower_sources` (written with
        // `families.TOWER_SOURCES` for a tower that was refused or is
        // MLX-affine quantized, and only beside a tower or its refusal), and
        // `hub.pin_owners`, which also counts the owners that recorded a
        // name the disk had before, by its volume's UUID, with a link's
        // parent as the kernel names it (`_kernel_path`); `models.link_selection`
        // now makes a selection link by a relative path, which the app's
        // reads follow as before. Read against 1.9.2's code, the app's
        // `_cached_commits`, `snapshot_of`, `_keeping_table`, `select_gguf`,
        // `companion_named`, `read_projector`, `selection_link` and tower
        // prefixes agree with it, and no family is added: the same eight,
        // with the GGUF architectures the app names. The installed files and
        // a checkout of the release have these hashes.
        (SplashVersion(1, 9, 2), [
            ("hub.py", "d7dc666f0a8d30f2f8de07afc6328f1d66786035be7d4437d703b482c6f27ac2"),
            ("upstream.py", "3ee30ef1f0b6a33699f9fc3f5915563a5c85d8c81e8c0dac15907e47a0668880"),
            ("assembly.py", "83e8570937eea90e370c83954b0d507a9539c9b0384e34f96b826769c251e807"),
            ("models.py", "95bdcc642a908e3f2f2b09b9259cca74e26f4848196fbf5988c195cd31661e9b"),
            ("gguf.py", "52a437370ae0b1152ffc659bcf6b4af0a9bc762f2ce0027486be63b602c5e2bd"),
            ("families.py", "da1ffd340377b52fb9c4f0554dd1ebe213a0be9cc6a1c9929bd352bc767d8b65"),
        ]),
        // 1.9.3 changed all six. Read against 1.9.3's code (not a diff of the
        // two releases), the app's copies of `assembly._well_formed` (which also
        // takes `reasoning` with the `off` of the model's efforts, as 1.9.2's
        // record lacks, and a record without it is written again at the first
        // start), `_cached_commits`, `snapshot_of`, `pin_owners`,
        // `companion_named` and `selection_link` agree with it. What changes
        // the checks: the ninth family, Mistral 5 Nano (`NemoChonk-Nano-95B-A7B`,
        // GGUF architecture `nemochonk`, `text_fallback`, so no projector is
        // required and a text start is allowed), whose tower's tensors have
        // the prefixes `multi_modal_projector.` and `model.multi_modal_projector.`
        // beside the others (`kCheckpointPrefixes`), and `select_vision`
        // taking a Q8_0 projector last for the Qwen families. The installed
        // files and a checkout of the release have these hashes.
        (SplashVersion(1, 9, 3), [
            ("hub.py", "f50a9f733ec3c6b60f449599bbfeca9efc35a32f980229daf87c7ac5718597a4"),
            ("upstream.py", "44fad3d3e6bc81bd4dc2aec73e61f7ce994d12c5adfb5fd39d9d804c8f6cf081"),
            ("assembly.py", "be0bc3be257a201f0f023168c2c3309604bcbb993c80704fa7393a8f7724dd63"),
            ("models.py", "91858f6de1ca05d6a08abc67a11cd81adbc29f812630c4fe82eb20b0bf4076b7"),
            ("gguf.py", "c0ba1147a2958474c026f05062859ce7419c5c8d4aa1ce4a2804167212b0b05b"),
            ("families.py", "90a32819c8b87941827986e67ad51effc100b68116394deffb2cd7941f9d3173"),
        ]),
    ]

    /// The files of the newest recorded release not after `version`: a build
    /// after the newest one is held to its files, so a change shows up as a
    /// mismatch.
    private static func fingerprints(for version: SplashVersion) -> [(file: String, sha256: String)]? {
        verifiedSplashFingerprints
            .filter { $0.release <= version }
            .max { $0.release < $1.release }?
            .files
    }

    /// Locate the `install/` directory holding Splash's Python modules from a
    /// resolved `SplashLauncher`: desktop app bundle, source checkout, or
    /// Homebrew cellar (`bin/splash` -> `libexec/install` or script target).
    static func splashInstallDirectory(for launcher: SplashLauncher) -> URL? {
        let fm = FileManager.default
        func isInstallDir(_ url: URL) -> Bool {
            fm.fileExists(atPath: url.appendingPathComponent("launcher.py").path)
        }
        if launcher.kind == .desktopApp, let script = launcher.leadingArguments.last {
            let dir = URL(fileURLWithPath: script).deletingLastPathComponent()
            if isInstallDir(dir) { return dir }
        }
        let resolved = URL(fileURLWithPath: launcher.executable).resolvingSymlinksInPath()
        let binDir = resolved.deletingLastPathComponent()
        for candidate in [
            binDir.appendingPathComponent("install"),
            binDir.deletingLastPathComponent().appendingPathComponent("libexec/install"),
        ] where isInstallDir(candidate) {
            return candidate
        }
        // Fallback: parse `.../install/launcher.py` from a wrapper script.
        if let text = try? String(contentsOf: resolved, encoding: .utf8),
           let range = text.range(of: #"/[^"\s']+/install/launcher\.py"#, options: .regularExpression) {
            let dir = URL(fileURLWithPath: String(text[range])).deletingLastPathComponent()
            if isInstallDir(dir) { return dir }
        }
        return nil
    }

    static func sha256Hex(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// What differs from the recorded files of the release `version` names, or
    /// of the newest recorded release before it.
    static func fingerprintMismatches(in installDirectory: URL, for version: SplashVersion) -> [String] {
        guard let recorded = fingerprints(for: version) else { return [] }
        var failures: [String] = []
        for entry in recorded {
            let fileURL = installDirectory.appendingPathComponent(entry.file)
            guard let actual = try? sha256Hex(of: fileURL) else {
                failures.append("\(entry.file): missing or unreadable — re-read before adding this release to `offlineChecksVerified`")
                continue
            }
            if actual != entry.sha256 {
                failures.append("\(entry.file): SHA-256 changed (\(actual) != \(entry.sha256)) — re-read before adding this release to `offlineChecksVerified`")
            }
        }
        return failures
    }

    func testMirroredSplashFilesMatchRecordedFingerprints() throws {
        guard let splash = ProcessInfo.processInfo.environment["LLMENUBAR_LIVE_SPLASH"] else {
            throw XCTSkip("set LLMENUBAR_LIVE_SPLASH to check mirrored Splash source fingerprints")
        }
        let launcher = try SplashLauncher.resolve(path: splash).get()
        let build = SplashBuild.inspecting(launcher: launcher)
        if let version = build.version, version < SplashVersion(1, 8, 0) {
            throw XCTSkip("Splash \(build.displayVersion ?? "") predates the 1.8.0 fingerprint baseline")
        }
        let installDir = try XCTUnwrap(
            Self.splashInstallDirectory(for: launcher),
            "could not locate Splash install/ directory from \(splash)"
        )
        // A build that is no release, or a source checkout, is held to the newest.
        let version = build.version ?? SplashVersion(.max, 0, 0)
        let mismatches = Self.fingerprintMismatches(in: installDir, for: version)
        XCTAssertEqual(mismatches, [], mismatches.joined(separator: "\n"))
    }

    func testFingerprintCheckReportsChangedFileAndGuidance() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-fingerprint-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("# changed\n".utf8).write(to: dir.appendingPathComponent("hub.py"))

        for release in Self.verifiedSplashFingerprints {
            let mismatches = Self.fingerprintMismatches(in: dir, for: release.release)
            XCTAssertEqual(mismatches.count, release.files.count, "\(release.release)")
            XCTAssertTrue(mismatches[0].contains("hub.py"))
            XCTAssertTrue(mismatches[0].contains("re-read before adding this release to `offlineChecksVerified`"))
        }
        let newest = Self.verifiedSplashFingerprints.map(\.release).max()
        XCTAssertEqual(newest, SplashVersion(1, 9, 3), "the newest recorded release is the newest verified one")
        XCTAssertEqual(
            Self.fingerprintMismatches(in: dir, for: SplashVersion(1, 9, 4)).count,
            Self.verifiedSplashFingerprints.last?.files.count,
            "a later release is held to the newest recorded files"
        )
    }
}
