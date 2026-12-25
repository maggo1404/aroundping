import Foundation

/// DNS wire format (RFC 1035) as used by unicast DNS and mDNS. All input is untrusted.
public struct DNSMessage: Sendable, Hashable {
    public var id: UInt16
    public var isResponse: Bool
    public var isTruncated: Bool
    public var responseCode: Int
    public var answers: [DNSRecord]
    public var additionals: [DNSRecord]

    private static let maximumSize = 65_535

    public static func query(id: UInt16, name: String, type: DNSRecordType, unicastResponse: Bool = false) -> [UInt8]? {
        guard let encoded = encode(name: name) else { return nil }
        var lower = name.lowercased()
        if lower.hasSuffix(".") { lower.removeLast() }
        // Unicast DNS wants Punycode; only mDNS carries UTF-8 names.
        guard lower.hasSuffix(".local") || name.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        // mDNS has no recursion; asking for it there is meaningless.
        let flags: UInt16 = unicastResponse || lower.hasSuffix(".local") ? 0 : 0x0100
        var bytes: [UInt8] = []
        for word in [id, flags, 1, 0, 0, 0] { bytes += [UInt8(word >> 8), UInt8(word & 0xFF)] }
        bytes += encoded
        bytes += [UInt8(type.rawValue >> 8), UInt8(type.rawValue & 0xFF), unicastResponse ? 0x80 : 0, 1]
        return bytes
    }

    public init?(parsing bytes: [UInt8]) {
        guard bytes.count >= 12, bytes.count <= Self.maximumSize else { return nil }
        var reader = Reader(bytes: bytes)
        guard let id = reader.u16(), let flags = reader.u16(), let questions = reader.u16(), let answerCount = reader.u16(),
              let authorityCount = reader.u16(), let additionalCount = reader.u16() else { return nil }
        self.id = id
        isResponse = flags & 0x8000 != 0
        isTruncated = flags & 0x0200 != 0
        responseCode = Int(flags & 0x000F)
        answers = []
        additionals = []

        var complete = true
        for _ in 0..<questions {
            guard reader.name() != nil, reader.skip(4) else { complete = false; break }
        }
        let counts = [Int(answerCount), Int(authorityCount), Int(additionalCount)]
        for (section, count) in counts.enumerated() where complete {
            for _ in 0..<count {
                guard let record = reader.record() else { complete = false; break }
                guard let record = record.value else { continue }
                if section == 0 { answers.append(record) } else if section == 2 { additionals.append(record) }
            }
        }
        // A server that sets TC cuts records off; what arrived before is still good.
        if !complete && !isTruncated { return nil }
    }

    public static func reverseName(for address: String) -> String? {
        if let v4 = IPv4(address) {
            return v4.octets.reversed().map(String.init).joined(separator: ".") + ".in-addr.arpa"
        }
        guard let bytes = parseIPv6(address) else { return nil }
        let digits = Array("0123456789abcdef")
        var labels: [String] = []
        for byte in bytes.reversed() {
            labels.append(String(digits[Int(byte & 0x0F)]))
            labels.append(String(digits[Int(byte >> 4)]))
        }
        return labels.joined(separator: ".") + ".ip6.arpa"
    }

    // MARK: Names

    /// Understands the escapes produced by the parser: "\.", "\\" and "\DDD".
    static func encode(name: String) -> [UInt8]? {
        let input = Array(name.utf8)
        if input == [UInt8(ascii: ".")] { return [0] }
        guard !input.isEmpty, input.count <= 1024 else { return nil }
        var result: [UInt8] = []
        var label: [UInt8] = []
        var index = 0
        func close() -> Bool {
            guard (1...63).contains(label.count) else { return false }
            result.append(UInt8(label.count))
            result += label
            label.removeAll()
            return true
        }
        while index < input.count {
            let byte = input[index]
            if byte == UInt8(ascii: "\\") {
                guard index + 1 < input.count else { return nil }
                let next = input[index + 1]
                if (48...57).contains(next) {
                    guard index + 3 < input.count,
                          input[(index + 1)...(index + 3)].allSatisfy({ (48...57).contains($0) }) else { return nil }
                    let value = input[(index + 1)...(index + 3)].reduce(0) { $0 * 10 + Int($1 - 48) }
                    guard value <= 255 else { return nil }
                    label.append(UInt8(value))
                    index += 4
                } else {
                    label.append(next)
                    index += 2
                }
            } else if byte == UInt8(ascii: ".") {
                guard close() else { return nil }
                index += 1
            } else {
                label.append(byte)
                index += 1
            }
        }
        if !label.isEmpty { guard close() else { return nil } }
        result.append(0)
        return result.count <= 255 ? result : nil
    }

