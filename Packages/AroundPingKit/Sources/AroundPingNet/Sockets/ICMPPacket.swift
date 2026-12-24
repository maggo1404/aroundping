import AroundPingCore

/// Building and parsing of ICMP messages from raw bytes (the iOS SDK has no usable header structs).
enum ICMPPacket {
    enum Message: Hashable, Sendable {
        case echoReply(identifier: UInt16, sequence: UInt16)
        /// The last three describe our echo request as quoted by the router.
        case timeExceeded(identifier: UInt16, sequence: UInt16, destination: [UInt8])
        case unreachable(identifier: UInt16, sequence: UInt16, destination: [UInt8])
    }

    static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var index = 0
        while index < bytes.count {
            let low = index + 1 < bytes.count ? UInt32(bytes[index + 1]) : 0
            sum &+= UInt32(bytes[index]) << 8 | low
            sum = (sum & 0xFFFF) &+ (sum >> 16)
            index += 2
        }
        return ~UInt16(truncatingIfNeeded: sum)
    }

    static func echoRequest(identifier: UInt16, sequence: UInt16, ipv6: Bool, payloadSize: Int = 32) -> [UInt8] {
        var packet: [UInt8] = [
            ipv6 ? 128 : 8, 0, 0, 0,
            UInt8(identifier >> 8), UInt8(identifier & 0xFF), UInt8(sequence >> 8), UInt8(sequence & 0xFF),
        ]
        packet += (0..<max(0, payloadSize)).map { UInt8(truncatingIfNeeded: $0 + 0x10) }
        // The ICMPv6 checksum covers a pseudo header and is filled in by the kernel.
        if !ipv6 {
            let sum = checksum(packet)
            packet[2] = UInt8(sum >> 8)
            packet[3] = UInt8(sum & 0xFF)
        }
        return packet
    }

    static func parseIPv4(_ datagram: [UInt8], includesIPHeader: Bool) -> Message? {
        var start = 0
        if includesIPHeader {
            guard let header = ipv4HeaderLength(datagram, at: 0), datagram[9] == 1 else { return nil }
            start = header
        }
        guard datagram.count >= start + 8 else { return nil }
        let type = datagram[start]
        switch type {
        case 0:
            return .echoReply(identifier: word(datagram, start + 4), sequence: word(datagram, start + 6))
        case 3, 11:
            // 8 bytes ICMP header, the original IP header, then at least 8 bytes of our request.
            let inner = start + 8
            guard let header = ipv4HeaderLength(datagram, at: inner), datagram[inner + 9] == 1 else { return nil }
            let original = inner + header
            guard datagram.count >= original + 8, datagram[original] == 8 else { return nil }
            let identifier = word(datagram, original + 4)
            let sequence = word(datagram, original + 6)
            let destination = Array(datagram[(inner + 16)..<(inner + 20)])
            return type == 11
                ? .timeExceeded(identifier: identifier, sequence: sequence, destination: destination)
                : .unreachable(identifier: identifier, sequence: sequence, destination: destination)
        default:
            return nil
        }
    }

    /// ICMPv6 datagrams arrive without the IPv6 header on both platforms.
    static func parseIPv6(_ datagram: [UInt8]) -> Message? {
        guard datagram.count >= 8 else { return nil }
        let type = datagram[0]
        switch type {
        case 129:
            return .echoReply(identifier: word(datagram, 4), sequence: word(datagram, 6))
        case 1, 3:
            // 8 bytes ICMPv6 header, the 40 byte original IPv6 header, then our request.
            guard datagram.count >= 56, datagram[8] >> 4 == 6, datagram[14] == 58, datagram[48] == 128 else { return nil }
            let identifier = word(datagram, 52)
            let sequence = word(datagram, 54)
            let destination = Array(datagram[32..<48])
            return type == 3
                ? .timeExceeded(identifier: identifier, sequence: sequence, destination: destination)
                : .unreachable(identifier: identifier, sequence: sequence, destination: destination)
        default:
            return nil
        }
    }

    private static func ipv4HeaderLength(_ bytes: [UInt8], at offset: Int) -> Int? {
        guard bytes.count >= offset + 20, bytes[offset] >> 4 == 4 else { return nil }
        let length = Int(bytes[offset] & 0x0F) * 4
        guard length >= 20, bytes.count >= offset + length else { return nil }
        return length
    }

    private static func word(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
    }
}
