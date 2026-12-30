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
    var interfaces: @Sendable () -> [InterfaceAddress] = { InterfaceAddress.all() }
    /// The address of a DNS server given as address or host name; nil when there is none.
    var resolveServer: @Sendable (String) async -> String? = { await ScanProbes.liveResolve($0) }
    /// The name of an address according to `server`, or to the system's resolver when nil.
    var reverse: @Sendable (_ ip: IPv4, _ server: String?, _ timeout: TimeInterval) async -> ReverseAnswer = {
        await ScanProbes.liveReverse($0, server: $1, timeout: $2)
    }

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

enum ReverseAnswer: Sendable, Equatable {
    case name(String)
    /// The server answered, but knows no name.
    case noName
    /// No reply at all.
    case silent
    /// The system resolver was not asked, which says nothing about it.
    case skipped
    /// iOS refuses access to the server.
    case denied
}

extension ScanProbes {
    static func liveResolve(_ server: String) async -> String? {
        (try? await Resolver.resolve(server, timeout: 3))?.first?.addressString
    }

    static func liveReverse(_ ip: IPv4, server: String?, port: UInt16 = 53, timeout: TimeInterval) async -> ReverseAnswer {
        guard let server else {
            // Only the system resolver knows the servers a VPN brings along; iOS does not tell us their addresses.
            switch await ReverseResolver.shared.name(of: Endpoint(ip: ip, port: 0), timeout: timeout) {
            case .name(let name): return .name(name)
            case .noName: return .noName
            case .timedOut: return .silent
            case .skipped: return .skipped
            }
        }
        let client = DNSClient(port: port, timeout: timeout) { nil }
        do {
            let answer = try await client.query(ip.description, type: .ptr, server: server)
            let value = answer.records.first { $0.type == .ptr }?.value
            return value.flatMap(HostIdentifier.hostName(fromPointer:)).map(ReverseAnswer.name) ?? .noName
        } catch {
            return reverseAnswer(for: error)
        }
    }

    static func reverseAnswer(for error: any Error) -> ReverseAnswer {
        switch error as? NetworkToolError {
        case .hostNotFound, .serverRejected: .noName
        case .localNetworkDenied: .denied
        default: .silent
        }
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
    /// Upper limit for `presenceBudget` times the number of blocks.
    var presenceCap: TimeInterval = .infinity
    /// Waiting times for the questions asked to a live host.
    var identifyTCPTimeout: TimeInterval = 0.6
    var netbiosTimeout: TimeInterval = 0.8
    var ssdpTimeout: TimeInterval = 1.2
    var httpTimeout: TimeInterval = 2
    var dnsTimeout: TimeInterval = 2
    /// Routed scans: time for the reverse DNS pass, on top of the identification budget. Room for the local
    /// network prompt (15 s) and, after it, a full /22.
    var dnsPassBudget: TimeInterval = 20

    /// Across a VPN or mobile data a round trip takes 100 to 300 ms. A silent /24 ends after about 23 s.
    static let remote = ScanTiming(
        pingTimeout: 1.5, tcpTimeout: 0.9, presenceBudget: 24, identificationBudget: 12, identificationPerHost: 0.3,
        identificationCap: 60, presenceCap: 60, identifyTCPTimeout: 1.2, netbiosTimeout: 1.5, ssdpTimeout: 1.8,
        httpTimeout: 4)
}
