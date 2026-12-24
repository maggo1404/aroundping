import AroundPingCore

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// One address of one interface, as `getifaddrs` reports it.
struct InterfaceAddress: Sendable, Hashable {
    var name: String
    var isUp: Bool
    var isLoopback: Bool
    var isPointToPoint: Bool
    var ipv4: IPv4?
    var netmask: IPv4?
    var ipv6: String?

    static func all() -> [InterfaceAddress] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var result: [InterfaceAddress] = []
        var next = list
        while let pointer = next {
            let entry = pointer.pointee
            next = entry.ifa_next
            guard let namePointer = entry.ifa_name, let address = entry.ifa_addr else { continue }
            let flags = UInt32(truncatingIfNeeded: entry.ifa_flags)
            var item = InterfaceAddress(
                name: String(cString: namePointer),
                isUp: flags & UInt32(IFF_UP) != 0 && flags & UInt32(IFF_RUNNING) != 0,
                isLoopback: flags & UInt32(IFF_LOOPBACK) != 0,
                isPointToPoint: flags & UInt32(IFF_POINTOPOINT) != 0)
            switch Sys.family(of: address) {
            case AF_INET:
                item.ipv4 = Sys.ipv4(in: address)
                item.netmask = entry.ifa_netmask.map { Sys.ipv4(in: $0) }
            case AF_INET6:
                let text = Endpoint(address: address, length: socklen_t(MemoryLayout<sockaddr_in6>.size))?.addressString
                item.ipv6 = text.map { String($0.prefix { $0 != "%" }) }
            default:
                continue
            }
            result.append(item)
        }
        return result
    }

    /// Wi-Fi and wired interfaces. VPN (utun, ipsec), cellular (pdp_ip) and the hotspot bridge never match.
    var isLANCandidate: Bool {
        let prefixes = Sys.isDarwin ? ["en"] : ["en", "eth", "wl"]
        return isUp && !isLoopback && !isPointToPoint && prefixes.contains { name.hasPrefix($0) }
    }

    /// The directly attached subnet; nil for host routes and point-to-point links.
    var subnet: Subnet? {
        guard let ipv4, let netmask else { return nil }
        let prefix = netmask.rawValue.nonzeroBitCount
        guard prefix > 0, prefix < 31, Subnet.mask(prefix) == netmask.rawValue else { return nil }
        return Subnet(containing: ipv4, prefix: prefix)
    }
}

enum LocalNetwork {
    static func isPrivate(_ ip: IPv4) -> Bool {
        let blocks: [(UInt32, Int)] = [(0x0A00_0000, 8), (0xAC10_0000, 12), (0xC0A8_0000, 16), (0xA9FE_0000, 16)]
        return blocks.contains { ip.rawValue & Subnet.mask($0.1) == $0.0 }
    }

    /// Whether a send or connect error is plausibly iOS refusing local network access: it reports
    /// EHOSTUNREACH (sometimes EPERM) at once for hosts on the attached subnet.
    static func looksDenied(
        _ code: Int32, destination: IPv4?, interfaces: @autoclosure () -> [InterfaceAddress] = InterfaceAddress.all(),
        isDarwin: Bool = Sys.isDarwin
    ) -> Bool {
        guard isDarwin, code == EHOSTUNREACH || code == EPERM, let destination, isPrivate(destination) else { return false }
        return interfaces().contains { $0.isLANCandidate && $0.subnet?.contains(destination) == true }
    }

    /// Whether any interface but loopback has an address that leads somewhere (Wi-Fi, cable or cellular).
    static func hasConnection(_ interfaces: [InterfaceAddress]) -> Bool {
        interfaces.contains { item in
            guard item.isUp, !item.isLoopback else { return false }
            if let ipv4 = item.ipv4, ipv4.rawValue >> 16 != 0xA9FE { return true }
            return item.ipv6.map { !$0.lowercased().hasPrefix("fe80") } ?? false
        }
    }

    /// Errors that mean the destination cannot be reached, as opposed to a fault of our own.
    static func isUnreachable(_ code: Int32) -> Bool {
        [EHOSTUNREACH, ENETUNREACH, EHOSTDOWN, ENETDOWN, ECONNREFUSED].contains(code)
    }
}
