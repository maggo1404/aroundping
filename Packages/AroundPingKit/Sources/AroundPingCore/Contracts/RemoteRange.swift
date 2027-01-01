/// The range a remote scan accepts, as typed by the user ("192.168.1.0/24").
public enum RemoteRange {
    public enum Problem: Error, Hashable, Sendable {
        case malformed
        /// More addresses than `ScanOptions.maximumHosts` allows.
        case tooLarge
        /// Internet addresses belong to someone else; only private ranges are scanned.
        case notPrivate
    }

    /// 1024 addresses.
    public static let shortestPrefix = 22

    /// Host bits may be set ("192.168.1.17/24"), surrounding spaces are ignored.
    public static func parse(_ text: String) -> Result<Subnet, Problem> {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let address = IPv4(String(parts[0])), (1...2).contains(parts[1].count),
              parts[1].utf8.allSatisfy({ (48...57).contains($0) }), let prefix = Int(parts[1]), prefix <= 32
        else { return .failure(.malformed) }
        guard prefix >= shortestPrefix else { return .failure(.tooLarge) }
        let subnet = Subnet(containing: address, prefix: prefix)
        return isPrivate(subnet.network, subnet.broadcast) ? .success(subnet) : .failure(.notPrivate)
    }

    /// Whether both ends lie in the same block of RFC 1918, shared address space (VPNs such as Tailscale) or link-local.
    static func isPrivate(_ first: IPv4, _ last: IPv4) -> Bool {
        let blocks: [(UInt32, Int)] = [
            (0x0A00_0000, 8), (0xAC10_0000, 12), (0xC0A8_0000, 16), (0x6440_0000, 10), (0xA9FE_0000, 16),
        ]
        return blocks.contains { base, length in
            let block = Subnet(containing: IPv4(rawValue: base), prefix: length)
            return block.contains(first) && block.contains(last)
        }
    }
}
