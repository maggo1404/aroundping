import AroundPingCore

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Everything that differs between Darwin and Glibc lives here. The wrappers also keep the C names
/// from being shadowed by Swift methods such as `TCPProbe.connect`.
enum Sys {
    #if canImport(Darwin)
    static let isDarwin = true
    static let stream: Int32 = SOCK_STREAM
    static let datagram: Int32 = SOCK_DGRAM
    static let sendFlags: Int32 = 0
    /// Lets `getaddrinfo` synthesise an IPv6 address for an IPv4 literal on NAT64 networks.
    static let synthesisFlags: Int32 = AI_V4MAPPED_CFG | AI_ADDRCONFIG
    #else
    static let isDarwin = false
    static let stream = Int32(SOCK_STREAM.rawValue)
    static let datagram = Int32(SOCK_DGRAM.rawValue)
    static let sendFlags = Int32(MSG_NOSIGNAL)
    static let synthesisFlags: Int32 = 0
    #endif

    /// Darwin prepends the IP header to datagrams read from an unprivileged ICMP socket, Linux does not.
    static let icmpIncludesIPHeader = isDarwin

    static let tcp = Int32(IPPROTO_TCP)
    static let udp = Int32(IPPROTO_UDP)
    static let icmp = Int32(IPPROTO_ICMP)
    static let icmpv6 = Int32(IPPROTO_ICMPV6)

    static var lastError: Int32 { errno }

    /// A non-blocking, close-on-exec socket. Returns nil with `errno` set on failure.
    static func makeSocket(family: Int32, type: Int32, proto: Int32) -> OwnedFD? {
        let raw = socket(family, type, proto)
        guard raw >= 0 else { return nil }
        let fd = OwnedFD(raw)
        let flags = fcntl(raw, F_GETFL, 0)
        guard flags >= 0, fcntl(raw, F_SETFL, flags | O_NONBLOCK) >= 0 else { return nil }
        _ = fcntl(raw, F_SETFD, FD_CLOEXEC)
        #if canImport(Darwin)
        // A write to a connection the peer closed must not kill the app with SIGPIPE.
        setOption(raw, level: SOL_SOCKET, name: SO_NOSIGPIPE, value: 1)
        #endif
        return fd
    }

    static func closeDescriptor(_ fd: Int32) { _ = close(fd) }

    @discardableResult
    static func setOption(_ fd: Int32, level: Int32, name: Int32, value: Int32) -> Bool {
        var value = value
        return setsockopt(fd, level, name, &value, socklen_t(MemoryLayout<Int32>.size)) == 0
    }

    static func setTTL(_ fd: Int32, _ ttl: Int32) -> Bool {
        setOption(fd, level: Int32(IPPROTO_IP), name: Int32(IP_TTL), value: ttl)
    }

    static func setHopLimit(_ fd: Int32, _ hops: Int32) -> Bool {
        setOption(fd, level: Int32(IPPROTO_IPV6), name: Int32(IPV6_UNICAST_HOPS), value: hops)
    }

    static func allowBroadcast(_ fd: Int32) -> Bool {
        setOption(fd, level: SOL_SOCKET, name: SO_BROADCAST, value: 1)
    }

    static func setReceiveBuffer(_ fd: Int32, bytes: Int32) {
        setOption(fd, level: SOL_SOCKET, name: SO_RCVBUF, value: bytes)
    }

    /// The pending asynchronous error of a socket, e.g. the result of a non-blocking connect.
    static func socketError(_ fd: Int32) -> Int32 {
        var error: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 else { return errno }
        return error
    }

    /// 0 on immediate success, otherwise `errno` (`EINPROGRESS` while connecting).
    static func connectSocket(_ fd: Int32, to endpoint: Endpoint) -> Int32 {
        endpoint.withSockaddr { connect(fd, $0, $1) == 0 ? 0 : errno }
    }

    static func bindSocket(_ fd: Int32, to endpoint: Endpoint) -> Int32 {
        endpoint.withSockaddr { bind(fd, $0, $1) == 0 ? 0 : errno }
    }

    /// Binds to the wildcard address and an ephemeral port.
    static func bindAny(_ fd: Int32, ipv6: Bool) {
        guard ipv6 else {
            _ = bindSocket(fd, to: Endpoint(ip: IPv4(rawValue: 0), port: 0))
            return
        }
        var address = sockaddr_in6()
        #if canImport(Darwin)
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        #endif
        address.sin6_family = sa_family_t(AF_INET6)
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
    }

