import AroundPingCore
import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct TCPPortScanner: PortScanning {
    private static let concurrency = 64

    typealias Attempt = @Sendable (Endpoint, TimeInterval) async -> (outcome: TCPProbe.Outcome, error: Int32)

    private let attempt: Attempt
    private let access: LocalAccess

    public init() {
        self.init { await TCPProbe.attempt($0, timeout: $1) }
    }

    init(access: LocalAccess = LocalAccess(), attempt: @escaping Attempt) {
        self.access = access
        self.attempt = attempt
    }

    private struct ProbeResult: Sendable {
        var port: UInt16
        var outcome: TCPProbe.Outcome
        var error: Int32
        var started: Deadline
    }

    public func scan(
        host: String, ports: [UInt16], timeout: TimeInterval
    ) -> AsyncThrowingStream<PortScanProgress, any Error> {
        let attempt = attempt
        let access = access
        return toolStream { continuation in
            guard timeout > 0, timeout.isFinite, !ports.contains(0) else { throw NetworkToolError.invalidInput }
            var seen: Set<UInt16> = []
            let targets = ports.filter { seen.insert($0).inserted }
            guard let address = try await Resolver.resolve(host).first else {
                throw NetworkToolError.hostNotFound(host)
            }
            try await withThrowingTaskGroup(of: ProbeResult.self) { group in
                var queue = targets
                var next = 0
                func startNext() {
                    guard next < queue.count, !Task.isCancelled else { return }
                    let port = queue[next]
                    next += 1
                    group.addTask { await Self.probe(address.with(port: port), timeout: timeout, attempt: attempt) }
                }
                for _ in 0..<Self.concurrency { startNext() }
                var completed = 0
                var hostResponded = false
                var permitted = false
                var grantedAt: Deadline?
                while let result = try await group.next() {
                    try Task.checkCancellation()
                    if !permitted, access.suspects(result.error, destination: address.ipv4) {
                        let verdict = try await access.confirm(result.error, destination: address.ipv4)
                        if verdict == .denied { throw NetworkToolError.localNetworkDenied }
                        permitted = true
                        if verdict == .granted { grantedAt = .now }
                    }
                    // Probes refused while the permission prompt was open have to run again.
                    if let grantedAt, result.started < grantedAt,
                       result.error == EHOSTUNREACH || result.error == EPERM {
                        queue.append(result.port)
                        startNext()
                        continue
                    }
                    var openPort: UInt16?
                    switch result.outcome {
                    case .open:
                        openPort = result.port
                        hostResponded = true
                    case .refused:
                        hostResponded = true
                    case .noAnswer:
                        // A port that never left the phone must not count as checked.
                        switch result.error {
                        case ENETUNREACH, ENETDOWN, EADDRNOTAVAIL, EMFILE, ENFILE, ENOBUFS:
                            throw access.failure(result.error)
                        case EHOSTUNREACH, EHOSTDOWN, EPERM:
                            // From a neighbour or a host that answered before, this is just silence.
                            guard hostResponded || access.isAttached(address.ipv4) else {
                                throw access.failure(result.error)
                            }
                        default:
                            break
                        }
                    }
                    if result.outcome != .noAnswer { access.recordAnswer(from: address.ipv4) }
                    completed += 1
                    continuation.yield(PortScanProgress(
                        completed: completed, total: targets.count, openPort: openPort, hostResponded: hostResponded))
                    startNext()
                }
            }
        }
    }

    private static func probe(_ endpoint: Endpoint, timeout: TimeInterval, attempt: Attempt) async -> ProbeResult {
        var started = Deadline.now
        var result = await attempt(endpoint, timeout)
        // Other parts of the app may hold many descriptors or buffers: wait instead of giving up.
        var retries = 0
        while [EMFILE, ENFILE, ENOBUFS].contains(result.error), retries < 20, !Task.isCancelled {
            retries += 1
            try? await Task.sleep(for: .milliseconds(100))
            started = .now
            result = await attempt(endpoint, timeout)
        }
        return ProbeResult(port: endpoint.port, outcome: result.outcome, error: result.error, started: started)
    }
}
