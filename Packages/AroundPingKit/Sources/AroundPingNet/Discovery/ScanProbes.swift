import AroundPingCore
import Foundation
/// Everything a scan does on the network, replaceable in tests.
struct ScanProbes: Sendable {
    var sweep: @Sendable ([IPv4], TimeInterval) -> AsyncStream<(IPv4, TimeInterval)>
    /// nil when the probe could not be carried out; `.noAnswer` is a genuine timeout.
    var tcp: @Sendable (IPv4, UInt16, TimeInterval) async -> TCPProbe.Outcome?
    var udp: @Sendable (IPv4, UInt16, [UInt8], TimeInterval) async -> [UInt8]?
    /// GET from the device's own address.
    var get: @Sendable (URL, IPv4, Int, TimeInterval) async -> LocalHTTPResponse?
    var bonjour: @Sendable () -> BonjourHandle
    /// Whether iOS lets us reach the subnet of `destination`; waits up to `patience` while its prompt is open.
    var confirmAccess: @Sendable (_ destination: IPv4, _ gateway: IPv4?, _ patience: TimeInterval) async throws
        -> LocalAccess.Verdict
    var close: @Sendable () -> Void = {}

    static func live() -> ScanProbes {
        let http = LocalHTTPClient()
        return ScanProbes(
            sweep: { ICMPPinger().sweep($0, timeout: $1) },
            tcp: {
                let result = await TCPProbe.attempt(Endpoint(ip: $0, port: $1), timeout: $2)
                // Local failures such as running out of descriptors say nothing about the port.
                return result.outcome == .noAnswer && result.error != 0 ? nil : result.outcome
            },
            udp: { await UDPProbe.exchange(ip: $0, port: $1, payload: $2, timeout: $3) },
            get: { await http.get($0, device: $1, maximumBytes: $2, timeout: $3) },
            bonjour: { BonjourHandle.start() },
            confirmAccess: { try await ScanProbes.liveAccess(to: $0, gateway: $1, patience: $2) },
            close: { http.invalidate() })
    }
}

extension ScanProbes {
    static func liveAccess(to destination: IPv4, gateway: IPv4?, patience: TimeInterval) async throws -> LocalAccess.Verdict {
        var access = LocalAccess()
        access.patience = patience
        if let gateway { access.gateway = { gateway } }
        return try await confirm(destination, with: access) {
            await TCPProbe.attempt(Endpoint(ip: $0, port: 80), timeout: 0.5)
        }
    }

    /// An answer proves the permission; otherwise the errno is checked against other addresses of the subnet.
    static func confirm(
        _ destination: IPv4, with access: LocalAccess,
        attempt: (IPv4) async -> (outcome: TCPProbe.Outcome, error: Int32)
    ) async throws -> LocalAccess.Verdict {
        let result = await attempt(destination)
        guard result.outcome == .noAnswer else { return .reachable }
        return try await access.confirm(result.error, destination: destination)
    }
}

struct ScanTiming: Sendable {
    /// Waiting time for the answer to the local network prompt.
    var promptPatience: TimeInterval = 20
    /// Shorter once the user has refused, so later scans fail quickly.
    var deniedPatience: TimeInterval = 2
    var pingTimeout: TimeInterval = 1
    var tcpTimeout: TimeInterval = 0.4
    /// Per started block of 256 hosts.
    var presenceBudget: TimeInterval = 8
    /// Identification gets this much plus a share for every live host, up to the cap.
    var identificationBudget: TimeInterval = 7
    var identificationPerHost: TimeInterval = 0.15
    var identificationCap: TimeInterval = 40
    var browseDuration: TimeInterval = 4
}
