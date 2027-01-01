/// Addresses a port scan covers, as typed by the user: "192.168.1.0/24", "192.168.1.10-192.168.1.50" or "192.168.1.10-50".
public struct AddressRange: Hashable, Sendable, CustomStringConvertible {
    public static let maximumAddresses = 1024
    /// Most probes (addresses times ports) of one range scan.
    public static let maximumProbes = 65_536

    public let first: IPv4
    public let last: IPv4

    /// nil when the text is no range at all but may be a single host ("nas.local", "192.168.1.5").
    /// The rules for size and private addresses are those of `RemoteRange`. Network and broadcast address of a CIDR
    /// range are left out (not for /31 and /32).
    public static func parse(_ text: String) -> Result<AddressRange, RemoteRange.Problem>? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("/") {
            return RemoteRange.parse(text).map { subnet in
                // Network and broadcast address are no hosts, except in /31 and /32.
                let spare: UInt32 = subnet.prefix < 31 ? 1 : 0
                return AddressRange(first: IPv4(rawValue: subnet.network.rawValue + spare),
                                    last: IPv4(rawValue: subnet.broadcast.rawValue - spare))
            }
        }
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count > 1 else { return nil }
        guard let first = IPv4(parts[0]) else {
            // Host names have hyphens too; only digits and dots show that a range was meant.
            let numeric = text.allSatisfy { $0.isASCII && ($0.isNumber || $0.isWhitespace || $0 == "." || $0 == "-") }
            return numeric ? .failure(.malformed) : nil
        }
        guard parts.count == 2, let last = end(parts[1], after: first), first <= last else { return .failure(.malformed) }
        guard last.rawValue - first.rawValue < UInt32(maximumAddresses) else { return .failure(.tooLarge) }
        guard RemoteRange.isPrivate(first, last) else { return .failure(.notPrivate) }
        return .success(AddressRange(first: first, last: last))
    }

    /// A whole address, or only its last number.
    private static func end(_ text: String, after first: IPv4) -> IPv4? {
        if let address = IPv4(text) { return address }
        guard (1...3).contains(text.count), text.utf8.allSatisfy({ (48...57).contains($0) }),
              let octet = UInt8(text) else { return nil }
        return IPv4(rawValue: first.rawValue & ~0xFF | UInt32(octet))
    }

    init(first: IPv4, last: IPv4) { self.first = first; self.last = last }

    public var count: Int { Int(last.rawValue - first.rawValue) + 1 }
    public var addresses: [IPv4] { (first.rawValue...last.rawValue).map { IPv4(rawValue: $0) } }
    public func contains(_ ip: IPv4) -> Bool { first <= ip && ip <= last }
    public var description: String { "\(first)-\(last)" }
}
