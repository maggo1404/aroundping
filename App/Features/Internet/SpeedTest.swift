import AroundPingCore
import SwiftUI

/// State of the running speed test and the stored history.
@Observable final class SpeedTest {
    enum Phase { case idle, latency, download, upload, done }

    let run = ToolRun()
    private(set) var phase = Phase.idle
    private(set) var bitsPerSecond = 0.0
    private(set) var progress = 0.0
    private(set) var latency: TimeInterval?
    private(set) var jitter: TimeInterval?
    private(set) var result: SpeedTestResult?
    private(set) var history: [SpeedTestResult] = []
    private(set) var stoppedForCellular = false

    /// A failed or stopped run must not look as if it were still measuring.
    private var shownPhase: Phase { run.isRunning || phase == .done ? phase : .idle }

    var isIdle: Bool { shownPhase == .idle }

    var phaseTitle: LocalizedStringResource {
        switch shownPhase {
        case .idle: LocalizedStringResource("Speed Test")
        case .latency: LocalizedStringResource("Measuring Latency")
        case .download: LocalizedStringResource("Measuring Download")
        case .upload: LocalizedStringResource("Measuring Upload")
        case .done: LocalizedStringResource("Download Speed")
        }
    }

    var headline: String {
        switch shownPhase {
        case .idle, .latency: "–"
        case .download, .upload: Format.speed(bitsPerSecond)
        case .done: result.map { Format.speed($0.download) } ?? "–"
        }
    }

    func start(services: NetworkServices, store: DataStore, kind: NetworkInfo.Kind) {
        reset()
        stoppedForCellular = false
        phase = .latency
        run.start {
            let monitor = Task {
                guard kind != .cellular else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    let transport = await services.networkInfo.currentTransport()
                    if Task.isCancelled { return }
                    if transport == .cellular {
                        self.stop()
                        self.stoppedForCellular = true
                        return
                    }
                }
            }
            defer { monitor.cancel() }
            for try await event in services.speedTest.run(kind: kind) {
                if Task.isCancelled { return }
                switch event {
                case .latency(let value, let variation):
                    self.latency = value
                    self.jitter = variation
                case .downloading(let speed, let progress):
                    self.phase = .download
                    self.bitsPerSecond = speed
                    self.progress = progress
                case .uploading(let speed, let progress):
                    self.phase = .upload
                    self.bitsPerSecond = speed
                    self.progress = progress
                case .finished(let result):
                    self.result = result
                    self.latency = result.latency
                    self.jitter = result.jitter
                    self.phase = .done
                    // The measurement stays on screen even if it cannot be stored.
                    try? await store.add(result)
                    self.history = await store.speedTests()
                }
            }
            if !Task.isCancelled && self.phase != .done { throw NetworkToolError.timedOut }
        }
    }

    func stop() {
        run.stop()
        reset()
    }

    func load(from store: DataStore) async {
        history = await store.speedTests()
    }

    func delete(_ ids: [UUID], from store: DataStore) async {
        for id in ids { try? await store.deleteSpeedTest(id) }
        history = await store.speedTests()
    }

    private func reset() {
        phase = .idle
        bitsPerSecond = 0
        progress = 0
        latency = nil
        jitter = nil
        result = nil
    }
}
