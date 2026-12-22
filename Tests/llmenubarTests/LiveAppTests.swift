// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import XCTest

@testable import llmenubar

/// Runs the built app as a user's scripts meet it: a bundle with its own
/// identifier and settings, a stub engine on a free port, `osascript` for the
/// commands and SIGTERM for the quit. It opens an app and sends it Apple events,
/// which macOS may ask the user to allow, so it runs only when asked:
///
///     swift build
///     LLMENUBAR_LIVE_APP=1 LLMENUBAR_LIVE_SPLASH=/opt/homebrew/bin/splash \
///     swift test --filter LiveAppTests
///
/// The real Splash answers `--version` and `serve --help`, which the app reads;
/// the stub stands in for `serve`. Nothing of the user's own installation is
/// touched: the bundle identifier, the settings and the port are the test's.
@MainActor
final class LiveAppTests: XCTestCase {

    private func run(_ path: String, _ arguments: [String], timeout: TimeInterval = 60) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, "\(error)") }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { process.terminate() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func script(_ identifier: String, _ command: String) -> (status: Int32, output: String) {
        run("/usr/bin/osascript", ["-e", "tell application id \"\(identifier)\" to \(command)"])
    }

    private func listeningProcesses(onPort port: Int) -> [String] {
        run("/usr/sbin/lsof", ["-ti", "tcp:\(port)", "-sTCP:LISTEN"]).output
            .split(separator: "\n").map(String.init)
    }

    private func wait(_ timeout: TimeInterval, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { Thread.sleep(forTimeInterval: 0.2) }
    }

    func testScriptsStartAndStopTheServerAndASIGTERMQuitStopsIt() throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["LLMENUBAR_LIVE_APP"] == "1", let splash = environment["LLMENUBAR_LIVE_SPLASH"] else {
            throw XCTSkip("set LLMENUBAR_LIVE_APP=1 and LLMENUBAR_LIVE_SPLASH to run the built app")
        }
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard FileManager.default.isExecutableFile(atPath: root.appendingPathComponent(".build/debug/llmenubar").path) else {
            throw XCTSkip("run swift build first")
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-liveapp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let identifier = "com.jiiim.llmenubar.livetest.\(UUID().uuidString.prefix(8).lowercased())"
        // The bundle script writes only under .build, by a relative path.
        let bundleDirectory = ".build/livetest-\(UUID().uuidString.prefix(8).lowercased())"
        let app = root.appendingPathComponent(bundleDirectory).appendingPathComponent("LLMenuBar.app")
        let port = TestHost.freePort()

        // The engine: Splash itself for what the app asks of it first, a
        // listener on the port for `serve`.
        let stub = directory.appendingPathComponent("splash")
        try Data("""
            #!/bin/sh
            [ "$1" = serve ] && [ "$2" != --help ] || exec '\(splash)' "$@"
            exec /usr/bin/python3 -I -c "
            import http.server
            class H(http.server.BaseHTTPRequestHandler):
                def do_GET(s):
                    s.send_response(200); s.send_header('Content-Length','2'); s.end_headers(); s.wfile.write(b'ok')
                def log_message(*a): pass
            http.server.HTTPServer(('127.0.0.1',\(port)),H).serve_forever()
            "
            """.utf8).write(to: stub)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        defer {
            _ = run("/usr/bin/pkill", ["-f", app.path])
            for pid in listeningProcesses(onPort: port) { _ = run("/bin/kill", [pid]) }
            UserDefaults.standard.removePersistentDomain(forName: identifier)
            _ = run("/usr/bin/defaults", ["delete", identifier])
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: app.deletingLastPathComponent())
        }

        // The bundle, as the release scripts make it.
        let bundle = Process()
        bundle.currentDirectoryURL = root
        bundle.executableURL = URL(fileURLWithPath: "/bin/bash")
        bundle.arguments = ["scripts/create-app-bundle.sh", "debug", "\(bundleDirectory)/LLMenuBar.app", "0.0.0", "1", identifier, "26.0", ""]
        bundle.standardOutput = FileHandle.nullDevice
        bundle.standardError = FileHandle.nullDevice
        try bundle.run()
        bundle.waitUntilExit()
        XCTAssertEqual(bundle.terminationStatus, 0, "the bundle script failed")

        // Settings of its own: this engine, this port, a start at launch.
        var config = ServerConfiguration.Config()
        config.splashPath = stub.path
        config.huggingFaceModel = "owner/repo:Q4"
        config.host = "127.0.0.1"
        config.port = port
        config.logPath = directory.appendingPathComponent("engine.log").path
        let defaults = try XCTUnwrap(UserDefaults(suiteName: identifier))
        defaults.set(try JSONEncoder().encode(config), forKey: "llmenubar.config")
        defaults.set(true, forKey: "llmenubar.startServerAtLaunch")
        defaults.set(false, forKey: "llmenubar.confirmQuitWhileServerActive")
        defaults.synchronize()

        // A bundle outside /Applications is not known to LaunchServices until told.
        _ = run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister", ["-f", app.path])
        let opened = run("/usr/bin/open", [app.path])
        XCTAssertEqual(opened.status, 0, opened.output)
        var status = ""
        wait(40) { status = script(identifier, "get server status").output; return status == "running" }
        XCTAssertEqual(status, "running", "the server started at launch")
        XCTAssertEqual(listeningProcesses(onPort: port).count, 1)

        let stopped = script(identifier, "stop server")
        XCTAssertEqual(stopped.status, 0, stopped.output)
        XCTAssertEqual(script(identifier, "get server status").output, "stopped")
        XCTAssertTrue(listeningProcesses(onPort: port).isEmpty, "the engine is gone when stop server returns")

        XCTAssertEqual(script(identifier, "start server").status, 0)
        wait(40) { script(identifier, "get server status").output == "running" }
        XCTAssertEqual(script(identifier, "get server status").output, "running")

        // SIGTERM: the app quits, and the engine goes with it.
        let pids = run("/usr/bin/pgrep", ["-f", app.path + "/Contents/MacOS/llmenubar"]).output
            .split(separator: "\n").compactMap { Int32($0) }
        let pid = try XCTUnwrap(pids.first, "the app is running")
        kill(pid, SIGTERM)
        wait(40) { kill(pid, 0) != 0 }
        XCTAssertNotEqual(kill(pid, 0), 0, "the app exited on SIGTERM")
        XCTAssertTrue(listeningProcesses(onPort: port).isEmpty, "the engine did not outlive the app")
    }
}