    private static func presentation(of label: ArraySlice<UInt8>) -> String {
        var out: [UInt8] = []
        // Invalid UTF-8 is escaped byte by byte so the name can be sent back unchanged.
        let isText = String(validating: label, as: UTF8.self) != nil
        for byte in label {
            if byte == UInt8(ascii: ".") || byte == UInt8(ascii: "\\") {
                out += [UInt8(ascii: "\\"), byte]
            } else if byte < 32 || byte == 127 || (!isText && byte > 127) {
                out.append(UInt8(ascii: "\\"))
                out += [byte / 100 + 48, byte / 10 % 10 + 48, byte % 10 + 48]
            } else {
                out.append(byte)
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    // MARK: Addresses

    private static func parseIPv6(_ text: String) -> [UInt8]? {
        let address = text.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard address.utf8.count <= 45, address.contains(":") else { return nil }
        let halves = address.components(separatedBy: "::")
        guard halves.count <= 2 else { return nil }
        func groups(_ part: String, allowsIPv4: Bool) -> [UInt16]? {
            if part.isEmpty { return [] }
            let items = part.split(separator: ":", omittingEmptySubsequences: false)
            var result: [UInt16] = []
            for (offset, item) in items.enumerated() {
                if allowsIPv4, offset == items.count - 1, let v4 = IPv4(String(item)) {
                    result += [UInt16(v4.rawValue >> 16), UInt16(v4.rawValue & 0xFFFF)]
                } else {
                    guard (1...4).contains(item.utf8.count), item.allSatisfy(\.isHexDigit),
                          let value = UInt16(item, radix: 16) else { return nil }
                    result.append(value)
                }
            }
            return result
        }
        guard let head = groups(halves[0], allowsIPv4: halves.count == 1) else { return nil }
        var all = head
        if halves.count == 2 {
            guard let tail = groups(halves[1], allowsIPv4: true), head.count + tail.count < 8 else { return nil }
            all += Array(repeating: 0, count: 8 - head.count - tail.count) + tail
        }
        guard all.count == 8 else { return nil }
        return all.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
    }

    /// RFC 5952 form.
    private static func formatIPv6(_ bytes: ArraySlice<UInt8>) -> String {
        let data = Array(bytes)
        let groups = stride(from: 0, to: 16, by: 2).map { UInt16(data[$0]) << 8 | UInt16(data[$0 + 1]) }
        var best = (start: 0, length: 0)
        var start = 0
        var length = 0
        for (index, group) in groups.enumerated() {
            if group == 0 {
                if length == 0 { start = index }
                length += 1
                if length > best.length { best = (start, length) }
            } else {
                length = 0
            }
        }
        let text = groups.map { String($0, radix: 16) }
        guard best.length > 1 else { return text.joined(separator: ":") }
        return text[..<best.start].joined(separator: ":") + "::" + text[(best.start + best.length)...].joined(separator: ":")
    }

    // MARK: Reader

    private struct Reader {
        let bytes: [UInt8]
        var offset = 0

        mutating func u8() -> UInt8? {
            guard offset < bytes.count else { return nil }
            defer { offset += 1 }
            return bytes[offset]
        }

        mutating func u16() -> UInt16? {
            guard let high = u8(), let low = u8() else { return nil }
            return UInt16(high) << 8 | UInt16(low)
        }

        mutating func u32() -> UInt32? {
            guard let high = u16(), let low = u16() else { return nil }
            return UInt32(high) << 16 | UInt32(low)
        }

        mutating func skip(_ count: Int) -> Bool {
            guard count >= 0, offset + count <= bytes.count else { return false }
            offset += count
            return true
        }

        mutating func name() -> String? {
            var labels: [String] = []
            var position = offset
            // Every pointer must lead further back than anything visited, which rules out loops.
            var lowest = offset
            var end: Int?
            var wireLength = 1
            var jumps = 0
            while true {
                guard position < bytes.count else { return nil }
                let length = Int(bytes[position])
                if length == 0 {
                    offset = end ?? position + 1
                    return labels.isEmpty ? "." : labels.joined(separator: ".")
                }
                switch length & 0xC0 {
                case 0xC0:
                    guard position + 1 < bytes.count else { return nil }
                    let target = (length & 0x3F) << 8 | Int(bytes[position + 1])
                    jumps += 1
                    guard target < lowest, jumps <= 32 else { return nil }
                    if end == nil { end = position + 2 }
                    lowest = target
                    position = target
                case 0:
                    wireLength += length + 1
                    guard wireLength <= 255, position + 1 + length <= bytes.count else { return nil }
                    labels.append(DNSMessage.presentation(of: bytes[(position + 1)..<(position + 1 + length)]))
                    position += 1 + length
                default:
                    return nil
                }
            }
        }

        /// Outer nil: the message is broken. Inner nil: a record type we skip.
        mutating func record() -> (value: DNSRecord?, Void)? {
            guard let owner = name(), let rawType = u16(), u16() != nil, let ttl = u32(), let length = u16() else { return nil }
            let start = offset
            guard skip(Int(length)) else { return nil }
            let end = offset
            guard let type = DNSRecordType(rawValue: rawType) else { return (nil, ()) }
            offset = start
            guard let value = data(of: type, end: end) else { return nil }
            offset = end
            return (DNSRecord(name: owner, type: type, ttl: ttl, value: value), ())
        }

        /// Text of one character-string that must end before `end`.
        private mutating func string(end: Int) -> ArraySlice<UInt8>? {
            guard offset < end, let length = u8(), offset + Int(length) <= end else { return nil }
            defer { offset += Int(length) }
            return bytes[offset..<(offset + Int(length))]
        }

        private mutating func data(of type: DNSRecordType, end: Int) -> String? {
            let value: String
            switch type {
            case .a:
                guard end - offset == 4, let raw = u32() else { return nil }
                value = IPv4(rawValue: raw).description
            case .aaaa:
                guard end - offset == 16 else { return nil }
                value = DNSMessage.formatIPv6(bytes[offset..<end])
                offset = end
            case .ns, .cname, .ptr:
                guard let target = name() else { return nil }
                value = target
            case .mx:
                guard let preference = u16(), let exchange = name() else { return nil }
                value = "\(preference) \(exchange)"
            case .srv:
                guard let priority = u16(), let weight = u16(), let port = u16(), let target = name() else { return nil }
                value = "\(priority) \(weight) \(port) \(target)"
            case .soa:
                guard let primary = name(), let mailbox = name(), let serial = u32(), let refresh = u32(),
                      let retry = u32(), let expire = u32(), let minimum = u32() else { return nil }
                value = "\(primary) \(mailbox) \(serial) \(refresh) \(retry) \(expire) \(minimum)"
            case .txt:
                var joined: [UInt8] = []
                while offset < end {
                    guard let part = string(end: end) else { return nil }
                    joined += part
                }
                value = String(decoding: joined, as: UTF8.self)
            case .caa:
                guard offset < end, let flags = u8(), let tag = string(end: end) else { return nil }
                let text = String(decoding: bytes[offset..<end], as: UTF8.self)
                offset = end
                value = "\(flags) \(String(decoding: tag, as: UTF8.self)) \"\(text)\""
            }
            // Data must not spill past its declared length.
            return offset <= end ? value : nil
        }
    }
}
