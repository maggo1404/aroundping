import AroundPingCore
import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Traceroute with ICMP echo requests of increasing TTL.
public struct ICMPTracer: Tracerouting {
    private static let probesPerHop = 3

    private let probeTimeout: TimeInterval
    private let access: LocalAccess
    private let makeTransport: @Sendable (_ ipv6: Bool) throws -> any ICMPTransport
    private let reverseName: @Sendable (Endpoint) async -> String?

    public init() {
        self.init(probeTimeout: 1, makeTransport: { try ICMPSocket(ipv6: $0) },
                  reverseName: { await Resolver.reverseName(of: $0, timeout: 1.5) })
    }

    init(probeTimeout: TimeInterval, access: LocalAccess = LocalAccess(),
         makeTransport: @escaping @Sendable (_ ipv6: Bool) throws -> any ICMPTransport,
         reverseName: @escaping @Sendable (Endpoint) async -> String?) {
        self.probeTimeout = probeTimeout
        self.access = access
        self.makeTransport = makeTransport
        self.reverseName = reverseName
    }

    public func trace(host: String, maximumHops: Int) -> AsyncThrowingStream<TracerouteHop, any Error> {
        toolStream { continuation in
            guard maximumHops > 0 else { throw NetworkToolError.invalidInput }
            guard let destination = try await Resolver.resolve(host).first else {
                throw NetworkToolError.hostNotFound(host)
            }
            let transport = try makeTransport(destination.isIPv6)
            var permitted = false
            for ttl in 1...min(maximumHops, 64) {
                var responder: Endpoint?
                var latencies: [TimeInterval] = []
                var isDestination = false
                var isDeadEnd = false
                var sendFailures: [Int32] = []
                var probe = 0
                while probe < Self.probesPerHop {
                    try Task.checkCancellation()
                    let sequence = UInt16((ttl - 1) * Self.probesPerHop + probe + 1)
                    let start = Deadline.now
                    let code = transport.send(sequence: sequence, to: destination, ttl: ttl)
                    if code != 0 {
                        if !permitted, access.suspects(code, destination: destination.ipv4) {
                            let verdict = try await access.confirm(code, destination: destination.ipv4)
                            if verdict == .denied { throw NetworkToolError.localNetworkDenied }
                            permitted = true
                            if verdict == .granted { continue }
                        }
                        sendFailures.append(code)
                        probe += 1
                        continue
                    }
                    probe += 1
                    let answer = await awaitAnswer(transport, sequence: sequence, destination: destination)
                    if let failure = transport.failure { throw access.failure(failure) }
                    guard let answer else { continue }
                    latencies.append(Deadline.now.seconds(since: start))
                    responder = responder ?? answer.source
                    if answer.reached { isDestination = true }
                    if answer.deadEnd { isDeadEnd = true }
                }
                try Task.checkCancellation()
                // Nothing could leave the phone: report that instead of a list of silent hops.
                if sendFailures.count == Self.probesPerHop, let code = sendFailures.last {
                    // A dead host on the own network is a result, not an error.
                    let deadNeighbour = (code == EHOSTUNREACH || code == EHOSTDOWN) && access.isAttached(destination.ipv4)
                    guard deadNeighbour else { throw access.failure(code) }
                    isDeadEnd = true
                }
                var hostname: String?
                if let responder { hostname = await reverseName(responder) }
                try Task.checkCancellation()
                continuation.yield(TracerouteHop(
                    ttl: ttl, address: responder?.addressString, hostname: hostname,
                    latencies: latencies, isDestination: isDestination))
                if isDestination || isDeadEnd { return }
            }
        }
    }

    private func awaitAnswer(
        _ transport: any ICMPTransport, sequence: UInt16, destination: Endpoint
    ) async -> (source: Endpoint, reached: Bool, deadEnd: Bool)? {
        let deadline = Deadline.after(probeTimeout)
        while !deadline.hasPassed, let (message, source) = await transport.receive(until: deadline) {
            let fromDestination = source.addressBytes == destination.addressBytes
            switch message {
            case .echoReply(let identifier, let replied)
                where identifier == transport.identifier && replied == sequence && fromDestination:
                return (source, true, false)
            case .timeExceeded(let identifier, let replied, let original)
                where identifier == transport.identifier && replied == sequence
                    && original.elementsEqual(destination.addressBytes):
                return (source, fromDestination, false)
            case .unreachable(let identifier, let replied, let original)
                where identifier == transport.identifier && replied == sequence
                    && original.elementsEqual(destination.addressBytes):
                return (source, fromDestination, true)
            default:
                continue
            }
        }
        return nil
    }
}
