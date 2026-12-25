// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import XCTest

@testable import llmenubar

@MainActor
final class ServerFailureTests: XCTestCase {
    func testEarlyExitReportsSplashDiagnosticInsteadOfUsageText() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-early-exit-\(UUID().uuidString)")
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: directory) }

        // What an argument-parser failure looks like: usage first, and the
        // complaint last.
        let splashURL = directory.appendingPathComponent("splash")
        let script = """
        #!/bin/sh
        echo 'usage: splash serve [-h] --model OWNER/REPO[:VARIANT] [--model-dir PATH]' >&2
        echo '                    [--port PORT] [--host ADDRESS]' >&2
        echo 'splash serve: error: argument --port: port must be between 1 and 65535' >&2
        exit 2
        """
        try Data(script.utf8).write(to: splashURL)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: splashURL.path)

        let server = ServerManager()
        var configuration = server.configurationSnapshot()
        configuration.splashPath = splashURL.path
        configuration.huggingFaceModel = "owner/repo:Q4"
        configuration.logPath = directory.appendingPathComponent("server.log").path
        configuration.port = 62_491
        server.config.replace(with: configuration)

        let failed = expectation(description: "launch failure reported")
        var failure: ServerLaunchFailure?
        server.onLaunchFailure = {
            failure = $0
            failed.fulfill()
        }

        server.start()
        await fulfillment(of: [failed], timeout: 2)

        let expected = "splash serve: error: argument --port: port must be between 1 and 65535"
        XCTAssertEqual(failure?.message, expected)
        XCTAssertEqual(server.status, .error(expected))
    }

    func testFailureDestinationFollowsCorrectiveSettingsPane() {
        XCTAssertEqual(
            ServerLaunchFailure(
                message: "vision projector not readable at /tmp/mmproj.gguf",
                source: .manual
            ).settingsDestination,
            .model
        )
        XCTAssertEqual(
            ServerLaunchFailure(
                message: "model not found at /tmp/missing.gguf",
                source: .manual
            ).settingsDestination,
            .model
        )
        XCTAssertEqual(
            ServerLaunchFailure(
                message: "[Errno 48] Address already in use",
                source: .manual
            ).settingsDestination,
            .server
        )
        XCTAssertEqual(
            ServerLaunchFailure(
                message: "requires 40 GB of memory but the memory limit is 24 GB",
                source: .manual
            ).settingsDestination,
            .memory
        )
        XCTAssertEqual(
            ServerLaunchFailure(message: "splash not executable", source: .manual).settingsDestination,
            .general
        )
        XCTAssertEqual(
            ServerLaunchFailure(message: "the log's volume /Volumes/aa is not mounted", source: .atLaunch)
                .settingsDestination,
            .diagnostics
        )
        XCTAssertEqual(
            ServerLaunchFailure(message: "Unable to open server log at /tmp/x.log", source: .manual)
                .settingsDestination,
            .diagnostics
        )
        XCTAssertEqual(
            ServerLaunchFailure(message: ServerManager.unreadableAPIKeyMessage, source: .atLaunch)
                .settingsDestination,
            .api
        )
    }

    func testFailureTitlesDistinguishStartAndRestart() {
        let manual = ServerLaunchFailure(message: "bad configuration", source: .manual)

        XCTAssertEqual(manual.notificationTitle, "The engine could not start")
        XCTAssertEqual(ServerLaunchFailure(message: "bad", source: .restart).notificationTitle,
                       "The engine could not restart")
    }

    func testManualStartPublishesOneFailureEvent() {
        let server = ServerManager()
        var configuration = server.configurationSnapshot()
        configuration.splashPath = "/tmp/llmenubar-missing-\(UUID().uuidString)"
        server.config.replace(with: configuration)
        var failures: [ServerLaunchFailure] = []
        server.onLaunchFailure = { failures.append($0) }

        server.start()

        XCTAssertEqual(failures.count, 1)
        XCTAssertEqual(failures.first?.source, .manual)
        XCTAssertTrue(failures.first?.message.contains("not found") == true)
    }

    func testNotificationBodyIsTruncatedForLongFailures() {
        let message = String(repeating: "x", count: 300)
        let failure = ServerLaunchFailure(message: message, source: .restart)

        XCTAssertEqual(failure.notificationBody.count, 240)
        XCTAssertTrue(failure.notificationBody.hasSuffix("…"))
    }

    func testOrdinarySettingsDoesNotRequestGeneralPane() {
        defer { UserDefaults.standard.removeObject(forKey: SettingsNavigation.pendingPaneKey) }
        SettingsNavigation.request(.memory)
        SettingsNavigation.open()
        XCTAssertNil(SettingsNavigation.consumePendingPane())
        SettingsNavigation.open(.api)
        XCTAssertEqual(SettingsNavigation.consumePendingPane(), .api)
    }

    func testSettingsNavigationConsumesPendingDestination() {
        UserDefaults.standard.removeObject(forKey: SettingsNavigation.pendingPaneKey)
        XCTAssertNil(SettingsNavigation.consumePendingPane())

        SettingsNavigation.request(.memory)
        XCTAssertEqual(SettingsNavigation.consumePendingPane(), .memory)
        XCTAssertNil(SettingsNavigation.consumePendingPane())
    }

    func testFailuresOfTheNewOptionsOpenThePaneThatSetsThem() {
        let cases: [(message: String, pane: ServerSettingsDestination)] = [
            ("A server already holds the socket /tmp/s.sock. An engine from an earlier session may still be running", .server),
            ("chat template not readable at /tmp/chat.jinja", .model),
            ("loop_adapter_mlx.json not readable in the loop adapter folder at /tmp/default_t3", .model),
            ("loop adapter folder not found at /tmp/default_t3", .model),
            ("error: argument --loop-adapter: must name a folder holding loop_adapter_mlx.json", .model),
            ("a loop adapter runs on a Qwen4 target alone", .model),
            ("Invalid server configuration: This engine has no --loop-adapter option. Update the engine, or clear this setting.", .model),
            ("the custom chat template serves no request: its prompts for the model do not end with a generation prompt", .model),
            ("Invalid server configuration: This engine has no --cached-states option. Update the engine, or clear this setting.", .memory),
            ("Invalid server configuration: This engine has no --reasoning-effort option. Update the engine, or clear this setting.", .requests),
            ("--default-reasoning-effort (SPLASH_DEFAULT_REASONING_EFFORT) sets the effort of requests that set none", .requests),
            ("Invalid server configuration: This engine has no --sampling-default option. Update the engine, or clear this setting.", .requests),
            ("Invalid server configuration: This engine has no --max-concurrent-requests option. Update the engine, or clear this setting.", .requests),
            ("--recalibrate-ane needs the Neural Engine --disable-ane turns off", .memory),
            ("Invalid server configuration: This engine has no --weights option. Update the engine, or clear this setting.", .memory),
            ("Invalid server configuration: This engine has no --activations option. Update the engine, or clear this setting.", .memory),
            ("Invalid server configuration: --kv-format nvfp4 needs a Qwen4-35B-A3B model", .memory),
            ("Invalid server configuration: This engine has no --ple-file-cache option. Update the engine, or clear this setting.", .memory),
            ("Invalid server configuration: This engine has no --shutdown-timeout option. Update the engine, or clear this setting.", .requests),
            ("Invalid server configuration: This engine has no --decode-gap option. Update the engine, or clear this setting.", .requests),
            ("Invalid server configuration: This engine has no --queue-size option. Update the engine, or clear this setting.", .requests),
            ("splash serve: error: argument --decode-gap: must be whole milliseconds from 1 to 30000", .requests),
            ("Invalid server configuration: This engine has no --draft-revision option. Update the engine, or clear this setting.", .model),
            ("Invalid server configuration: This engine has no --cache-history-spacing option. Update the engine, or clear this setting.", .cache),
            ("splash serve: error: --cache-history-spacing needs the SSD cache, which --max-cache-disk 0 turns off", .cache),
            ("Invalid server configuration: This engine has no --max-cache-disk-writes option. Update the engine, or clear this setting.", .cache),
            ("splash serve: error: --persistent-cache needs the SSD cache", .cache),
            ("splash serve: error: argument --cache-dir: not a directory", .cache),
            ("the model's weights file cannot be read", .model),
            ("owner/repo has no mlx/default_t5/loop_adapter_mlx.json", .model),
            ("cannot resolve owner/repo: HF_HUB_OFFLINE is set; the Hub cache records no commit for the default branch", .model),
            ("Invalid server configuration: This engine has no --strict-thinking option. Update the engine, or clear this setting.", .requests),
            ("The 4-bit KV cache runs on a Qwen4-35B-A3B model only. Choose another KV cache.", .memory),
            ("The 4-bit (INT4) KV cache runs on a Muse Glimmer model only. Choose another KV cache.", .memory),
            ("This engine has no 4-bit KV cache for Muse Glimmer. Update the engine to Splash 1.9.1 or later, or choose another KV cache.", .memory),
            ("Invalid server configuration: This engine has no --expert-file-cache option. Update the engine, or clear this setting.", .memory),
            ("A quantized draft runs on a Muse Glimmer model only. Choose a BF16 draft.", .model),
            ("its vision tower: the tower is quantized in a format Splash does not load; use --language-only to serve text only", .model),
        ]
        for (message, pane) in cases {
            XCTAssertEqual(ServerLaunchFailure(message: message, source: .manual).settingsDestination, pane, message)
        }
    }
}
