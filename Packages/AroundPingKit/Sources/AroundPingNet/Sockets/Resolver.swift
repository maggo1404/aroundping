import AroundPingCore
import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Name resolution through the system resolver. `getaddrinfo` and `getnameinfo` block, so they run on
/// their own queue.
enum Resolver {
    private static let queue = DispatchQueue(label: "AroundPing.resolver", attributes: .concurrent)

    /// Trims and rejects what cannot be a host name or address literal.
    static func sanitize(_ host: String) throws(NetworkToolError) -> String {
        var name = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("["), name.hasSuffix("]") { name = String(name.dropFirst().dropLast()) }
        guard !name.isEmpty, name.utf8.count <= 253,
              name.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value != 127 }) else {
            throw .invalidInput
        }
        return name
    }

    /// "192.168.1", "1234" or "0x7f.1": `getaddrinfo` would read these as addresses nobody meant.
    static func isShorthandNumeric(_ name: String) -> Bool {
        guard IPv4(name) == nil, !name.contains(":") else { return false }
        guard let last = name.split(separator: ".").last else { return false }
        let lower = last.lowercased()
        if lower.hasPrefix("0x") { return lower.dropFirst(2).allSatisfy(\.isHexDigit) }
        return lower.utf8.allSatisfy { (48...57).contains($0) }
    }

    /// A sanitised host in the form DNS carries it.
    static func hostName(_ host: String) throws(NetworkToolError) -> String {
        // Checked after the mapping, which turns full-width digits into ordinary ones.
        let name = try IDNA.ascii(sanitize(host))
        guard !isShorthandNumeric(name) else { throw .invalidInput }
        return name
    }

    /// All addresses of `host`, the one to use first. Ports are zero.
    static func resolve(_ host: String, timeout: TimeInterval = 10) async throws -> [Endpoint] {
        let name = try hostName(host)
        let literal = IPv4(name).map { Endpoint(ip: $0, port: 0) }
        if let literal, hasRoute(literal) { return [literal] }
        // Without a route an IPv4 literal still goes to the resolver, which knows about NAT64.
        let flags = literal == nil ? 0 : Sys.synthesisFlags
        let found = await offPool(timeout: timeout) { lookup(name, flags: flags) }
        try Task.checkCancellation()
        var addresses = found ?? []
        if let literal, !addresses.contains(literal) { addresses.append(literal) }
        guard !addresses.isEmpty else {
            if !LocalNetwork.hasConnection(InterfaceAddress.all()) { throw NetworkToolError.offline }
            throw found == nil ? NetworkToolError.timedOut : NetworkToolError.hostNotFound(host)
        }
        return order(addresses, hasRoute: hasRoute)
    }

    /// Routable addresses before others, IPv4 before IPv6 among equals.
    static func order(_ addresses: [Endpoint], hasRoute: (Endpoint) -> Bool) -> [Endpoint] {
        let rated = addresses.map { (endpoint: $0, routable: hasRoute($0)) }
        func group(_ routable: Bool, _ ipv6: Bool) -> [Endpoint] {
            rated.filter { $0.routable == routable && $0.endpoint.isIPv6 == ipv6 }.map(\.endpoint)
        }
        return group(true, false) + group(true, true) + group(false, false) + group(false, true)
    }

    /// Connecting a datagram socket only consults the routing table; nothing is sent.
    static func hasRoute(_ endpoint: Endpoint) -> Bool {
        guard let fd = Sys.makeSocket(family: endpoint.family, type: Sys.datagram, proto: Sys.udp) else { return false }
        return Sys.connectSocket(fd.raw, to: endpoint.with(port: 9)) == 0
    }

    static func reverseName(of endpoint: Endpoint, timeout: TimeInterval) async -> String? {
        let name = await offPool(timeout: timeout) { () -> String in
            endpoint.withSockaddr { address, length in
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(address, length, &host, socklen_t(host.count), nil, 0, NI_NAMEREQD) == 0 else { return "" }
                return String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
        }
        return name.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func lookup(_ name: String, flags: Int32) -> [Endpoint] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_flags = flags
        hints.ai_socktype = Sys.datagram
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        var result: [Endpoint] = []
        var next = list
        while let entry = next?.pointee {
            if let address = entry.ai_addr, let endpoint = Endpoint(address: address, length: entry.ai_addrlen),
               !result.contains(endpoint) {
                result.append(endpoint)
            }
            next = entry.ai_next
        }
        return result
    }

    /// Runs blocking `work` off the cooperative pool. nil on timeout or cancellation; the abandoned
    /// call finishes on its own and its result is dropped.
    private static func offPool<Value: Sendable>(timeout: TimeInterval, _ work: @escaping @Sendable () -> Value) async -> Value? {
        let once = Once<Value?>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                once.install(continuation)
                queue.async { once.resume(work()) }
                queue.asyncAfter(deadline: .now() + timeout) { once.resume(nil) }
            }
        } onCancel: {
            once.resume(nil)
        }
    }
}

/// Resumes a continuation with the first value offered, also if it arrives before the continuation.
// @unchecked: all mutable state is guarded by `lock`.
private final class Once<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?
    private var early: Value?
    private var done = false

    func install(_ continuation: CheckedContinuation<Value, Never>) {
        lock.lock()
        if let early {
            lock.unlock()
            continuation.resume(returning: early)
        } else {
            self.continuation = continuation
            lock.unlock()
        }
    }

    func resume(_ value: Value) {
        lock.lock()
        guard !done else { return lock.unlock() }
        done = true
        let waiting = continuation
        continuation = nil
        if waiting == nil { early = value }
        lock.unlock()
        waiting?.resume(returning: value)
    }
}
