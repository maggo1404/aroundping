import AroundPingCore
import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum TCPProbe {
    public enum Outcome: Hashable, Sendable {
        case open(latency: TimeInterval)
        case refused(latency: TimeInterval)
        case noAnswer
    }

    /// One TCP handshake. Returns `.noAnswer` on timeout, unreachable hosts, errors and cancellation.
    public static func connect(ip: IPv4, port: UInt16, timeout: TimeInterval) async -> Outcome {
        await attempt(Endpoint(ip: ip, port: port), timeout: timeout).outcome
    }

    /// Like `connect`, additionally reporting the `errno` behind a `.noAnswer` (0 for a plain timeout).
    static func attempt(_ endpoint: Endpoint, timeout: TimeInterval) async -> (outcome: Outcome, error: Int32) {
        guard await Limiter.probes.acquire() else { return (.noAnswer, 0) }
        defer { Limiter.probes.release() }
        guard let fd = Sys.makeSocket(family: endpoint.family, type: Sys.stream, proto: Sys.tcp) else {
            return (.noAnswer, Sys.lastError)
        }
        defer { withExtendedLifetime(fd) {} }
        let start = Deadline.now
        var code = Sys.connectSocket(fd.raw, to: endpoint)
        if code == EINPROGRESS || code == EINTR {
            guard await Reactor.shared.wait(fd.raw, for: .writable, until: .after(timeout)) == .ready else {
                return (.noAnswer, 0)
            }
            code = Sys.socketError(fd.raw)
        }
        let latency = Deadline.now.seconds(since: start)
        switch code {
        case 0: return (.open(latency: latency), 0)
        case ECONNREFUSED, ECONNRESET: return (.refused(latency: latency), code)
        default: return (.noAnswer, code)
        }
    }
}