    static func localPort(_ fd: Int32) -> UInt16? {
        var storage = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let result = withUnsafeMutablePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard result == 0 else { return nil }
        return Endpoint(storage: storage, length: length)?.port
    }

    /// 0 on success, otherwise `errno`.
    static func sendDatagram(_ fd: Int32, _ bytes: [UInt8], to endpoint: Endpoint) -> Int32 {
        endpoint.withSockaddr { address, length in
            bytes.withUnsafeBytes { buffer in
                sendto(fd, buffer.baseAddress, buffer.count, sendFlags, address, length) >= 0 ? 0 : errno
            }
        }
    }

    enum Received {
        case datagram(bytes: [UInt8], source: Endpoint?)
        /// Nothing to read right now.
        case wouldBlock
        /// A socket error; repeating the call at once would only spin.
        case failed(Int32)
    }

    static func receiveDatagram(_ fd: Int32, maximum: Int = 65_535) -> Received {
        var buffer = [UInt8](repeating: 0, count: maximum)
        var storage = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let count = buffer.withUnsafeMutableBytes { raw in
            withUnsafeMutablePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, raw.baseAddress, raw.count, 0, $0, &length)
                }
            }
        }
        guard count >= 0 else {
            let code = errno
            return code == EAGAIN || code == EINTR ? .wouldBlock : .failed(code)
        }
        return .datagram(bytes: Array(buffer[0..<Int(count)]), source: Endpoint(storage: storage, length: length))
    }

    /// Bytes written, or -1 with `errno` set.
    static func sendStream(_ fd: Int32, _ bytes: ArraySlice<UInt8>) -> Int {
        bytes.withUnsafeBytes { Int(send(fd, $0.baseAddress, $0.count, sendFlags)) }
    }

    /// Bytes read, 0 at end of stream, or -1 with `errno` set.
    static func receiveStream(_ fd: Int32, into buffer: inout [UInt8], at offset: Int) -> Int {
        buffer.withUnsafeMutableBytes { raw in
            guard offset < raw.count, let base = raw.baseAddress else { return 0 }
            return Int(recv(fd, base + offset, raw.count - offset, 0))
        }
    }

    static func ipv4Sockaddr(_ ip: IPv4, port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: ip.rawValue.bigEndian)
        return address
    }

    /// Family of a sockaddr. Darwin and Linux place and size the field differently.
    static func family(of address: UnsafePointer<sockaddr>) -> Int32 {
        Int32(address.pointee.sa_family)
    }

    /// The IPv4 address inside a `sockaddr_in`, also for the shortened netmasks Darwin can return
    /// (`sa_len` below 16, family possibly 0).
    static func ipv4(in address: UnsafePointer<sockaddr>) -> IPv4 {
        #if canImport(Darwin)
        let available = min(Int(address.pointee.sa_len), 8)
        #else
        let available = 8
        #endif
        let raw = UnsafeRawPointer(address)
        var value: UInt32 = 0
        for offset in 4..<8 {
            value = value << 8 | UInt32(offset < available ? raw.load(fromByteOffset: offset, as: UInt8.self) : 0)
        }
        return IPv4(rawValue: value)
    }
}

/// A file descriptor that is closed exactly once, when the last reference goes away.
final class OwnedFD: Sendable {
    let raw: Int32
    init(_ raw: Int32) { self.raw = raw }
    deinit { Sys.closeDescriptor(raw) }
}

/// Sockets and blocked lookups (on iOS each `getnameinfo` holds a kqueue) can together exceed the usual
/// soft limit of 256 descriptors.
enum DescriptorLimit {
    static let wanted: rlim_t = 1024

    /// The soft limit to have; never below the present one.
    static func target(soft: rlim_t, hard: rlim_t) -> rlim_t { max(soft, min(wanted, hard)) }

    /// Raises the limit on first use; a refusal leaves things as they were.
    static let raise: Void = {
        #if canImport(Darwin)
        let resource = RLIMIT_NOFILE
        #else
        let resource = __rlimit_resource_t(RLIMIT_NOFILE.rawValue)
        #endif
        var limit = rlimit()
        guard getrlimit(resource, &limit) == 0 else { return }
        let raised = target(soft: limit.rlim_cur, hard: limit.rlim_max)
        guard raised > limit.rlim_cur else { return }
        limit.rlim_cur = raised
        _ = setrlimit(resource, &limit)
    }()
}
