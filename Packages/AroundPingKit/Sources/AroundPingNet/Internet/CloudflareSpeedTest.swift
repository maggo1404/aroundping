import AroundPingCore
import Foundation
import Synchronization
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Speed test against speed.cloudflare.com, the public endpoint behind Cloudflare's own test page.
public struct CloudflareSpeedTest: SpeedTesting {
    struct Configuration: Sendable {
        var base: URL
        var phaseDuration: TimeInterval = 9
        var streams = 4
        var latencySamples = 9
        var latencyTimeout: TimeInterval = 5
        /// How long nothing may move before the connection counts as lost; nil = half the phase.
        var stallTimeout: TimeInterval?
        /// Mobile data is paid for: a phase ends once this much has moved.
        var cellularByteCap = 250_000_000
        var isConnected: @Sendable () -> Bool = { LocalNetwork.hasConnection(InterfaceAddress.all()) }
    }

    private let configuration: Configuration

    public init() {
        self.init(configuration: Configuration(base: URL(string: "https://speed.cloudflare.com")!))
    }

    init(configuration: Configuration) {
        self.configuration = configuration
    }

    public func run(kind: NetworkInfo.Kind) -> AsyncThrowingStream<SpeedTestEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let session = TransferSession()
                defer { session.invalidate() }
                do {
                    try await measure(kind, session: session) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func measure(_ kind: NetworkInfo.Kind, session: TransferSession,
                         emit: @escaping @Sendable (SpeedTestEvent) -> Void) async throws {
        let latency = try await measureLatency(session, kind: kind)
        emit(.latency(latency.median, jitter: latency.jitter))
        // Before the transfers: afterwards the server may be rate limiting us.
        let info = await metadata(session, kind: kind)
        let download = try await phase(.download, kind: kind, session: session) {
            emit(.downloading(bitsPerSecond: $0, progress: $1))
        }
        var upload: Double?
        do {
            upload = try await phase(.upload, kind: kind, session: session) {
                emit(.uploading(bitsPerSecond: $0, progress: $1))
            }
        } catch is NetworkToolError {
            // The finished download is worth keeping; the upload stays nil, i.e. not measured.
        }
        try Task.checkCancellation()
        emit(.finished(SpeedTestResult(date: Date(), download: download, upload: upload, latency: latency.median,
                                       jitter: latency.jitter, kind: kind, provider: info?.provider,
                                       serverLocation: info?.colo)))
    }

    private static func mayUseMobileData(_ kind: NetworkInfo.Kind) -> Bool { kind != .wifi && kind != .wired }

    private func request(_ path: String, kind: NetworkInfo.Kind, timeout: TimeInterval = 15) -> URLRequest {
        var request = URLRequest(url: URL(string: path, relativeTo: configuration.base)?.absoluteURL ?? configuration.base)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = timeout
        // A test started on Wi-Fi must never continue over mobile data.
        request.allowsCellularAccess = Self.mayUseMobileData(kind)
        return request
    }

    private func measureLatency(_ session: TransferSession, kind: NetworkInfo.Kind) async throws -> (median: TimeInterval, jitter: TimeInterval) {
        var samples: [TimeInterval] = []
        var failure: NetworkToolError?
        var failures = 0
        for _ in 0..<configuration.latencySamples {
            try Task.checkCancellation()
            let outcome = await session.run(request("/__down?bytes=0", kind: kind, timeout: configuration.latencyTimeout))
            if outcome.status == 200, let time = outcome.responseTime {
                samples.append(time)
            } else {
                failure = self.failure(outcome)
                failures += 1
                if failures >= 3 { break }
            }
        }
        // The first request also pays for DNS, TCP and TLS.
        if samples.count > 1 { samples.removeFirst() }
        guard let result = SpeedMath.latency(samples) else {
            try Task.checkCancellation()
            throw failure ?? NetworkToolError.timedOut
        }
        return result
    }

    private func metadata(_ session: TransferSession, kind: NetworkInfo.Kind) async -> CloudflareMeta.Info? {
        let meta = await session.run(request("/meta", kind: kind, timeout: 4), keeping: 65536)
        if meta.status == 200, let info = CloudflareMeta.parse(json: meta.body) { return info }
        let trace = await session.run(request("/cdn-cgi/trace", kind: kind, timeout: 4), keeping: 65536)
        return trace.status == 200 ? CloudflareMeta.parse(trace: trace.body) : nil
    }

    private func failure(_ outcome: TransferSession.Outcome) -> NetworkToolError {
        if let status = outcome.status, status != 200 { return .serverRejected(status) }
        if !configuration.isConnected() { return .offline }
        switch outcome.error?.code {
        case .notConnectedToInternet: return .offline
        case .cannotFindHost, .dnsLookupFailed: return .hostNotFound(configuration.base.host ?? "")
        case .timedOut, nil: return .timedOut
        case let code?: return .system(code: Int32(truncatingIfNeeded: code.rawValue))
        }
    }

    private enum Direction: Sendable {
        case download, upload
        /// Small first requests give slow lines something to finish; fast lines grow quickly from here.
        var firstSize: Int { self == .download ? 100_000 : 4_000 }
        var largestSize: Int { self == .download ? 25_000_000 : 8_000_000 }
    }

    private struct PhaseState: Sendable {
        var running: Int
        var confirmed = 0
        var failure: NetworkToolError?
    }

    private final class Shared: Sendable {
        let state: Mutex<PhaseState>
        init(_ streams: Int) { state = Mutex(PhaseState(running: streams)) }
    }

    private func phase(_ direction: Direction, kind: NetworkInfo.Kind, session: TransferSession,
                       report: @escaping @Sendable (Double, Double) -> Void) async throws -> Double {
        let duration = configuration.phaseDuration
        let cap = Self.mayUseMobileData(kind) ? configuration.cellularByteCap : Int.max
        let counter = TransferSession.ByteCounter()
        let shared = Shared(configuration.streams)
        let payload = direction == .upload ? Data(count: direction.largestSize) : Data()
        let start = ContinuousClock.now
        @Sendable func elapsed() -> TimeInterval {
            let value = start.duration(to: .now).components
            return Double(value.seconds) + Double(value.attoseconds) / 1e18
        }

        var samples = await withTaskGroup(of: [SpeedMath.Sample]?.self) { group in
            for _ in 0..<configuration.streams {
                group.addTask {
                    await stream(direction, kind: kind, session: session, payload: payload, counter: counter,
                                 cap: cap, shared: shared, end: start + .seconds(duration))
                    shared.state.withLock { $0.running -= 1 }
                    return nil
                }
            }
            group.addTask {
                var samples: [SpeedMath.Sample] = []
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(150))
                    let time = elapsed()
                    let bytes = counter.total
                    samples.append(SpeedMath.Sample(time: time, bytes: bytes))
                    report(SpeedMath.current(samples), min(max(time / duration, Double(bytes) / Double(cap)), 1))
                    if time >= duration || bytes >= cap || shared.state.withLock({ $0.running }) == 0 { break }
                }
                return samples
            }
            var result: [SpeedMath.Sample] = []
            for await value in group {
                if let value {
                    result = value
                    group.cancelAll()
                }
            }
            return result
        }
        try Task.checkCancellation()

