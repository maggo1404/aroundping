import AroundPingCore
import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct WakeOnLANSender: WakeOnLANSending {
    private static let ports: [UInt16] = [9, 7]

    /// Sends one datagram and returns 0 or the `errno`.
    private let send: @Sendable ([UInt8], Endpoint) -> Int32

    private let access: LocalAccess

    public init() {
        self.init { payload, endpoint in
            guard let fd = Sys.makeSocket(family: endpoint.family, type: Sys.datagram, proto: Sys.udp) else {
                return Sys.lastError
            }
            _ = Sys.allowBroadcast(fd.raw)
            return Sys.sendDatagram(fd.raw, payload, to: endpoint)
        }
    }

    init(access: LocalAccess = LocalAccess(), send: @escaping @Sendable ([UInt8], Endpoint) -> Int32) {
        self.access = access
        self.send = send
    }

    /// The errors iOS answers a broadcast with when the app lacks the multicast entitlement.
    private static func isBroadcastRefusal(_ code: Int32) -> Bool {
        code == EPERM || code == EHOSTUNREACH || code == EACCES
    }

    static func magicPacket(for mac: MACAddress) -> [UInt8] {
        [UInt8](repeating: 0xFF, count: 6) + (0..<16).flatMap { _ in mac.bytes }
    }

    public func wake(_ mac: MACAddress, subnet: Subnet, lastKnownIP: IPv4?) async throws -> WakeOnLANResult {
        // Elsewhere the "directed broadcast" would just be routed away and prove nothing.
        guard access.interfaces().contains(where: { $0.isLANCandidate && $0.subnet == subnet }) else {
            throw NetworkToolError.noLocalNetwork
        }
        let packet = Self.magicPacket(for: mac)
        var failures: [Int32] = []
        func sendAll(to addresses: [IPv4]) -> Bool {
            var sent = false
            for address in addresses {
                for port in Self.ports {
                    let code = send(packet, Endpoint(ip: address, port: port))
                    if code == 0 { sent = true } else { failures.append(code) }
                }
            }
            return sent
        }

        if sendAll(to: [subnet.broadcast, IPv4(rawValue: .max)]) { return .broadcast }
        guard let lastKnownIP else {
            // Without a unicast to compare with, a refused broadcast is the expected missing entitlement.
            if failures.allSatisfy(Self.isBroadcastRefusal) { throw NetworkToolError.broadcastNotAllowed }
            throw access.failure(failures.first { !Self.isBroadcastRefusal($0) } ?? 0)
        }
        if sendAll(to: [lastKnownIP]) { return .unicastOnly }
        // Only a failing unicast can point at a refused permission.
        switch try await access.confirm(failures.last ?? 0, destination: lastKnownIP) {
        case .denied:
            throw NetworkToolError.localNetworkDenied
        case .granted:
            if sendAll(to: [subnet.broadcast, IPv4(rawValue: .max)]) { return .broadcast }
            if sendAll(to: [lastKnownIP]) { return .unicastOnly }
        case .reachable:
            break
        }
        // A sleeping device answers no ARP request, so iOS cannot unicast to it either: what would
        // have worked is the broadcast it refused.
        let failure = failures.last ?? 0
        let broadcasts = failures.prefix(2 * Self.ports.count)
        if (failure == EHOSTUNREACH || failure == EHOSTDOWN), broadcasts.allSatisfy(Self.isBroadcastRefusal) {
            throw NetworkToolError.broadcastNotAllowed
        }
        throw access.failure(failure)
    }
}
