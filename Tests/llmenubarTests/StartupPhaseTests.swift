// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import XCTest
@testable import llmenubar

final class StartupPhaseTests: XCTestCase {
    private let header = """
    === llmenubar launch 2026-11-12 01:31:53 ===
    exec: /opt/homebrew/bin/splash
    argv: serve --model unsloth/Qwen3.8-27B-GGUF:UD-Q6_K --host 127.0.0.1 --port 8000
    ---

    """

    func testNothingWrittenYetIsStarting() {
        XCTAssertEqual(StartupPhase.detect(logTail: ""), .starting)
        XCTAssertEqual(StartupPhase.detect(logTail: header), .starting)
    }

    func testTheFetchLineStartsADownloadAndReportsItsSize() {
        let log = header + "Installing unsloth/Qwen3.8-27B-GGUF:UD-Q6_K as Qwen3.8-27B (gguf).\n"
            + "Fetching 1 file(s), 21.98 GB, from unsloth/Qwen3.8-27B-GGUF@4af51b3542f7; cached files are reused.\n"
        XCTAssertEqual(StartupPhase.detect(logTail: log), .downloading(.init(repository: "unsloth/Qwen3.8-27B-GGUF", totalBytes: 21_980_000_000)))
    }

    func testSplash180AnnouncesAnUpdateFromACachedCopyAsADownload() {
        let log = header
            + "Updating model.gguf from 85a51187d937's copy: 2.10 GB of its 21.98 GB changed.\n"
        XCTAssertEqual(StartupPhase.detect(logTail: log), .downloading(.init(totalBytes: 2_100_000_000)))
        // The fallback lines announce no download of their own.
        let whole = header + "Most of model.gguf changed since 85a51187d937; downloading it whole.\n"
        XCTAssertEqual(StartupPhase.detect(logTail: whole), .starting)
    }

    func testAProgressBarBelowAHundredPercentIsADownload() {
        let log = header
            + "Fetching 1 file(s), 21.98 GB, from unsloth/Qwen3.8-27B-GGUF@4af51b3542f7; cached files are reused.\n\n"
            + "Fetching 2 files:   0%|          | 0/2 [00:00<?, ?it/s]\r"
            + "Fetching 2 files:  50%|█████     | 1/2 [00:00<00:00,  7.01it/s]"
        XCTAssertEqual(
            StartupPhase.detect(logTail: log),
            .downloading(.init(repository: "unsloth/Qwen3.8-27B-GGUF", totalBytes: 21_980_000_000))
        )
    }

    func testSplash176ReportsADownloadInLinesOfItsOwn() {
        let log = header
            + "Installing unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M as Qwen4-35B-A3B (gguf); draft RadixArk/Qwen4-35B-A3B-Dflash2; vision enabled.\n"
            + "Fetching 3 file(s), 36.09 GB, from unsloth/Qwen4-35B-A3B-GGUF@85a51187d937; cached files are reused.\n"
            + "Downloading unsloth/Qwen4-35B-A3B-GGUF: 0.00 of 36.09 GB (0%)\n"
        XCTAssertEqual(
            StartupPhase.detect(logTail: log),
            .downloading(.init(repository: "unsloth/Qwen4-35B-A3B-GGUF", totalBytes: 36_090_000_000, receivedBytes: 0, loggedPercent: 0))
        )
        let later = log + "Downloading unsloth/Qwen4-35B-A3B-GGUF: 10.00 of 36.09 GB (27%)\n"
        let phase = StartupPhase.detect(logTail: later)
        XCTAssertEqual(phase.download?.receivedBytes, 10_000_000_000)
        XCTAssertEqual(phase.statusText, "Downloading model: 27% (10 of 36 GB)…")
        let draft = header + "Downloading RadixArk/Qwen4-35B-A3B-Dflash2: 0.08 of 0.79 GB (10%)\n"
        XCTAssertEqual(StartupPhase.detect(logTail: draft).download?.repository, "RadixArk/Qwen4-35B-A3B-Dflash2")
        // A finished download, or output after it, is no longer one.
        XCTAssertEqual(StartupPhase.detect(logTail: later + "Downloading unsloth/Qwen4-35B-A3B-GGUF: 36.09 of 36.09 GB (100%)\n"), .starting)
        XCTAssertEqual(StartupPhase.detect(logTail: later + "Loading weights…\n"), .starting)
    }

