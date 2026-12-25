import AroundPingCore
import Foundation

/// NetBIOS node status (RFC 1002): the one query on iOS that can reveal another device's MAC address.
enum NetBIOS {
    struct Status: Equatable, Sendable {
        var name: String?
        var mac: MACAddress?
    }

    static let port: UInt16 = 137

    static func statusRequest(id: UInt16) -> [UInt8] {
        var bytes: [UInt8] = [UInt8(id >> 8), UInt8(id & 0xFF), 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]
        // The wildcard name "*" in first-level encoding: "CK" followed by thirty "A".
        bytes += [32, 0x43, 0x4B] + [UInt8](repeating: 0x41, count: 30) + [0]
        bytes += [0, 0x21, 0, 0x01]
        return bytes
    }

    static func parseStatus(_ bytes: [UInt8]) -> Status? {
        guard bytes.count >= 12, bytes.count <= 4096, bytes[2] & 0x80 != 0 else { return nil }
        var offset = 12
        func word(_ at: Int) -> Int? {
            at + 1 < bytes.count ? Int(bytes[at]) << 8 | Int(bytes[at + 1]) : nil
        }
        func skipName() -> Bool {
            while offset < bytes.count {
                let length = Int(bytes[offset])
                if length == 0 { offset += 1; return true }
                if length & 0xC0 == 0xC0 { offset += 2; return true }
                offset += length + 1
            }
            return false
        }
        guard let questions = word(4), let answers = word(6), answers > 0, questions <= 4 else { return nil }
        for _ in 0..<questions {
            guard skipName() else { return nil }
            offset += 4
        }
        guard skipName(), word(offset) == 0x21, offset + 10 < bytes.count else { return nil }
        offset += 10
        let count = Int(bytes[offset])
        offset += 1
        guard offset + count * 18 <= bytes.count else { return nil }

        var workstation: String?
        var fileServer: String?
        for _ in 0..<count {
            let suffix = bytes[offset + 15]
            let isGroup = bytes[offset + 16] & 0x80 != 0
            if !isGroup, suffix == 0x00 || suffix == 0x20, let name = cleanName(bytes[offset..<offset + 15]) {
                if suffix == 0x00 { workstation = workstation ?? name } else { fileServer = fileServer ?? name }
            }
            offset += 18
        }
        var mac: MACAddress?
        if offset + 6 <= bytes.count {
            let raw = Array(bytes[offset..<offset + 6])
            // Samba reports zeros instead of its address.
            if raw.contains(where: { $0 != 0 }), raw.contains(where: { $0 != 0xFF }) { mac = MACAddress(bytes: raw) }
        }
        let name = workstation ?? fileServer
        return name == nil && mac == nil ? nil : Status(name: name, mac: mac)
    }

    /// NetBIOS names use the OEM code page; CP850 is the western European one.
    static func decodeCP850(_ bytes: [UInt8]) -> String {
        String(bytes.map { $0 < 0x80 ? Character(Unicode.Scalar($0)) : upperCP850[Int($0 - 0x80)] })
    }

    private static let upperCP850 = Array(
        "ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜø£Ø×ƒáíóúñÑªº¿®¬½¼¡«»░▒▓│┤ÁÂÀ©╣║╗╝¢¥┐└┴┬├─┼ãÃ╚╔╩╦╠═╬¤"
            + "ðÐÊËÈıÍÎÏ┘┌█▄¦Ì▀ÓßÔÒõÕµþÞÚÛÙýÝ¯´\u{AD}±‗¾¶§÷¸°¨·¹³²■\u{A0}")

    private static func cleanName(_ raw: ArraySlice<UInt8>) -> String? {
        guard raw.allSatisfy({ $0 == 0 || $0 >= 0x20 && $0 != 0x7F }) else { return nil }
        let text = decodeCP850(raw.filter { $0 != 0 }).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }
}