        let (confirmed, failure) = shared.state.withLock { ($0.confirmed, $0.failure) }
        let time = samples.last?.time ?? duration
        let capped = counter.total >= cap
        if counter.total > 0, !capped {
            let lastMove = samples.indices.last { samples[$0].bytes > ($0 > 0 ? samples[$0 - 1].bytes : 0) } ?? 0
            if case .serverRejected = failure {
                // The server stopped us: what moved until then is valid, the wait afterwards is not.
                samples = Array(samples.prefix(lastMove + 1))
            } else {
                // Every stream gave up, or nothing moved for too long: the connection is gone.
                let gaveUp = failure != nil && time < duration
                let stalled = time - (samples.isEmpty ? time : samples[lastMove].time)
                    >= configuration.stallTimeout ?? duration / 2
                if gaveUp || stalled { throw failure ?? NetworkToolError.timedOut }
            }
        }
        let sustained = SpeedMath.sustained(samples, rampUp: min(2, duration / 4, (samples.last?.time ?? 0) / 4))
        // Upload progress counts what entered the send buffer, so without a measurement over time only
        // bytes the server has acknowledged are trustworthy.
        let moved = direction == .download || capped ? counter.total : confirmed
        if let sustained, moved > 0 { return sustained }
        guard moved > 0, time > 0 else { throw failure ?? NetworkToolError.timedOut }
        return Double(moved) * 8 / time
    }

    private func stream(_ direction: Direction, kind: NetworkInfo.Kind, session: TransferSession, payload: Data,
                        counter: TransferSession.ByteCounter, cap: Int, shared: Shared,
                        end: ContinuousClock.Instant) async {
        var size = direction.firstSize
        var failures = 0
        while !Task.isCancelled, ContinuousClock.now < end, counter.total < cap, failures < 3 {
            let started = ContinuousClock.now
            let outcome: TransferSession.Outcome
            if direction == .download {
                outcome = await session.run(request("/__down?bytes=\(size)", kind: kind), counter: counter)
            } else {
                var upload = request("/__up", kind: kind)
                upload.httpMethod = "POST"
                upload.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                outcome = await session.run(upload, upload: payload.prefix(size), counter: counter)
            }
            if Task.isCancelled { return }
            if outcome.status == 200, outcome.error == nil {
                failures = 0
                let bytes = size
                shared.state.withLock { $0.confirmed += bytes }
                if started.duration(to: .now) < .seconds(1) { size = min(size * 4, direction.largestSize) }
            } else {
                failures += 1
                let error = failure(outcome)
                shared.state.withLock { $0.failure = error }
                // Rate limited or too large: ask for less.
                size = max(size / 4, direction.firstSize)
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }
}
