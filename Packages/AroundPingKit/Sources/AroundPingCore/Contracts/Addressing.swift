import Foundation

/// IPv4 address stored in host byte order. Named `IPv4` to avoid clashing with `Network.IPv4Address`.
public struct IPv4: Hashable, Comparable, Sendable, Codable, CustomStringConvertible {
    public let rawValue: UInt32

    public init(rawValue: UInt32) { self.rawValue = rawValue }

    /// Strict dotted-quad parser: exactly four decimal parts, 0...255.
    public init?(_ string: String) {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var value: UInt32 = 0
        for part in parts {
            guard (1...3).contains(part.count), part.utf8.allSatisfy({ (48...57).contains($0) }),
                  let octet = UInt8(part) else { return nil }
            value = value << 8 | UInt32(octet)
        }
        rawValue = value
    }

    public var octets: [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: rawValue >> $0) } }
    public var description: String { octets.map(String.init).joined(separator: ".") }
    public static func < (lhs: IPv4, rhs: IPv4) -> Bool { lhs.rawValue < rhs.rawValue }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let value = IPv4(try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid IPv4 address")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

public struct Subnet: Hashable, Sendable, Codable, CustomStringConvertible {
    public let network: IPv4
    public let prefix: Int

    /// Masks `address` down to its network address. `prefix` is clamped to 0...32.
    public init(containing address: IPv4, prefix: Int) {
        let bits = min(max(prefix, 0), 32)
        self.prefix = bits
        network = IPv4(rawValue: address.rawValue & Subnet.mask(bits))
    }

    public static func mask(_ prefix: Int) -> UInt32 { prefix <= 0 ? 0 : UInt32.max << UInt32(32 - min(prefix, 32)) }
    public var netmask: IPv4 { IPv4(rawValue: Subnet.mask(prefix)) }
    public var broadcast: IPv4 { IPv4(rawValue: network.rawValue | ~Subnet.mask(prefix)) }
    public var description: String { "\(network)/\(prefix)" }
    public func contains(_ ip: IPv4) -> Bool { ip.rawValue & Subnet.mask(prefix) == network.rawValue }
}

/// 48-bit hardware address, canonical form "AA:BB:CC:DD:EE:FF".
public struct MACAddress: Hashable, Sendable, Codable, CustomStringConvertible {
    public let bytes: [UInt8]

    public init?(bytes: [UInt8]) {
        guard bytes.count == 6 else { return nil }
        self.bytes = bytes
    }

    /// Accepts ":" or "-" separated pairs, Cisco dotted form and twelve bare hex digits.
    public init?(_ string: String) {
        let hex = string.trimmingCharacters(in: .whitespacesAndNewlines).filter { !":-.".contains($0) }
        guard hex.utf8.count == 12, hex.allSatisfy(\.isHexDigit) else { return nil }
        let digits = Array(hex)
        let parsed = stride(from: 0, to: 12, by: 2).compactMap { UInt8(String(digits[$0...$0 + 1]), radix: 16) }
        guard parsed.count == 6 else { return nil }
        bytes = parsed
    }

    public var description: String {
        bytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16, uppercase: true) }.joined(separator: ":")
    }
    /// Locally administered: randomised by the device, so no vendor can be derived.
    public var isRandomized: Bool { bytes[0] & 0x02 != 0 }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let value = MACAddress(try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid MAC address")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}
