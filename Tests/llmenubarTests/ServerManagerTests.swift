// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Darwin
import XCTest

@testable import llmenubar

/// Live orchestration tests. ServerManager owns its collaborators in the app,
/// so these inject a suite-backed configuration, short process graces, a
/// one-second health cadence, a short stability window, and a notification
/// counter. A loopback stub serves the health endpoint; the child process is a
/// script that never binds the port, so the stub owns it.
@MainActor
final class ServerManagerTests: XCTestCase {

    // MARK: - Harness

    private final class NotificationLog {
        private(set) var entries: [(title: String, body: String)] = []

        func record(title: String, body: String) {
            entries.append((title: title, body: body))
        }
    }

    @MainActor
    private final class Harness {
        let manager: ServerManager
        let processManager: ProcessManager
        let stub: LoopbackStubServer
        let notifications = NotificationLog()
        let directory: URL
        let logPath: String
        let readyMarker: URL
        let pidFile: URL
        private let suiteName: String

        init(
            autoRestart: Bool?,
            ignoresSigterm: Bool,
            cleanExitOnSigterm: Bool = false,
            forceKillGrace: TimeInterval,
            portWaitTimeout: TimeInterval,
            stabilityWindow: TimeInterval
        ) throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("llmenubar-manager-\(UUID().uuidString)")
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true
            )
            readyMarker = directory.appendingPathComponent("ready")
            pidFile = directory.appendingPathComponent("pid")

