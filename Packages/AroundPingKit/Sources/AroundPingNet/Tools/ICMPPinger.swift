import AroundPingCore
import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct ICMPPinger: Pinging {
    private let makeTransport: @Sendable (_ ipv6: Bool) throws -> any ICMPTransport
    private let access: LocalAccess

    public init() {
        self.init { try ICMPSocket(ipv6: $0) }
    }

    init(access: LocalAccess = LocalAccess(),
         makeTransport: @escaping @Sendable (_ ipv6: Bool) throws -> any ICMPTransport) {
        self.access = access
        self.makeTransport = makeTransport
    }

    public func ping(
        host: String, count: Int?, interval: TimeInterval, timeout: TimeInterval
    ) -> AsyncThrowingStream<PingReply, any Error> {
        let makeTransport = makeTransport
        let access = access
        return toolStream { continuation in
            guard (count ?? 1) > 0, timeout > 0, timeout.isFinite, interval >= 0, interval.isFinite else {
                throw NetworkToolError.invalidInput
            }
            guard let destination = try await Resolver.resolve(host).first else {
                throw NetworkToolError.hostNotFound(host)
            }
            var transport = try makeTransport(destination.isIPv6)
            let address = destination.addressString
            // Never flood, whatever the caller asks for.
            let pause = min(max(interval, 0.05), 3600)
            var sequence = 0
            var permitted = false
            var replaced = false

            // A socket can die under us (iOS reclaims them in the background): replace it once.
            func replaceTransport(after code: Int32) throws {
                guard !replaced else { throw access.failure(code) }
                replaced = true
                transport = try makeTransport(destination.isIPv6)
            }

            while count.map({ sequence < $0 }) ?? true {
                try Task.checkCancellation()
                let wireSequence = UInt16(truncatingIfNeeded: sequence + 1)
                let start = Deadline.now
                let code = transport.send(sequence: wireSequence, to: destination, ttl: nil)
                let outcome: PingReply.Outcome
                if code == 0 {
                    outcome = await Self.awaitReply(
                        transport, sequence: wireSequence, destination: destination,
                        since: start, timeout: timeout)
                    try Task.checkCancellation()
                    if let failure = transport.failure {
                        try replaceTransport(after: failure)
                        continue
                    }
                    if case .reply = outcome {
                        access.recordAnswer(from: destination.ipv4)
                        permitted = true
                        replaced = false
                    }
                } else if LocalNetwork.isUnreachable(code) || code == EPERM {
                    if sequence == 0, case .offline = access.failure(code) { throw NetworkToolError.offline }
                    if !permitted, access.suspects(code, destination: destination.ipv4) {
                        let verdict = try await access.confirm(code, destination: destination.ipv4)
                        if verdict == .denied { throw NetworkToolError.localNetworkDenied }
                        permitted = true
                        if verdict == .granted { continue }
                    }
                    outcome = .unreachable
                } else if code == ENOBUFS || code == EAGAIN || code == EINTR {
                    outcome = .timeout
                } else {
                    try replaceTransport(after: code)
                    continue
                }
                try Task.checkCancellation()
                sequence += 1
                continuation.yield(PingReply(sequence: sequence, address: address, outcome: outcome))
                if count.map({ sequence < $0 }) ?? true {
                    let remaining = pause - Deadline.now.seconds(since: start)
                    if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
                }
            }
        }
    }

    private static func awaitReply(
        _ transport: any ICMPTransport, sequence: UInt16, destination: Endpoint,
        since start: Deadline, timeout: TimeInterval
    ) async -> PingReply.Outcome {
        let deadline = Deadline.after(timeout)
        while !deadline.hasPassed, let (message, source) = await transport.receive(until: deadline) {
            switch message {
            case .echoReply(let identifier, let replied)
                where identifier == transport.identifier && replied == sequence
                    && source.addressBytes == destination.addressBytes:
                return .reply(latency: Deadline.now.seconds(since: start))
            case .timeExceeded(let identifier, let replied, let original),
                 .unreachable(let identifier, let replied, let original):
                if identifier == transport.identifier, replied == sequence,
                   original.elementsEqual(destination.addressBytes) {
                    return .unreachable
                }
            default:
                continue
            }
        }
        return .timeout
    }
}

extension ICMPPinger {
    /// Pings many hosts through one socket, throttled, and yields each responder once with its latency.
    public func sweep(_ hosts: [IPv4], timeout: TimeInterval) -> AsyncStream<(IPv4, TimeInterval)> {
        let makeTransport = makeTransport
        return AsyncStream { continuation in
            let task = Task {
                if let transport = try? makeTransport(false) {
                    await Self.sweep(hosts, timeout: timeout, transport: transport, into: continuation)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func sweep(
        _ hosts: [IPv4], timeout: TimeInterval, transport: any ICMPTransport,
        into continuation: AsyncStream<(IPv4, TimeInterval)>.Continuation
    ) async {
        let batchSize = 32
        let batchPause = 0.02
        let limit = min(hosts.count, Int(UInt16.max))
        var pending: [UInt16: (ip: IPv4, sent: Deadline)] = [:]

        func collect(until deadline: Deadline, stopWhenIdle: Bool) async {
            while !Task.isCancelled, !deadline.hasPassed, transport.failure == nil, !(stopWhenIdle && pending.isEmpty) {
                guard let (message, source) = await transport.receive(until: deadline) else { return }
                guard case .echoReply(let identifier, let sequence) = message, identifier == transport.identifier,
                      let probe = pending[sequence], source.ipv4 == probe.ip else { continue }
                pending[sequence] = nil
                let latency = Deadline.now.seconds(since: probe.sent)
                if latency <= timeout { continuation.yield((probe.ip, latency)) }
            }
        }

        var index = 0
        var stalls = 0
        while index < limit, !Task.isCancelled, transport.failure == nil {
            for _ in 0..<batchSize where index < limit {
                let sequence = UInt16(index)
                let sent = Deadline.now
                let code = transport.send(sequence: sequence, to: Endpoint(ip: hosts[index], port: 0), ttl: nil)
                // A full send buffer: retry the same host after the pause, but not for ever.
                if code == ENOBUFS || code == EAGAIN, stalls < 50 {
                    stalls += 1
                    break
                }
                if code == 0 { pending[sequence] = (hosts[index], sent) }
                index += 1
                stalls = 0
            }
            await collect(until: .after(batchPause), stopWhenIdle: false)
        }
        await collect(until: .after(timeout), stopWhenIdle: true)
    }
}
