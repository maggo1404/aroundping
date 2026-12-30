import AroundPingCore

/// Which addresses of a subnet get probed.
enum HostPlan {
    /// Usable addresses, without network and broadcast (both are usable in /31 and /32), cut to `maximumHosts`
    /// around `own` for large subnets.
    static func hosts(in subnet: Subnet, around own: IPv4, maximumHosts: Int) -> [IPv4] {
        var first = UInt64(subnet.network.rawValue)
        var last = UInt64(subnet.broadcast.rawValue)
        if subnet.prefix < 31 {
            first += 1
            last -= 1
        }
        let limit = UInt64(max(maximumHosts, 1))
        if last - first + 1 > limit {
            let centre = min(max(UInt64(own.rawValue), first), last)
            let start = centre > first + limit / 2 ? centre - limit / 2 : first
            first = min(start, last - limit + 1)
            last = first + limit - 1
        }
        return (first...last).map { IPv4(rawValue: UInt32($0)) }
    }
}

extension IPv4 {
    /// 100.64.0.0/10, used by VPNs such as Tailscale.
    var isSharedAddress: Bool { rawValue >> 22 == 0x6440_0000 >> 22 }

    /// Private or link-local, i.e. an address that can only belong to a device nearby.
    var isLocalNetworkAddress: Bool {
        let value = rawValue
        return value >> 24 == 10 || value >> 20 == 0xAC1 || value >> 16 == 0xC0A8 || value >> 16 == 0xA9FE
    }
}
