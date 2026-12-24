import AroundPingCore

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A socket address of either family, kept as raw `sockaddr` bytes so it is `Sendable`.
struct Endpoint: Hashable, Sendable {
    private var bytes: [UInt8]
    let isIPv6: Bool

    var family: Int32 { isIPv6 ? AF_INET6 : AF_INET }

    init(ip: IPv4, port: UInt16) {
        var address = Sys.ipv4Sockaddr(ip, port: port)
        bytes = withUnsafeBytes(of: &address) { Array($0) }
        isIPv6 = false
    }

    init?(address: UnsafePointer<sockaddr>, length: socklen_t) {
        let family = Sys.family(of: address)
        let needed = family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size
        guard family == AF_INET || family == AF_INET6, Int(length) >= needed else { return nil }
        bytes = Array(UnsafeRawBufferPointer(start: UnsafeRawPointer(address), count: needed))
        isIPv6 = family == AF_INET6
    }

    init?(storage: sockaddr_storage, length: socklen_t) {
        var storage = storage
        let parsed = withUnsafePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Endpoint(address: $0, length: length) }
        }
        guard let parsed else { return nil }
        self = parsed
    }

    // Port and address sit at the same offsets on Darwin and Linux.
    var port: UInt16 {
        get { UInt16(bytes[2]) << 8 | UInt16(bytes[3]) }
        set { bytes[2] = UInt8(newValue >> 8); bytes[3] = UInt8(newValue & 0xFF) }
    }

    func with(port: UInt16) -> Endpoint {
        var copy = self
        copy.port = port
        return copy
    }

    /// The address alone, for comparing the source of a reply with the destination.
    var addressBytes: ArraySlice<UInt8> { isIPv6 ? bytes[8..<24] : bytes[4..<8] }

    var ipv4: IPv4? {
        isIPv6 ? nil : IPv4(rawValue: addressBytes.reduce(0) { $0 << 8 | UInt32($1) })
    }

    func withSockaddr<Result>(_ body: (UnsafePointer<sockaddr>, socklen_t) -> Result) -> Result {
        var storage = sockaddr_storage()
        withUnsafeMutableBytes(of: &storage) { $0.copyBytes(from: bytes) }
        let length = socklen_t(bytes.count)
        return withUnsafePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, length) }
        }
    }

    /// Numeric presentation, including the zone of a link-local IPv6 address.
    var addressString: String {
        if let ipv4 { return ipv4.description }
        return withSockaddr { address, length in
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return "" }
            return String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }
}