    func testAFinishedBarOrLaterOutputEndsTheDownload() {
        let bar = "Fetching 2 files: 100%|██████████| 2/2 [00:30<00:00, 0.07it/s]"
        XCTAssertEqual(StartupPhase.detect(logTail: header + bar), .starting)
        XCTAssertEqual(
            StartupPhase.detect(logTail: header + "Fetching 2 files:  50%|█████     | 1/2\r" + bar + "\nLoading weights…\n"),
            .starting
        )
    }

    func testAnEarlierLaunchesDownloadDoesNotCount() {
        let earlier = header + "Fetching 1 file(s), 21.98 GB, from x; cached files are reused.\n"
            + "Fetching 2 files:  50%|█████     | 1/2\n"
        let log = earlier + header.replacingOccurrences(of: "01:31:53", with: "02:00:00")
        XCTAssertEqual(StartupPhase.detect(logTail: log), .starting)
    }

    func testAFetchOfFilesAlreadyCachedIsNotADownload() {
        // Small fetches that finish at once leave a completed bar as the last line.
        XCTAssertEqual(
            StartupPhase.detect(logTail: header + "Fetching 2 files: 100%|██████████| 2/2 [00:00<00:00, 2528.97it/s]\n"),
            .starting
        )
    }

    func testStatusWording() {
        XCTAssertNil(StartupPhase.starting.statusText)
        XCTAssertEqual(StartupPhase.downloading(.init()).statusText, "Downloading model…")
        XCTAssertEqual(
            StartupPhase.downloading(.init(totalBytes: 21_980_000_000)).statusText,
            "Downloading model (22 GB)…"
        )
        XCTAssertEqual(
            StartupPhase.downloading(.init(totalBytes: 4_400_000_000)).statusText,
            "Downloading model (4.4 GB)…"
        )
        XCTAssertEqual(
            StartupPhase.downloading(.init(totalBytes: 22_000_000_000, receivedBytes: 9_020_000_000)).statusText,
            "Downloading model: 41% (9.0 of 22 GB)…"
        )
    }

    func testPercentNeedsBothNumbersAndNeverPassesAHundred() {
        XCTAssertNil(StartupPhase.Download(totalBytes: 100, receivedBytes: nil).percent)
        XCTAssertNil(StartupPhase.Download(totalBytes: 100, receivedBytes: 0).percent)
        XCTAssertNil(StartupPhase.Download(totalBytes: nil, receivedBytes: 50).percent)
        XCTAssertEqual(StartupPhase.Download(totalBytes: 100, receivedBytes: 50).percent, 50)
        XCTAssertEqual(StartupPhase.Download(totalBytes: 100, receivedBytes: 500).percent, 100)
    }
}

