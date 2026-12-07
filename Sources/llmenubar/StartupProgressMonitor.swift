// SPDX-FileCopyrightText: Copyright James Martin
// SPDX-License-Identifier: MIT

import Foundation

/// Run-scoped sampling. Slow file/cache work never blocks the main actor.
@MainActor
final class StartupProgressMonitor {
    typealias Sampler = @Sendable (ServerConfiguration.Config, Date) async -> StartupPhase
    private let sampler: Sampler
    init(sampler: @escaping Sampler = { config, began in
        await Task.detached(priority: .utility) { StartupProgressMonitor.sample(configuration: config, began: began) }.value
    }) { self.sampler = sampler }
    isolated deinit { task?.cancel() }
    var onChange: ((StartupPhase) -> Void)?
    private var task: Task<Void, Never>?
    private var generation = 0
    func start(configuration: ServerConfiguration.Config) {
        stop()
        let issued = generation
        let began = Date()
        let sampler = sampler
        task = Task { [weak self] in
            while !Task.isCancelled {
                let phase = await sampler(configuration, began)
                guard !Task.isCancelled, self?.generation == issued else { return }
                self?.onChange?(phase)
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }
    func stop() {
        generation &+= 1
        task?.cancel()
        task = nil
        onChange?(.starting)
    }
    nonisolated static func sample(configuration: ServerConfiguration.Config, began: Date) -> StartupPhase {
        var phase = StartupPhase.detect(logTail: ServerLogDiagnostics.logTail(logPath: configuration.logPath))
        if var download = phase.download, isLoopAdapterRepository(download.repository, in: configuration) {
            download.isLoopAdapter = true
            phase = .downloading(download)
        }
        // Splash 1.7.6 logs the bytes of the transfer itself, a line at each
        // tenth and at least every 30 seconds; they are the figure. An older
        // Splash logs none, and the cache folder's bytes stand in.
        if var download = phase.download, download.receivedBytes == nil, let repository = download.repository {
            let location = configuration.effectiveModelCacheLocation
            let bytes = ModelCache.receivedBytes(repository: repository, in: location.path, since: began)
            download.receivedBytes = bytes > 0 ? bytes : nil
            phase = .downloading(download)
        }
        return phase
    }

    /// Whether `repository` is the repository of the configured loop adapter,
    /// and not also the model's. Hub names are not case-sensitive.
    nonisolated static func isLoopAdapterRepository(_ repository: String?, in configuration: ServerConfiguration.Config) -> Bool {
        guard let repository = repository?.lowercased(),
              let adapter = SplashOptionValues.hubLoopAdapter(configuration.loopAdapterPath),
              adapter.repository.lowercased() == repository else { return false }
        let modelRepository = configuration.huggingFaceModel
            .split(separator: ":", maxSplits: 1).first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        return modelRepository != repository
    }
}
