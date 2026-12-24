import AroundPingCore
import Foundation

public enum UDPProbe {
    /// Sends one datagram and returns the first answer from `ip`, or nil. The answer may come from
    /// another source port (SSDP stacks reply from ephemeral ports), so only the address is checked.
    public static func exchange(ip: IPv4, port: UInt16, payload: [UInt8], timeout: TimeInterval) async -> [UInt8]? {
        let endpoint = Endpoint(ip: ip, port: port)
        guard case .answer(let bytes, _) = await request(endpoint, payload: payload, timeout: timeout, accept: { _ in true })
        else { return nil }
        return bytes
    }

    enum Reply {
        /// `sent` is when the answered datagram left, after any wait for a free socket.
        case answer([UInt8], sent: Deadline)
        /// Timeout or cancellation.
        case silent
        /// The request could not be sent or the socket failed.
        case failed(Int32)
    }

    /// Answers rejected by `accept` are ignored and the wait continues.
    static func request(
        _ endpoint: Endpoint, payload: [UInt8], timeout: TimeInterval, requiringSourcePort: Bool = false,
        accept: @Sendable ([UInt8]) -> Bool
    ) async -> Reply {
        guard await Limiter.probes.acquire() else { return .silent }
        defer { Limiter.probes.release() }
        guard let fd = Sys.makeSocket(family: endpoint.family, type: Sys.datagram, proto: Sys.udp) else {
            return .failed(Sys.lastError)
        }
        defer { withExtendedLifetime(fd) {} }
        let sent = Deadline.now
        let code = Sys.sendDatagram(fd.raw, payload, to: endpoint)
        guard code == 0 else { return .failed(code) }
        let deadline = Deadline.after(timeout)
        var idleWakes = 0
        while !Task.isCancelled, !deadline.hasPassed {
            switch Sys.receiveDatagram(fd.raw) {
            case .datagram(let bytes, let source):
                if let source, source.addressBytes == endpoint.addressBytes,
                   !requiringSourcePort || source.port == endpoint.port, accept(bytes) {
                    return .answer(bytes, sent: sent)
                }
            case .wouldBlock:
                guard await Reactor.shared.wait(fd.raw, for: .readable, until: deadline) == .ready else { return .silent }
                idleWakes += 1
                // Readable again and again with nothing to read: do not spin.
                if idleWakes > 16 { try? await Task.sleep(for: .milliseconds(10)) }
            case .failed(let code):
                return .failed(code)
            }
        }
        return .silent
    }
}