/// The progress shown is the log's where Splash logs the bytes of the
/// transfer, and the cache folder's where it does not.
final class StartupProgressSampleTests: XCTestCase {
    private func sample(logged: String, written: Int64?) throws -> StartupPhase.Download? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-sample-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appendingPathComponent("engine.log")
        let text = "=== llmenubar launch 2026-12-04 02:00:00 ===\nargv: serve\n---\n"
            + "Fetching 3 file(s), 36.09 GB, from unsloth/Qwen4-35B-A3B-GGUF@85a51187d937; cached files are reused.\n"
            + logged
        try Data(text.utf8).write(to: log)
        let cache = directory.appendingPathComponent("hub")
        if let written {
            let blobs = cache.appendingPathComponent("models--unsloth--Qwen4-35B-A3B-GGUF/blobs")
            try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
            let partial = blobs.appendingPathComponent("abc123.x7f.incomplete")
            FileManager.default.createFile(atPath: partial.path, contents: nil)
            let handle = try FileHandle(forWritingTo: partial)
            try handle.truncate(atOffset: UInt64(written))
            try handle.close()
        }
        var config = ServerConfiguration.Config()
        config.huggingFaceModel = "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"
        config.logPath = log.path
        config.modelCacheDirectory = cache.path
        return StartupProgressMonitor.sample(configuration: config, began: Date().addingTimeInterval(-60)).download
    }

    func testTheLogsFigureStandsWhenTheFolderHoldsLessOrNothing() throws {
        let line = "Downloading unsloth/Qwen4-35B-A3B-GGUF: 10.00 of 36.09 GB (27%)\n"
        XCTAssertEqual(try sample(logged: line, written: nil)?.receivedBytes, 10_000_000_000)
        XCTAssertEqual(try sample(logged: line, written: 900_000_000)?.receivedBytes, 10_000_000_000)
    }

    func testTheLogsFigureStandsWhateverTheFolderHolds() throws {
        // Another download into the repository must not count as this one's.
        let line = "Downloading unsloth/Qwen4-35B-A3B-GGUF: 10.00 of 36.09 GB (27%)\n"
        XCTAssertEqual(try sample(logged: line, written: 50_000_000_000)?.receivedBytes, 10_000_000_000)
    }

    func testALoggedZeroPercentIsNoProgressYet() throws {
        let start = try sample(logged: "Downloading unsloth/Qwen4-35B-A3B-GGUF: 0.00 of 36.09 GB (0%)\n", written: nil)
        XCTAssertNil(start?.percent)
        XCTAssertEqual(StartupPhase.downloading(try XCTUnwrap(start)).statusText, "Downloading model (36 GB)…")
    }

    func testALoggedZeroPercentIsNotFiguredFromRoundedGigabytes() throws {
        let start = try sample(logged: "Downloading unsloth/Qwen4-35B-A3B-GGUF: 0.01 of 0.79 GB (0%)\n", written: nil)
        XCTAssertNil(start?.percent, "0.01 of 0.79 figures to 1")
    }

    func testALoggedPercentageShowsWhereTheGigabytesRoundToZero() throws {
        let small = try sample(logged: "Downloading RadixArk/Qwen4-35B-A3B-Dflash2: 0.00 of 0.04 GB (10%)\n", written: nil)
        XCTAssertEqual(small?.percent, 10)
        XCTAssertEqual(StartupPhase.downloading(try XCTUnwrap(small)).statusText, "Downloading model: 10%…")
    }

    func testTheLoggedPercentageIsShownNotOneFiguredFromRoundedGigabytes() throws {
        let eighty = try sample(logged: "Downloading RadixArk/Qwen4-35B-A3B-Dflash2: 0.63 of 0.79 GB (80%)\n", written: nil)
        XCTAssertEqual(eighty?.percent, 80, "0.63 of 0.79 figures to 79")
        let nearly = try sample(logged: "Downloading unsloth/Qwen4-35B-A3B-GGUF: 0.79 of 0.79 GB (99%)\n", written: nil)
        XCTAssertEqual(nearly?.percent, 99, "0.79 of 0.79 figures to 100")
    }

    func testTheFolderCountsWhereTheLogHasNoProgressLine() throws {
        XCTAssertNil(try sample(logged: "", written: nil)?.receivedBytes)
        XCTAssertEqual(try sample(logged: "", written: 5_000_000_000)?.receivedBytes, 5_000_000_000)
    }
}

/// The manager reads a starting engine's output and words the status by it.
@MainActor
final class StartupPhaseManagerTests: XCTestCase {
    private func spin(timeout: TimeInterval, until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
    }

    func testADownloadIsReportedWhileStartingAndForgottenAfterwards() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-phase-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let splash = directory.appendingPathComponent("splash")
        let script = """
        #!/bin/sh
        echo 'Fetching 1 file(s), 21.98 GB, from unsloth/Qwen3.8-27B-GGUF@4af51b3542f7; cached files are reused.'
        exec /bin/sleep 30
        """
        try Data(script.utf8).write(to: splash)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: splash.path)

        let suite = "llmenubar-manager-tests-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let configuration = ServerConfiguration(defaults: defaults)
        var config = ServerConfiguration.Config()
        config.splashPath = splash.path
        config.huggingFaceModel = "unsloth/Qwen3.8-27B-GGUF:UD-Q6_K"
        config.logPath = directory.appendingPathComponent("engine.log").path
        config.port = 62_493
        let cache = directory.appendingPathComponent("hub")
        config.modelCacheDirectory = cache.path
        configuration.replace(with: config)

        let manager = ServerManager(
            config: configuration,
            healthChecker: HealthChecker(fastInterval: 1, steadyInterval: 2),
            notificationSink: { _, _ in }
        )
        defer { manager.stop() }

        XCTAssertEqual(manager.statusText, "Stopped")
        manager.start()
        XCTAssertEqual(manager.status, .starting)
        spin(timeout: 10) { manager.startupPhase.isDownloading }
        XCTAssertEqual(manager.startupPhase.download?.repository, "unsloth/Qwen3.8-27B-GGUF")
        XCTAssertEqual(manager.statusText, "Downloading model (22 GB)…")

        // Bytes that arrive in the cache folder become a percentage.
        let blobs = cache.appendingPathComponent("models--unsloth--Qwen3.8-27B-GGUF/blobs")
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
        let partial = blobs.appendingPathComponent("abc123.x7f.incomplete")
        FileManager.default.createFile(atPath: partial.path, contents: nil)
        let handle = try FileHandle(forWritingTo: partial)
        try handle.truncate(atOffset: 5_495_000_000)
        try handle.close()
        spin(timeout: 6) { manager.statusText.contains("25%") }
        XCTAssertEqual(manager.statusText, "Downloading model: 25% (5.5 of 22 GB)…")

        manager.stop()
        spin(timeout: 10) { manager.status == .stopped }
        XCTAssertEqual(manager.startupPhase, .starting)
        XCTAssertEqual(manager.statusText, "Stopped")
    }

    func testAMalformedSizeIsNoSizeNotATrap() {
        XCTAssertEqual(StartupPhase.bytes(gigabytes: 2.5), 2_500_000_000)
        for bad in [Double.infinity, .nan, -1, 1e300, 9.3e9] {
            XCTAssertNil(StartupPhase.bytes(gigabytes: bad), "\(bad)")
        }
        let digits = String(repeating: "9", count: 400)
        let tail = "=== llmenubar launch x ===\nFetching 3 file(s), \(digits).5 GB, from owner/repo\n"
        guard case .downloading(let download) = StartupPhase.detect(logTail: tail) else {
            return XCTFail("the line is still a download")
        }
        XCTAssertNil(download.totalBytes)
    }
}

