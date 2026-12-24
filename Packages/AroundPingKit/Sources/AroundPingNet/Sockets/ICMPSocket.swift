import AroundPingCore
import Synchronization

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// What pinging and tracing need from an ICMP socket; tests replace it.
protocol ICMPTransport: Sendable {
    /// Echo identifier that replies to this socket carry.
    var identifier: UInt16 { get }
    /// The `errno` that made the socket unusable for receiving, if any.
    var failure: Int32? { get }
    /// 0 on success, otherwise `errno`.
    func send(sequence: UInt16, to destination: Endpoint, ttl: Int?) -> Int32
    /// The next ICMP message; nil when the deadline passes or the task is cancelled.
    func receive(until deadline: Deadline) async -> (message: ICMPPacket.Message, source: Endpoint)?
}

extension ICMPTransport {
    var failure: Int32? { nil }
}

/// Unprivileged ICMP "ping socket" (`SOCK_DGRAM` with `IPPROTO_ICMP` or `IPPROTO_ICMPV6`).
final class ICMPSocket: ICMPTransport {
    private let fd: OwnedFD
    private let isIPv6: Bool
    let identifier: UInt16
    private let brokenBy = Mutex<Int32?>(nil)

    var failure: Int32? { brokenBy.withLock { $0 } }

    init(ipv6: Bool) throws(NetworkToolError) {
        guard let fd = Sys.makeSocket(family: ipv6 ? AF_INET6 : AF_INET, type: Sys.datagram,
                                      proto: ipv6 ? Sys.icmpv6 : Sys.icmp) else {
            throw .system(code: Sys.lastError)
        }
        self.fd = fd
        isIPv6 = ipv6
        Sys.setReceiveBuffer(fd.raw, bytes: 512 * 1024)
        if Sys.isDarwin {
            // Darwin hands every ICMP reply to every such socket, so the identifier must be distinctive.
            identifier = .random(in: 1...UInt16.max)
        } else {
            // Linux overwrites the identifier with the socket's "port" and filters on it.
            Sys.bindAny(fd.raw, ipv6: ipv6)
            identifier = Sys.localPort(fd.raw) ?? 0
        }
    }

    func send(sequence: UInt16, to destination: Endpoint, ttl: Int?) -> Int32 {
        if let ttl, !(isIPv6 ? Sys.setHopLimit(fd.raw, Int32(ttl)) : Sys.setTTL(fd.raw, Int32(ttl))) { return Sys.lastError }
        let packet = ICMPPacket.echoRequest(identifier: identifier, sequence: sequence, ipv6: isIPv6)
        return Sys.sendDatagram(fd.raw, packet, to: destination)
    }

    func receive(until deadline: Deadline) async -> (message: ICMPPacket.Message, source: Endpoint)? {
        defer { withExtendedLifetime(fd) {} }
        var errors = 0
        var idleWakes = 0
        while !Task.isCancelled, !deadline.hasPassed, failure == nil {
            switch Sys.receiveDatagram(fd.raw) {
            case .datagram(let bytes, let source):
                let message = isIPv6
                    ? ICMPPacket.parseIPv6(bytes)
                    : ICMPPacket.parseIPv4(bytes, includesIPHeader: Sys.icmpIncludesIPHeader)
                if let message, let source { return (message, source) }
            case .wouldBlock:
                guard await Reactor.shared.wait(fd.raw, for: .readable, until: deadline) == .ready else { return nil }
                idleWakes += 1
                if idleWakes > 16 { try? await Task.sleep(for: .milliseconds(10)) }
            case .failed(let code):
                // A single pending error is cleared by reading it; a dead socket keeps failing.
                errors += 1
                if errors >= 3 { brokenBy.withLock { $0 = code } }
            }
        }
        return nil
    }
}