            let serverURL = directory.appendingPathComponent("splash")
            let body: String
            if ignoresSigterm {
                body = "trap '' TERM\ntouch '\(readyMarker.path)'\nexec /bin/sleep 60"
            } else if cleanExitOnSigterm {
                // A server that shuts down cleanly on SIGTERM, with status 0.
                body = """
                trap 'exit 0' TERM
                echo $$ > '\(pidFile.path)'
                touch '\(readyMarker.path)'
                while true; do /bin/sleep 0.05; done
                """
            } else {
                body = "exec /bin/sleep 60"
            }
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: serverURL)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: serverURL.path
            )

            stub = LoopbackStubServer()
            suiteName = "llmenubar-manager-tests-\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))

            let configuration = ServerConfiguration(defaults: defaults)
            if let autoRestart {
                configuration.setAutoRestartServer(autoRestart)
            }
            var config = ServerConfiguration.Config()
            config.splashPath = serverURL.path
            config.huggingFaceModel = "owner/repo:Q4"
            config.host = "127.0.0.1"
            config.port = Int(stub.port)
            config.logPath = directory.appendingPathComponent("server.log").path
            configuration.replace(with: config)
            logPath = config.logPath

            let notificationLog = notifications
            processManager = ProcessManager(
                forceKillGrace: forceKillGrace,
                portWaitTimeout: portWaitTimeout,
                listenPortAvailable: { _, _ in true } // the independent health stub owns this port
            )
            manager = ServerManager(
                config: configuration,
                processManager: processManager,
                healthChecker: HealthChecker(
                    fastInterval: 1,
                    steadyInterval: 1,
                    stallAdvisoryInterval: 3_600,
                    failureThreshold: 3
                ),
                stabilityWindow: stabilityWindow,
                notificationSink: { title, body in
                    notificationLog.record(title: title, body: body)
                }
            )
        }

        /// Launches recorded in the server log; each launch writes one header.
        func launchCount() -> Int {
            guard let log = try? String(contentsOfFile: logPath, encoding: .utf8) else {
                return 0
            }
            return log.components(separatedBy: "=== llmenubar launch").count - 1
        }

        func shutDown() {
            manager.stop()
            stub.stop()
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Spin the main run loop until `condition` holds or `timeout` elapses; a
    /// blocking wait would deadlock the main-queue work these tests drive.
    private func spin(timeout: TimeInterval = 12, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    private func waitFor(
        _ matches: (ServerStatus) -> Bool,
        on manager: ServerManager,
        timeout: TimeInterval = 12
    ) {
        spin(timeout: timeout) { matches(manager.status) }
    }

    private func isRunning(_ status: ServerStatus) -> Bool {
        if case .running = status { return true }
        return false
    }

    // MARK: - Tests

    func testTheSpeedIsFollowedWhileItIsNotShown() throws {
        let harness = try Harness(autoRestart: nil, ignoresSigterm: false,
                                  forceKillGrace: 1, portWaitTimeout: 0.2,
                                  stabilityWindow: 300)
        defer { harness.shutDown() }
        harness.manager.start()
        waitFor(isRunning, on: harness.manager)
        XCTAssertFalse(harness.manager.showsPerformanceInMenuBar)
        let rate = ServerPerformance(phase: .generation, tokensPerSecond: 42)

        harness.processManager.onPerformanceChange?(rate)
        XCTAssertEqual(harness.manager.performance, rate, "followed before it was ever shown")
        harness.manager.setShowsPerformanceInMenuBar(true)
        XCTAssertEqual(harness.manager.performance, rate)
        harness.manager.setShowsPerformanceInMenuBar(false)
        XCTAssertEqual(harness.manager.performance, rate, "turning it off forgets nothing")
    }

    func testQuitWaitsForForcedExitAndSuppressesRestart() throws {
        let harness = try Harness(autoRestart: nil, ignoresSigterm: true,
                                  forceKillGrace: 0.3, portWaitTimeout: 0.2,
                                  stabilityWindow: 300)
        defer { harness.shutDown() }
        harness.manager.start()
        waitFor(isRunning, on: harness.manager)
        spin { FileManager.default.fileExists(atPath: harness.readyMarker.path) }
        let pid = try XCTUnwrap(harness.processManager.currentPID)
        harness.manager.restart()
        var completions = 0
        harness.manager.quit { completions += 1 }
        harness.manager.quit { completions += 1 }
        XCTAssertEqual(completions, 0)
        XCTAssertEqual(harness.manager.status, .stopping)
        harness.manager.start()
        harness.manager.restart()
        harness.manager.stop()
        spin(timeout: 2) { completions == 2 }
        XCTAssertEqual(completions, 2)
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
        XCTAssertFalse(harness.processManager.hasPendingRun)
        XCTAssertEqual(harness.manager.status, .stopped)
        XCTAssertEqual(harness.launchCount(), 1)
        XCTAssertTrue(harness.notifications.entries.isEmpty)
    }

    func testQuitWaitsForResponsiveChildCleanup() throws {
        let harness = try Harness(autoRestart: nil, ignoresSigterm: false,
                                  forceKillGrace: 1, portWaitTimeout: 0.2,
                                  stabilityWindow: 300)
        defer { harness.shutDown() }
        harness.manager.start()
        waitFor(isRunning, on: harness.manager)
        let pid = try XCTUnwrap(harness.processManager.currentPID)
        var completed = false
        harness.manager.quit { completed = true }
        spin(timeout: 2) { completed }
        XCTAssertTrue(completed)
        XCTAssertFalse(harness.processManager.hasPendingRun)
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
        XCTAssertEqual(harness.manager.status, .stopped)
    }

    func testStopDuringManualRestartReturnsToStopped() throws {
        let harness = try Harness(autoRestart: nil, ignoresSigterm: true,
                                  forceKillGrace: 0.2, portWaitTimeout: 0.2,
                                  stabilityWindow: 300)
        defer { harness.shutDown() }
        harness.manager.start()
        waitFor(isRunning, on: harness.manager)
        spin { FileManager.default.fileExists(atPath: harness.readyMarker.path) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: harness.readyMarker.path))
        harness.manager.restart()
        harness.manager.stop()
        waitFor({ $0 == .stopped }, on: harness.manager, timeout: 2)
        XCTAssertEqual(harness.manager.status, .stopped)
        XCTAssertEqual(harness.launchCount(), 1)
        XCTAssertTrue(harness.notifications.entries.isEmpty)
    }

    /// Apply can change the configured log path under a child still writing to
    /// the old one; Open Log must follow the run.
    func testLogPathFollowsTheRunWhileItLives() throws {
        let harness = try Harness(autoRestart: nil, ignoresSigterm: false,
                                  forceKillGrace: 0.5, portWaitTimeout: 0.5, stabilityWindow: 300)
        defer { harness.shutDown() }
        let configuredElsewhere = harness.directory.appendingPathComponent("elsewhere.log").path
        harness.stub.statusCode = 200
        harness.manager.start()
        waitFor(isRunning, on: harness.manager)
        XCTAssertEqual(harness.manager.logPath, harness.logPath)

        var config = harness.manager.configurationSnapshot()
        config.logPath = configuredElsewhere
        harness.manager.config.replace(with: config)
        XCTAssertEqual(harness.manager.logPath, harness.logPath, "the running child still writes to its own")

        harness.manager.stop()
        waitFor({ $0 == .stopped }, on: harness.manager, timeout: 3)
        XCTAssertEqual(harness.manager.logPath, configuredElsewhere)
    }

    func testUnloadedWeightsShowIdleAndBlankTheSpeed() throws {
        let harness = try Harness(
            autoRestart: nil,
            ignoresSigterm: false,
            forceKillGrace: 0.5,
            portWaitTimeout: 0.5,
            stabilityWindow: 300
        )
        defer { harness.shutDown() }

        harness.stub.statusCode = 200
        harness.manager.start()
        waitFor(isRunning, on: harness.manager)
        guard case .running(let pid) = harness.manager.status else {
            return XCTFail("not running: \(harness.manager.status)")
        }
        harness.manager.setShowsPerformanceInMenuBar(true)
        harness.processManager.onPerformanceChange?(
            ServerPerformance(phase: .generation, tokensPerSecond: 74.2)
        )
        XCTAssertEqual(harness.manager.statusText, "Running (PID \(pid))")
        XCTAssertEqual(harness.manager.performance.menuBarRate, "74.2")

        harness.processManager.onWeightsChange?(.released)
        XCTAssertEqual(harness.manager.statusText, "Idle (PID \(pid)) (unloaded)")
        XCTAssertEqual(harness.manager.performance.menuBarRate, "----")

        harness.processManager.onWeightsChange?(.restored)
        XCTAssertEqual(harness.manager.statusText, "Running (PID \(pid))")
    }

    func testUnresponsiveServerIsRestartedOnce() throws {
        let harness = try Harness(
            autoRestart: nil,
            ignoresSigterm: false,
            forceKillGrace: 0.5,
            portWaitTimeout: 0.5,
            stabilityWindow: 300
        )
        defer { harness.shutDown() }

        harness.stub.statusCode = 200
        harness.manager.start()
        waitFor(isRunning, on: harness.manager)
        XCTAssertTrue(isRunning(harness.manager.status))
        XCTAssertEqual(harness.launchCount(), 1)

        harness.stub.statusCode = 500
        waitFor({ $0 == .stopping }, on: harness.manager)
        XCTAssertEqual(harness.manager.status, .stopping)
        waitFor({ $0 == .restarting }, on: harness.manager)
        XCTAssertEqual(harness.manager.status, .restarting)

        // Answer again before the replacement's polls: one 500 in that run is
        // below the threshold.
        harness.stub.statusCode = 200
        waitFor(isRunning, on: harness.manager)
        XCTAssertTrue(isRunning(harness.manager.status))
        XCTAssertEqual(harness.launchCount(), 2, "exactly one automatic relaunch")
        XCTAssertEqual(harness.notifications.entries.count, 1)
        XCTAssertEqual(harness.notifications.entries.first?.title, "The engine was unresponsive")
        XCTAssertEqual(
            harness.notifications.entries.first?.body.contains("has been restarted"),
            true
        )
    }

    func testSecondFailureInsideTheWindowIsReportedWithoutAnotherRestart() throws {
        let harness = try Harness(
            autoRestart: nil,
            ignoresSigterm: false,
            forceKillGrace: 0.5,
            portWaitTimeout: 0.5,
            stabilityWindow: 300
        )
        defer { harness.shutDown() }

        harness.stub.statusCode = 200
        harness.manager.start()
        waitFor(isRunning, on: harness.manager)

        harness.stub.statusCode = 500
        waitFor({ $0 == .restarting }, on: harness.manager)
        harness.stub.statusCode = 200
        waitFor(isRunning, on: harness.manager)
        XCTAssertEqual(harness.launchCount(), 2)

        // The second failure arrives before a replacement has been healthy for
        // the stability window, so the episode is spent.
        harness.stub.statusCode = 500
        waitFor({ if case .error = $0 { return true }; return false }, on: harness.manager)
        guard case .error(let reason) = harness.manager.status else {
            XCTFail("expected .error")
            return
        }
        XCTAssertTrue(reason.contains("unreachable"), reason)

        spin(timeout: 2) { harness.launchCount() > 2 }
        XCTAssertEqual(harness.launchCount(), 2, "a spent episode must not restart again")
        guard case .error = harness.manager.status else {
            XCTFail("expected .error")
            return
        }
        XCTAssertEqual(harness.notifications.entries.count, 2)
        XCTAssertEqual(
            harness.notifications.entries.last?.body.contains("Automatic restart is not repeating."),
            true
        )
    }

    func testCancellingDuringTheAutoRestartWindowLeavesItStopped() throws {
        let harness = try Harness(
            autoRestart: nil,
            ignoresSigterm: false,
            forceKillGrace: 0.5,
            portWaitTimeout: 2.0,
            stabilityWindow: 300
        )
        defer { harness.shutDown() }

        harness.stub.statusCode = 200
        harness.manager.start()
        waitFor(isRunning, on: harness.manager)

        harness.stub.statusCode = 500
        waitFor({ $0 == .restarting }, on: harness.manager)
        harness.manager.stop()
        XCTAssertEqual(harness.manager.status, .stopped)

        // The port-wait timer is still armed; its callback must be dropped, and
        // the pending restart notice must not survive the cancellation.
        spin(timeout: 3) { harness.launchCount() > 1 }
        XCTAssertEqual(harness.launchCount(), 1)
        XCTAssertEqual(harness.manager.status, .stopped)
        XCTAssertTrue(harness.notifications.entries.isEmpty)
    }

    func testManualStopDuringTheGraceLeavesItStoppedAndSilent() throws {
        let harness = try Harness(
            autoRestart: nil,
            ignoresSigterm: true,
            forceKillGrace: 2.0,
            portWaitTimeout: 0.5,
            stabilityWindow: 300
        )
        defer { harness.shutDown() }

        harness.stub.statusCode = 200
        harness.manager.start()
        waitFor(isRunning, on: harness.manager)

        harness.stub.statusCode = 500
        waitFor({ $0 == .stopping }, on: harness.manager)
        let requestsAtDecision = harness.stub.requestsRead
        harness.manager.stop()
        XCTAssertEqual(harness.manager.status, .stopping, "the frozen child is still alive")

        // Past the grace the forced kill lands; the reaper must call it a user
        // stop: no notification, no relaunch.
        waitFor({ $0 == .stopped }, on: harness.manager, timeout: 6)
        XCTAssertEqual(harness.manager.status, .stopped)
        spin(timeout: 2) { harness.stub.requestsRead > requestsAtDecision }
        XCTAssertEqual(harness.stub.requestsRead, requestsAtDecision, "polling must stay stopped")
        XCTAssertEqual(harness.launchCount(), 1)
        XCTAssertTrue(harness.notifications.entries.isEmpty)
    }

    func testAFailedStartAtLaunchWaitsThenIsNotifiedNotAlerted() throws {
        let harness = try Harness(
            autoRestart: nil,
            ignoresSigterm: false,
            forceKillGrace: 0.5,
            portWaitTimeout: 0.5,
            stabilityWindow: 300
        )
        defer { harness.shutDown() }
        try FileManager.default.removeItem(at: harness.directory.appendingPathComponent("splash"))
        var failures: [ServerLaunchFailure] = []
        harness.manager.onLaunchFailure = { failures.append($0) }

        let began = Date()
        harness.manager.startAtLaunch(timeout: 1)
        XCTAssertEqual(harness.manager.status, .starting)
        waitFor({ if case .error = $0 { return true }; return false }, on: harness.manager)

        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(began), 1)
        XCTAssertEqual(failures.map(\.source), [.atLaunch])
        XCTAssertEqual(harness.notifications.entries.map(\.title), ["The engine could not start"])
        XCTAssertEqual(harness.launchCount(), 0)
    }

    func testAStartAtLaunchGoesOnceItsFileAppears() throws {
        let harness = try Harness(
            autoRestart: nil,
            ignoresSigterm: false,
            forceKillGrace: 0.5,
            portWaitTimeout: 0.5,
            stabilityWindow: 300
        )
        defer { harness.shutDown() }
        let splash = harness.directory.appendingPathComponent("splash")
        let aside = harness.directory.appendingPathComponent("splash-aside")
        try FileManager.default.moveItem(at: splash, to: aside)
        harness.stub.statusCode = 200

        harness.manager.startAtLaunch(timeout: 30)
        spin(timeout: 0.7) { false }
        XCTAssertEqual(harness.manager.status, .starting)
        XCTAssertEqual(harness.launchCount(), 0)
        try FileManager.default.moveItem(at: aside, to: splash)
        waitFor(isRunning, on: harness.manager, timeout: 5)

        XCTAssertTrue(isRunning(harness.manager.status))
        XCTAssertEqual(harness.launchCount(), 1)
        XCTAssertTrue(harness.notifications.entries.isEmpty)
    }

    func testStoppingAStartAtLaunchThatWaitsEndsTheWait() throws {
        let harness = try Harness(
            autoRestart: nil,
            ignoresSigterm: false,
            forceKillGrace: 0.5,
            portWaitTimeout: 0.5,
            stabilityWindow: 300
        )
        defer { harness.shutDown() }
        try FileManager.default.removeItem(at: harness.directory.appendingPathComponent("splash"))
        var failures: [ServerLaunchFailure] = []
        harness.manager.onLaunchFailure = { failures.append($0) }

        harness.manager.startAtLaunch(timeout: 1)
        harness.manager.stop()
        XCTAssertEqual(harness.manager.status, .stopped)
        spin(timeout: 1.6) { false }

        XCTAssertEqual(harness.manager.status, .stopped)
        XCTAssertTrue(failures.isEmpty)
        XCTAssertTrue(harness.notifications.entries.isEmpty)
    }

    /// A local model is prepared in Splash's data folder, with the family's
    /// draft from the model cache unless a draft folder is named, whether or not
    /// the start is offline; an installed Hugging Face model needs no cache
    /// offline, which `HF_HUB_OFFLINE` asks for as `--offline` does.
    func testALocalModelAndTheEnvironmentsOfflineSettingAreChecked() throws {
        let gone = "/Volumes/llmenubar-no-such-volume"
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-local-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = directory.appendingPathComponent("m.gguf")
        try Data("GGUF".utf8).write(to: model)
        let draftFolder = directory.appendingPathComponent("draft")
        try FileManager.default.createDirectory(at: draftFolder, withIntermediateDirectories: true)

        var local = ServerConfiguration.Config()
        local.splashPath = "/bin/sh"
        local.modelSource = .local
        local.modelPath = model.path
        local.languageOnly = true
        local.logPath = directory.appendingPathComponent("log").path
        local.environment = "HF_HUB_CACHE=\(gone)/hub"
        XCTAssertEqual(ProcessManager.missingFile(for: local, processEnvironment: [:]),
                       "the model cache's volume \(gone) is not mounted",
                       "no draft folder: the family's draft comes from the cache")
        var named = local
        named.draftModel = draftFolder.path
        XCTAssertNil(ProcessManager.missingFile(for: named, processEnvironment: [:]),
                     "a draft folder leaves the cache unread")
        var offlineLocal = local
        offlineLocal.offline = true
        XCTAssertEqual(ProcessManager.missingFile(for: offlineLocal, processEnvironment: [:]),
                       "the model cache's volume \(gone) is not mounted",
                       "offline does not excuse a local model's draft")

        // A folder with a tiktoken tokenizer alone is served with its release's
        // tokenizer files, from the cache, whatever draft is named.
        let mlx = directory.appendingPathComponent("mlx")
        try FileManager.default.createDirectory(at: mlx, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: mlx.appendingPathComponent("config.json"))
        try Data("x".utf8).write(to: mlx.appendingPathComponent("tiktoken.model"))
        try Data("x".utf8).write(to: mlx.appendingPathComponent("model.safetensors"))
        var tiktoken = named
        tiktoken.modelPath = mlx.path
        XCTAssertEqual(ProcessManager.missingFile(for: tiktoken, processEnvironment: [:]),
                       "the model cache's volume \(gone) is not mounted",
                       "the tokenizer comes from the cache")
        try Data("{}".utf8).write(to: mlx.appendingPathComponent("tokenizer.json"))
        XCTAssertNil(ProcessManager.missingFile(for: tiktoken, processEnvironment: [:]),
                     "a tokenizer.json of its own leaves the cache unread")

        var data = named
        data.environment = "SPLASH_DATA_DIR=\(gone)/splash"
        XCTAssertEqual(ProcessManager.missingFile(for: data, processEnvironment: [:]),
                       "the Splash data folder's volume \(gone) is not mounted",
                       "a local model is prepared in the data folder too")

        var hub = ServerConfiguration.Config()
        hub.splashPath = "/bin/sh"
        hub.modelSource = .huggingFace
        hub.huggingFaceModel = "owner/repo:Q4"
        hub.logPath = directory.appendingPathComponent("log").path
        hub.environment = "HF_HUB_CACHE=\(gone)/hub"
        XCTAssertEqual(ProcessManager.missingFile(for: hub, processEnvironment: [:]),
                       "the model cache's volume \(gone) is not mounted")
        for value in ["1", "on", "YES", "True"] {
            var offline = hub
            offline.environment += "\nHF_HUB_OFFLINE=\(value)"
            XCTAssertTrue(offline.startsOffline(process: [:]), value)
            XCTAssertNil(ProcessManager.missingFile(for: offline, processEnvironment: [:]), value)
            XCTAssertEqual(ProcessManager.awaitedFile(for: offline, processEnvironment: [:]),
                           "the model cache's volume \(gone) is not mounted", value)
        }
        var inherited = hub
        inherited.environment = "HF_HUB_CACHE=\(gone)/hub"
        XCTAssertNil(ProcessManager.missingFile(for: inherited, processEnvironment: ["HF_HUB_OFFLINE": "1"]),
                     "the variable the app inherited counts too")
        var off = hub
        off.environment += "\nHF_HUB_OFFLINE=0"
        XCTAssertFalse(off.startsOffline(process: ["HF_HUB_OFFLINE": "1"]), "the environment setting wins")
        XCTAssertEqual(ProcessManager.missingFile(for: off, processEnvironment: ["HF_HUB_OFFLINE": "1"]),
                       "the model cache's volume \(gone) is not mounted")
    }

    func testTheLaunchChecksTheVolumesAndFoldersItNeeds() throws {
        let gone = "/Volumes/llmenubar-no-such-volume"
        var config = ServerConfiguration.Config()
        config.splashPath = "/bin/sh"
        config.modelSource = .huggingFace
        config.huggingFaceModel = "owner/repo:Q4"
        config.logPath = NSTemporaryDirectory() + "llmenubar-test.log"
        config.modelCacheDirectory = NSTemporaryDirectory()
        XCTAssertNil(ProcessManager.missingFile(for: config, processEnvironment: [:]))

        var cache = config
        cache.modelCacheDirectory = gone + "/hub"
        XCTAssertEqual(ProcessManager.missingFile(for: cache, processEnvironment: [:]),
                       "the model cache's volume \(gone) is not mounted")

        var environmentCache = config
        environmentCache.modelCacheDirectory = ""
        environmentCache.environment = "HF_HUB_CACHE=\(gone)/hub"
        XCTAssertEqual(ProcessManager.missingFile(for: environmentCache, processEnvironment: [:]),
                       "the model cache's volume \(gone) is not mounted")

        let model = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-local-\(UUID().uuidString).gguf")
        try Data("GGUF".utf8).write(to: model)
        defer { try? FileManager.default.removeItem(at: model) }
        var localWithHubAdapter = cache
        localWithHubAdapter.modelSource = .local
        localWithHubAdapter.modelPath = model.path
        localWithHubAdapter.languageOnly = true
        localWithHubAdapter.loopAdapterPath = "owner/adapters:folder"
        XCTAssertNil(ProcessManager.missingFile(for: localWithHubAdapter, processEnvironment: [:]),
                     "a local model's launch does not use the model cache setting")

        var offline = cache
        offline.offline = true
        XCTAssertNil(ProcessManager.preflightFailure(for: offline, processEnvironment: [:]),
                     "working offline, an installed model starts without the cache")
        XCTAssertEqual(ProcessManager.awaitedFile(for: offline, processEnvironment: [:]),
                       "the model cache's volume \(gone) is not mounted")
        var offlineFromEnvironment = environmentCache
        offlineFromEnvironment.offline = true
        XCTAssertNil(ProcessManager.preflightFailure(for: offlineFromEnvironment, processEnvironment: [:]))
        var online = cache
        online.offline = false
        XCTAssertEqual(ProcessManager.preflightFailure(for: online, processEnvironment: [:]),
                       "the model cache's volume \(gone) is not mounted")

        var dataDirectory = config
        dataDirectory.environment = "SPLASH_DATA_DIR=\(gone)/splash"
        XCTAssertEqual(ProcessManager.missingFile(for: dataDirectory, processEnvironment: [:]),
                       "the Splash data folder's volume \(gone) is not mounted")
        XCTAssertEqual(
            ProcessManager.missingFile(for: config, processEnvironment: ["SPLASH_DATA_DIR": gone + "/splash"]),
            "the Splash data folder's volume \(gone) is not mounted"
        )

        var socket = config
        socket.host = "unix:\(gone)/splash.sock"
        XCTAssertEqual(ProcessManager.missingFile(for: socket, processEnvironment: [:]),
                       "The folder for the socket does not exist: \(gone).")
        var relativeSocket = config
        relativeSocket.host = "unix:relative.sock"
        XCTAssertNil(ProcessManager.missingFile(for: relativeSocket, processEnvironment: [:]),
                     "a relative socket is not waited for")
        XCTAssertNotNil(ProcessManager.preflightFailure(for: relativeSocket, processEnvironment: [:]),
                        "validation refuses it")

        var ssdCache = config
        ssdCache.persistentCache = true
        ssdCache.cacheDirectory = gone + "/ssd"
        XCTAssertEqual(ProcessManager.missingFile(for: ssdCache, processEnvironment: [:]),
                       "the SSD cache folder's volume \(gone) is not mounted")

        var draft = config
        draft.draftModel = gone + "/draft"
        XCTAssertEqual(ProcessManager.missingFile(for: draft, processEnvironment: [:]),
                       "draft model folder not found at \(gone)/draft")

        var log = config
        log.logPath = gone + "/engine.log"
        XCTAssertEqual(ProcessManager.missingFile(for: log, processEnvironment: [:]),
                       "the log's volume \(gone) is not mounted")
    }

    func testAnUnreadableAPIKeyStopsEveryStart() throws {
        let suiteName = "llmenubar-manager-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let secrets = MemorySecretStore()
        let first = ServerConfiguration(defaults: defaults, secrets: secrets)
        var config = ServerConfiguration.Config()
        // Missing, so a wait would follow if the key did not stop it first.
        config.splashPath = "/nonexistent/llmenubar-splash"
        config.huggingFaceModel = "owner/repo:Q4"
        config.host = "0.0.0.0"
        config.apiKey = "secret-key"
        first.replace(with: config)
        XCTAssertNil(first.save())

        let neverKeyedSuite = "llmenubar-manager-tests-\(UUID().uuidString)"
        let neverKeyedDefaults = try XCTUnwrap(UserDefaults(suiteName: neverKeyedSuite))
        defer { UserDefaults.standard.removePersistentDomain(forName: neverKeyedSuite) }
        let neverKeyed = ServerConfiguration(defaults: neverKeyedDefaults, secrets: MemorySecretStore())
        var keyless = config
        keyless.apiKey = ""
        neverKeyed.replace(with: keyless)
        XCTAssertNil(neverKeyed.save())
        XCTAssertFalse(ServerConfiguration(defaults: neverKeyedDefaults, secrets: MemorySecretStore()).apiKeyIsUnreadable,
                       "a key never set is not unreadable")

        secrets.failure = SecretStoreError(status: -25_293)
        let refused = ServerConfiguration(defaults: defaults, secrets: secrets)
        XCTAssertTrue(refused.apiKeyIsUnreadable)
        var titles: [String] = []
        let manager = ServerManager(config: refused, notificationSink: { title, _ in titles.append(title) })
        var failures: [ServerLaunchFailure] = []
        manager.onLaunchFailure = { failures.append($0) }

        manager.startAtLaunch(timeout: 30)
        XCTAssertEqual(manager.status, .error(ServerManager.unreadableAPIKeyMessage))
        XCTAssertEqual(failures.map(\.source), [.atLaunch])
        XCTAssertEqual(titles, ["The engine could not start"])

        manager.start()
        XCTAssertEqual(failures.map(\.source), [.atLaunch, .manual])
        XCTAssertFalse(manager.status.holdsServerProcess)
    }

    func testAnAPIKeyTheKeychainDidNotSaveStopsTheNextStart() throws {
        let suiteName = "llmenubar-manager-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let secrets = MemorySecretStore()
        let first = ServerConfiguration(defaults: defaults, secrets: secrets)
        first.setStartsServerAtLaunch(true)
        var config = ServerConfiguration.Config()
        config.splashPath = "/bin/sh"
        config.huggingFaceModel = "owner/repo:Q4"
        config.host = "0.0.0.0"
        config.apiKey = "secret-key"
        first.replace(with: config)
        secrets.failure = SecretStoreError(status: -25_293)
        XCTAssertNotNil(first.save(), "the write failure is reported")

        secrets.failure = nil
        let reloaded = ServerConfiguration(defaults: defaults, secrets: secrets)
        XCTAssertTrue(reloaded.startsServerAtLaunch)
        XCTAssertEqual(reloaded.snapshot().apiKey, "")
        XCTAssertTrue(reloaded.apiKeyIsUnreadable)

        // Only entering a key lifts the block.
        var cleared = reloaded.snapshot()
        cleared.apiKey = ""
        reloaded.replace(with: cleared)
        XCTAssertNil(reloaded.save())
        XCTAssertTrue(ServerConfiguration(defaults: defaults, secrets: secrets).apiKeyIsUnreadable,
                      "an Apply that leaves the field empty keeps the block, as for a refused read")
        var entered = reloaded.snapshot()
        entered.apiKey = "new-key"
        reloaded.replace(with: entered)
        XCTAssertNil(reloaded.save())
        XCTAssertFalse(ServerConfiguration(defaults: defaults, secrets: secrets).apiKeyIsUnreadable)
    }

    func testAReplacementKeyTheKeychainDidNotSaveDoesNotBringBackTheOldOne() throws {
        let suiteName = "llmenubar-manager-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let secrets = MemorySecretStore()
        let first = ServerConfiguration(defaults: defaults, secrets: secrets)
        first.setStartsServerAtLaunch(true)
        var config = ServerConfiguration.Config()
        config.splashPath = "/bin/sh"
        config.huggingFaceModel = "owner/repo:Q4"
        config.host = "127.0.0.1"
        config.apiKey = "old-key"
        first.replace(with: config)
        XCTAssertNil(first.save())

        config.host = "0.0.0.0"
        config.apiKey = "new-key"
        first.replace(with: config)
        secrets.failure = SecretStoreError(status: -25_293)
        XCTAssertNotNil(first.save())
        XCTAssertEqual(first.snapshot().apiKey, "new-key", "this run keeps the key it was given")

        secrets.failure = nil
        let reloaded = ServerConfiguration(defaults: defaults, secrets: secrets)
        XCTAssertEqual(reloaded.snapshot().host, "0.0.0.0")
        XCTAssertEqual(reloaded.snapshot().apiKey, "", "the replaced key is not loaded")
        XCTAssertTrue(reloaded.apiKeyIsUnreadable)
        let manager = ServerManager(config: reloaded, notificationSink: { _, _ in })
        manager.startAtLaunch(timeout: 0)
        XCTAssertEqual(manager.status, .error(ServerManager.unreadableAPIKeyMessage))

        var entered = reloaded.snapshot()
        entered.apiKey = "newer-key"
        reloaded.replace(with: entered)
        XCTAssertNil(reloaded.save())
        let fixed = ServerConfiguration(defaults: defaults, secrets: secrets)
        XCTAssertFalse(fixed.apiKeyIsUnreadable)
        XCTAssertEqual(fixed.snapshot().apiKey, "newer-key")
    }

    func testAKeychainFailureOnASaveThatLeavesTheKeyAloneBlocksNothing() throws {
        for key in ["kept-key", ""] {
            let suiteName = "llmenubar-manager-tests-\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
            let secrets = MemorySecretStore()
            let first = ServerConfiguration(defaults: defaults, secrets: secrets)
            var config = ServerConfiguration.Config()
            config.splashPath = "/bin/sh"
            config.huggingFaceModel = "owner/repo:Q4"
            config.host = "0.0.0.0"
            config.apiKey = key
            first.replace(with: config)
            XCTAssertNil(first.save())

            let reopened = ServerConfiguration(defaults: defaults, secrets: secrets)
            var resized = reopened.snapshot()
            resized.logMaxSizeMB = 20
            reopened.replace(with: resized)
            secrets.failure = SecretStoreError(status: -25_293)
            XCTAssertNotNil(reopened.save())
            secrets.failure = nil

            let reloaded = ServerConfiguration(defaults: defaults, secrets: secrets)
            XCTAssertFalse(reloaded.apiKeyIsUnreadable, "key \(key.isEmpty ? "none" : key)")
            XCTAssertEqual(reloaded.snapshot().apiKey, key)
            XCTAssertNil(reloaded.save())
            XCTAssertFalse(ServerConfiguration(defaults: defaults, secrets: secrets).apiKeyIsUnreadable)
        }
    }

    func testAFailedManualStartIsAlertedNotNotified() throws {
        let harness = try Harness(
            autoRestart: nil,
            ignoresSigterm: false,
            forceKillGrace: 0.5,
            portWaitTimeout: 0.5,
            stabilityWindow: 300
        )
        defer { harness.shutDown() }
        try FileManager.default.removeItem(at: harness.directory.appendingPathComponent("splash"))
        var failures: [ServerLaunchFailure] = []
        harness.manager.onLaunchFailure = { failures.append($0) }

        harness.manager.start()
        waitFor({ if case .error = $0 { return true }; return false }, on: harness.manager)

        XCTAssertEqual(failures.map(\.source), [.manual])
        XCTAssertTrue(harness.notifications.entries.isEmpty)
    }

    func testTheStartAtLaunchPreferencePersists() throws {
        let suiteName = "llmenubar-manager-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let manager = ServerManager(config: ServerConfiguration(defaults: defaults))
        XCTAssertFalse(manager.startsServerAtLaunch)

        manager.setStartsServerAtLaunch(true)

        XCTAssertTrue(manager.startsServerAtLaunch)
        XCTAssertTrue(ServerConfiguration(defaults: defaults).startsServerAtLaunch)
    }

    func testAutoRestartOffReportsAndNeverRelaunches() throws {
        let harness = try Harness(
            autoRestart: false,
            ignoresSigterm: false,
            forceKillGrace: 0.5,
            portWaitTimeout: 0.5,
            stabilityWindow: 300
        )
        defer { harness.shutDown() }

        harness.stub.statusCode = 200
        harness.manager.start()
        waitFor(isRunning, on: harness.manager)

        harness.stub.statusCode = 500
        waitFor({ if case .error = $0 { return true }; return false }, on: harness.manager)
        spin(timeout: 2) { harness.launchCount() > 1 }
        XCTAssertEqual(harness.launchCount(), 1)
        XCTAssertEqual(harness.notifications.entries.count, 1)
        XCTAssertEqual(harness.notifications.entries.first?.title, "The engine stopped")
        XCTAssertEqual(
            harness.notifications.entries.first?.body.contains("Automatic restart is off."),
            true
        )
        XCTAssertEqual(
            harness.notifications.entries.first?.body.contains("not repeating"),
            false,
            "a disabled preference must not claim a spent episode"
        )
    }

    func testAStaleStabilityItemDoesNotClearANewerRunsEpisode() throws {
        let harness = try Harness(
            autoRestart: nil,
            ignoresSigterm: false,
            forceKillGrace: 0.5,
            portWaitTimeout: 0.5,
            stabilityWindow: 8
        )
        defer { harness.shutDown() }

        harness.stub.statusCode = 200
        harness.manager.start()
        waitFor(isRunning, on: harness.manager)
        let firstHealthyAt = Date()

        // First incident restarts automatically into run B.
        harness.stub.statusCode = 500
        waitFor({ $0 == .restarting }, on: harness.manager)
        harness.stub.statusCode = 200
        waitFor(isRunning, on: harness.manager)
        XCTAssertEqual(harness.launchCount(), 2)

        // Let run A's stability item fire while B is still running, before B's
        // own window closes.
        spin(timeout: 12) { Date().timeIntervalSince(firstHealthyAt) >= 8.5 }
        XCTAssertTrue(isRunning(harness.manager.status), "B must still be running when A's item fires")

        harness.stub.statusCode = 500
        waitFor({ if case .error = $0 { return true }; return false }, on: harness.manager)
        spin(timeout: 2) { harness.launchCount() > 2 }
        XCTAssertEqual(harness.launchCount(), 2, "A's stale item must not clear B's episode")
        XCTAssertEqual(harness.notifications.entries.count, 2)
    }

    func testAnExternallyTerminatedServerIsRestarted() throws {
        let harness = try Harness(
            autoRestart: nil,
            ignoresSigterm: false,
            cleanExitOnSigterm: true,
            forceKillGrace: 0.5,
            portWaitTimeout: 0.5,
            stabilityWindow: 300
        )
        defer { harness.shutDown() }

        harness.stub.statusCode = 200
        harness.manager.start()
        waitFor(isRunning, on: harness.manager)

        // The script exits 0 when SIGTERM arrives, which is what Splash
        // does; `pkill` is therefore a clean exit the app did not request.
        spin(timeout: 5) { FileManager.default.fileExists(atPath: harness.pidFile.path) }
        let pidText = try String(contentsOfFile: harness.pidFile.path, encoding: .utf8)
        let pid = try XCTUnwrap(Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(kill(pid, SIGTERM), 0)

        // It must be reported and restarted, not silently left stopped.
        waitFor({ $0 == .restarting }, on: harness.manager)
        waitFor(isRunning, on: harness.manager)
        XCTAssertEqual(harness.launchCount(), 2)
        XCTAssertEqual(harness.notifications.entries.count, 1)
        XCTAssertEqual(
            harness.notifications.entries.first?.title,
            "The engine stopped unexpectedly"
        )
        XCTAssertEqual(
            harness.notifications.entries.first?.body.contains("has been restarted"),
            true
        )
    }

    func testAManualStartResetsTheAutoRestartLedger() throws {
        let harness = try Harness(
            autoRestart: nil,
            ignoresSigterm: false,
            forceKillGrace: 0.5,
            portWaitTimeout: 0.5,
            stabilityWindow: 300
        )
        defer { harness.shutDown() }

        // Spend the episode: one automatic restart, then a second failure that
        // is reported instead of repeated.
        harness.stub.statusCode = 200
        harness.manager.start()
        waitFor(isRunning, on: harness.manager)
        harness.stub.statusCode = 500
        waitFor({ $0 == .restarting }, on: harness.manager)
        harness.stub.statusCode = 200
        waitFor(isRunning, on: harness.manager)
        harness.stub.statusCode = 500
        waitFor({ if case .error = $0 { return true }; return false }, on: harness.manager)
        XCTAssertEqual(harness.launchCount(), 2)

        // The hand-started run earns a fresh attempt even though the stability
        // window never elapsed.
        harness.stub.statusCode = 200
        harness.manager.start()
        waitFor(isRunning, on: harness.manager)
        XCTAssertEqual(harness.launchCount(), 3)

        harness.stub.statusCode = 500
        waitFor({ $0 == .restarting }, on: harness.manager)
        harness.stub.statusCode = 200
        waitFor(isRunning, on: harness.manager)
        XCTAssertEqual(harness.launchCount(), 4, "the manual start must clear the ledger")
    }
}