/// The loop adapter's download is not the model's, and the line says which.
final class LoopAdapterProgressTests: XCTestCase {
    private func config(adapter: String = "RadixArk/looped:mlx/default_t3", log: String) throws -> ServerConfiguration.Config {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("llmenubar-adapter-progress-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("engine.log")
        try Data(("=== llmenubar launch 2026-12-04 02:00:00 ===\nargv: serve\n---\n" + log).utf8).write(to: file)
        var config = ServerConfiguration.Config()
        config.huggingFaceModel = "unsloth/Qwen4-35B-A3B-GGUF:UD-Q4_K_M"
        config.loopAdapterPath = adapter
        config.logPath = file.path
        config.modelCacheDirectory = directory.appendingPathComponent("hub").path
        return config
    }

    func testTheAdaptersRepositoryIsCalledTheLoopAdapter() throws {
        let adapter = try config(log: "Downloading RadixArk/looped: 0.01 of 0.02 GB (50%)\n")
        let phase = StartupProgressMonitor.sample(configuration: adapter, began: Date())
        XCTAssertEqual(phase.statusText, "Downloading loop adapter: 50%…")

        let intro = try config(log: "Fetching 2 file(s), 0.02 GB, from RadixArk/looped@abc123; cached files are reused.\n")
        XCTAssertEqual(StartupProgressMonitor.sample(configuration: intro, began: Date()).statusText, "Downloading loop adapter (0.0 GB)…")
    }

    func testTheModelsRepositoryIsStillCalledTheModel() throws {
        let model = try config(log: "Downloading unsloth/Qwen4-35B-A3B-GGUF: 10.00 of 36.09 GB (27%)\n")
        XCTAssertEqual(StartupProgressMonitor.sample(configuration: model, began: Date()).statusText, "Downloading model: 27% (10 of 36 GB)…")
        let noAdapter = try config(adapter: "", log: "Downloading RadixArk/looped: 0.01 of 0.02 GB (50%)\n")
        XCTAssertEqual(StartupProgressMonitor.sample(configuration: noAdapter, began: Date()).statusText, "Downloading model: 50%…")
    }

    func testTheNameIsMatchedWithoutRegardToCaseAndNeverForTheModelsOwnRepository() throws {
        var config = try config(log: "")
        XCTAssertTrue(StartupProgressMonitor.isLoopAdapterRepository("radixark/LOOPED", in: config))
        XCTAssertFalse(StartupProgressMonitor.isLoopAdapterRepository("RadixArk/other", in: config))
        XCTAssertFalse(StartupProgressMonitor.isLoopAdapterRepository(nil, in: config))
        config.huggingFaceModel = "RadixArk/looped:Q4"
        XCTAssertFalse(StartupProgressMonitor.isLoopAdapterRepository("RadixArk/looped", in: config), "the model's own repository is the model")
    }
}
