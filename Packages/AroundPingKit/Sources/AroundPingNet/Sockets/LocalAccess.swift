import AroundPingCore
import Foundation
import Synchronization

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Remembers across all tools that the user refused local network access, so that only the first
/// operation waits for an answer to the permission prompt.
final class AccessMemory: Sendable {
    static let shared = AccessMemory()
    private let value = Mutex(false)
    var wasDenied: Bool { value.withLock { $0 } }
    func record(denied: Bool) { value.withLock { $0 = denied } }
}

/// Tells a refused local network permission apart from a dead host, and names local send failures.
///
/// iOS answers EHOSTUNREACH both when the permission is missing and, per host, after unanswered ARP
/// requests; while its permission prompt is still open, sends fail at once. A single error is therefore
/// only a suspicion, confirmed against other addresses of the same subnet.
struct LocalAccess: Sendable {
    enum Verdict: Sendable, Equatable {
        /// The permission exists (or cannot be disproved): the error concerns the destination only.
        case reachable
        /// Everything was refused at first and works now: repeat the failed operation.
        case granted
        case denied
    }

    var interfaces: @Sendable () -> [InterfaceAddress] = { InterfaceAddress.all() }
    var gateway: @Sendable () async -> IPv4? = { await SystemNetworkInfo().currentNetwork()?.gateway }
    /// Sends one small datagram and returns 0 or the `errno`.
    var send: @Sendable (IPv4) -> Int32 = { ip in
        guard let fd = Sys.makeSocket(family: AF_INET, type: Sys.datagram, proto: Sys.udp) else { return Sys.lastError }
        // The discard port: nothing is expected back.
        return Sys.sendDatagram(fd.raw, [0], to: Endpoint(ip: ip, port: 9))
    }
    var isDarwin = Sys.isDarwin
    /// How long the user gets to answer the permission prompt.
    var patience: TimeInterval = 15
    var pause: TimeInterval = 1
    /// The wait once access has been refused before.
    var deniedPatience: TimeInterval = 2
    var memory = AccessMemory.shared

    /// Call when `destination` answered: a neighbour that answers proves the permission.
    func recordAnswer(from destination: IPv4?) {
        if memory.wasDenied, isAttached(destination) { memory.record(denied: false) }
    }

    func suspects(_ code: Int32, destination: IPv4?) -> Bool {
        LocalNetwork.looksDenied(code, destination: destination, interfaces: interfaces(), isDarwin: isDarwin)
    }

    func confirm(_ code: Int32, destination: IPv4?) async throws -> Verdict {
        guard let destination, suspects(code, destination: destination) else { return .reachable }
        let others = await witnesses(for: destination)
        // Without another address to try, a refusal can never be told from a dead host.
        guard !others.isEmpty else { return .reachable }
        let deadline = Deadline.after(memory.wasDenied ? min(patience, deniedPatience) : patience)
        var refusedBefore = false
        while true {
            try Task.checkCancellation()
            if !allRefused(others) {
                memory.record(denied: false)
                return refusedBefore ? .granted : .reachable
            }
            refusedBefore = true
            if deadline.hasPassed {
                memory.record(denied: true)
                return .denied
            }
            try await Task.sleep(for: .seconds(pause))
        }
    }

    /// The router and up to three other host addresses of the destination's subnet.
    func witnesses(for destination: IPv4) async -> [IPv4] {
        let attached = interfaces().filter(\.isLANCandidate)
        guard let interface = attached.first(where: { $0.subnet?.contains(destination) == true }),
              let subnet = interface.subnet else { return [] }
        let own = Set(attached.compactMap(\.ipv4))
        func usable(_ ip: IPv4) -> Bool {
            subnet.contains(ip) && ip != subnet.network && ip != subnet.broadcast && ip != destination && !own.contains(ip)
        }
        var result: [IPv4] = []
        if let router = await gateway(), usable(router) { result.append(router) }
        let limit = result.count + 3
        let guesses = [subnet.network.rawValue &+ 1, subnet.network.rawValue &+ 2, subnet.broadcast.rawValue &- 1,
                       destination.rawValue &+ 1, destination.rawValue &- 1]
        for guess in guesses.map(IPv4.init(rawValue:)) where result.count < limit && usable(guess) && !result.contains(guess) {
            result.append(guess)
        }
        return result
    }

    private func allRefused(_ addresses: [IPv4]) -> Bool {
        var sawRefusal = false
        for address in addresses {
            switch send(address) {
            case EHOSTUNREACH, EPERM: sawRefusal = true
            case EHOSTDOWN: continue
            default: return false
            }
        }
        return sawRefusal
    }

    /// Whether `destination` is in a subnet the phone is directly part of.
    func isAttached(_ destination: IPv4?) -> Bool {
        guard let destination else { return false }
        return interfaces().contains { $0.isLANCandidate && $0.subnet?.contains(destination) == true }
    }

    /// The error to report for a failure that happened on this phone.
    func failure(_ code: Int32) -> NetworkToolError {
        LocalNetwork.hasConnection(interfaces()) ? .system(code: code) : .offline
    }
}
