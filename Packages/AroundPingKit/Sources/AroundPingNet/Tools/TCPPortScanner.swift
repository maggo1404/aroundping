import AroundPingCore
import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct TCPPortScanner: PortScanning {
    private static let concurrency = 64
    /// Most addresses of a range are silent and cost the whole timeout. Safe with the raised descriptor limit,
    /// and it leaves a quarter of the shared limiter to other tools.
    private static let rangeConcurrency = 96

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
        var endpoint: Endpoint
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
            let ports = try Self.checked(ports, timeout: timeout)
            guard let address = try await Resolver.resolve(host).first else {
                throw NetworkToolError.hostNotFound(host)
            }
            var completed = 0
            var hostResponded = false
            try await Self.run(ports.map { address.with(port: $0) }, width: Self.concurrency, timeout: timeout,
                               attempt: attempt, access: access) { result in
                if result.outcome != .noAnswer { hostResponded = true }
                // From a neighbour or a host that answered before, unreachable is just silence.
                else if Self.isUnreachable(result.error), !hostResponded, !access.isAttached(address.ipv4) {
                    throw access.failure(result.error)
                }
                completed += 1
                continuation.yield(PortScanProgress(
                    completed: completed, total: ports.count,
                    openPort: Self.isOpen(result.outcome) ? result.endpoint.port : nil, hostResponded: hostResponded))
            }
        }
    }

    public func scan(
        range: AddressRange, ports: [UInt16], timeout: TimeInterval
    ) -> AsyncThrowingStream<RangePortScanProgress, any Error> {
        let attempt = attempt
        let access = access
        return toolStream { continuation in
            let ports = try Self.checked(ports, timeout: timeout)
            let hosts = range.addresses
            let total = hosts.count * ports.count
            guard total <= AddressRange.maximumProbes else { throw NetworkToolError.invalidInput }
            DescriptorLimit.raise
            // Port by port, so that every host is tried early.
            let targets = ports.flatMap { port in hosts.map { Endpoint(ip: $0, port: port) } }
            var completed = 0
            var unreachable = 0
            var lastError: Int32 = 0
            try await Self.run(targets, width: Self.rangeConcurrency, timeout: timeout,
                               attempt: attempt, access: access) { result in
                guard let ip = result.endpoint.ipv4 else { return }
                if result.outcome == .noAnswer, Self.isUnreachable(result.error) {
                    unreachable += 1
                    lastError = result.error
                }
                completed += 1
                continuation.yield(RangePortScanProgress(
                    completed: completed, total: total, ip: ip, port: result.endpoint.port,
                    isOpen: Self.isOpen(result.outcome), answered: result.outcome != .noAnswer))
            }
            // One unreachable host is silence. Nothing but that, beyond the own network, means there is no way there.
            if total > 0, unreachable == total, !hosts.contains(where: { access.isAttached($0) }) {
                throw access.failure(lastError)
            }
        }
    }

    /// The ports without duplicates, in their order.
    private static func checked(_ ports: [UInt16], timeout: TimeInterval) throws -> [UInt16] {
        guard timeout > 0, timeout.isFinite, !ports.contains(0) else { throw NetworkToolError.invalidInput }
        var seen: Set<UInt16> = []
        return ports.filter { seen.insert($0).inserted }
    }

    private static func isUnreachable(_ code: Int32) -> Bool { [EHOSTUNREACH, EHOSTDOWN, EPERM].contains(code) }

    private static func isOpen(_ outcome: TCPProbe.Outcome) -> Bool {
        if case .open = outcome { true } else { false }
    }

    /// Probes the targets in order, at most `width` at once, and reports each exactly once. Handles the permission
    /// prompt and failures of the phone itself; what an unreachable target means is the caller's business.
    private static func run(
        _ targets: [Endpoint], width: Int, timeout: TimeInterval, attempt: @escaping Attempt, access: LocalAccess,
        report: (ProbeResult) throws -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: ProbeResult.self) { group in
            var queue = targets
            var next = 0
            func startNext() {
                guard next < queue.count, !Task.isCancelled else { return }
                let endpoint = queue[next]
                next += 1
                group.addTask { await Self.probe(endpoint, timeout: timeout, attempt: attempt) }
            }
            for _ in 0..<width { startNext() }
            var permitted = false
            var grantedAt: Deadline?
            while let result = try await group.next() {
                try Task.checkCancellation()
                let ip = result.endpoint.ipv4
                if !permitted, access.suspects(result.error, destination: ip) {
                    let verdict = try await access.confirm(result.error, destination: ip)
                    if verdict == .denied { throw NetworkToolError.localNetworkDenied }
                    permitted = true
                    if verdict == .granted { grantedAt = .now }
                }
                // Probes refused while the permission prompt was open have to run again.
                if let grantedAt, result.started < grantedAt,
                   result.error == EHOSTUNREACH || result.error == EPERM {
                    queue.append(result.endpoint)
                    startNext()
                    continue
                }
                if result.outcome == .noAnswer {
                    // A port that never left the phone must not count as checked.
                    if [ENETUNREACH, ENETDOWN, EADDRNOTAVAIL, EMFILE, ENFILE, ENOBUFS].contains(result.error) {
                        throw access.failure(result.error)
                    }
                } else {
                    access.recordAnswer(from: ip)
                }
                try report(result)
                startNext()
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
        return ProbeResult(endpoint: endpoint, outcome: result.outcome, error: result.error, started: started)
    }
}
