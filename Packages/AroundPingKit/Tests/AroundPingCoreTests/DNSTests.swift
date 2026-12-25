import Testing
@testable import AroundPingCore

/// Builds a response by hand: header counts followed by raw sections.
private func message(flags: UInt16 = 0x8180, questions: UInt16 = 0, answers: UInt16 = 0, additionals: UInt16 = 0,
                     body: [UInt8]) -> [UInt8] {
    var bytes: [UInt8] = []
    for word in [0x1234, flags, questions, answers, 0, additionals] as [UInt16] {
        bytes += [UInt8(word >> 8), UInt8(word & 0xFF)]
    }
    return bytes + body
}

private func record(_ name: [UInt8], _ type: UInt16, _ data: [UInt8], cls: UInt16 = 1) -> [UInt8] {
    name + [UInt8(type >> 8), UInt8(type & 0xFF), UInt8(cls >> 8), UInt8(cls & 0xFF), 0, 0, 0, 120,
            UInt8(data.count >> 8), UInt8(data.count & 0xFF)] + data
}

private func wire(_ name: String) -> [UInt8] { DNSMessage.encode(name: name) ?? [] }

@Suite struct DNSTests {
    @Test func buildsQueries() throws {
        let query = try #require(DNSMessage.query(id: 7, name: "example.com", type: .mx))
        let parsed = try #require(DNSMessage(parsing: query))
        #expect(parsed.id == 7 && !parsed.isResponse && parsed.answers.isEmpty)
        #expect(query[2] == 0x01)
        let multicast = try #require(DNSMessage.query(id: 0, name: "host.local", type: .a, unicastResponse: true))
        #expect(multicast[2] == 0 && multicast[multicast.count - 2] == 0x80)
    }

    @Test func rejectsBadNames() {
        for name in ["", "a..b", String(repeating: "a", count: 64), String(repeating: "abcdefgh.", count: 32), "a\\", "a\\25"] {
            #expect(DNSMessage.query(id: 1, name: name, type: .a) == nil, "\(name)")
        }
    }

    @Test func parsesEveryRecordType() throws {
        let owner = wire("example.com")
        let pointer: [UInt8] = [0xC0, 12]
        let mx: [UInt8] = [0, 10, 4] + Array("mail".utf8) + pointer
        let body = record(owner, 1, [192, 0, 2, 1], cls: 0x8001)
            + record(pointer, 28, [0x20, 1, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1])
            + record(pointer, 15, mx)
            + record(pointer, 16, [2] + Array("ab".utf8) + [2] + Array("cd".utf8))
            + record(pointer, 33, [0, 1, 0, 2, 0x1F, 0x90] + wire("srv.example.com"))
            + record(pointer, 6, wire("ns.a") + wire("admin.a") + [0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0, 4, 0, 0, 0, 5])
            + record(pointer, 257, [0, 5] + Array("issue".utf8) + Array("ca.test".utf8))
            + record(pointer, 5, pointer) + record(pointer, 2, pointer) + record(pointer, 12, pointer)
            + record(pointer, 99, [1, 2, 3])
        let parsed = try #require(DNSMessage(parsing: message(answers: 11, body: body)))
        #expect(parsed.answers.map(\.value) == [
            "192.0.2.1", "2001:db8::1", "10 mail.example.com", "abcd", "1 2 8080 srv.example.com",
            "ns.a admin.a 1 2 3 4 5", "0 issue \"ca.test\"", "example.com", "example.com", "example.com",
        ])
        #expect(parsed.answers.allSatisfy { $0.name == "example.com" && $0.ttl == 120 })
    }

    @Test func escapesAndRestoresInstanceNames() throws {
        let label = Array("Dr. Küche\\1".utf8)
        let name = [UInt8(label.count)] + label + wire("_airplay._tcp.local")
        let parsed = try #require(DNSMessage(parsing: message(answers: 1, body: record(wire("a"), 12, name))))
        let value = try #require(parsed.answers.first?.value)
        #expect(value == "Dr\\. Küche\\\\1._airplay._tcp.local")
        #expect(DNSMessage.encode(name: value) == name)
    }

    @Test func rejectsMalformedMessages() {
        // Pointer to itself, pointer forward, two pointers referencing each other.
        for body in [record([0xC0, 12], 1, [1, 2, 3, 4]), record([0xC0, 40], 1, [1, 2, 3, 4]),
                     record([1, 97, 0xC0, 12], 1, [1, 2, 3, 4])] {
            #expect(DNSMessage(parsing: message(answers: 1, body: body)) == nil)
        }
        #expect(DNSMessage(parsing: message(answers: 1, body: record(wire("a"), 1, [1, 2, 3]))) == nil)
        #expect(DNSMessage(parsing: message(answers: 1, body: record(wire("a"), 16, [9, 1]))) == nil)
        #expect(DNSMessage(parsing: message(answers: 500, body: [])) == nil)
        let label: [UInt8] = [63] + Array(repeating: 97, count: 63)
        var long: [UInt8] = []
        for _ in 0..<5 { long += label }
        long.append(0)
        #expect(DNSMessage(parsing: message(answers: 1, body: record(long, 1, [1, 2, 3, 4]))) == nil)
    }

    @Test func keepsCompleteRecordsOfTruncatedResponses() throws {
        let body = record(wire("a"), 1, [1, 2, 3, 4])
        let parsed = try #require(DNSMessage(parsing: message(flags: 0x8383, answers: 3, body: body)))
        #expect(parsed.isTruncated && parsed.responseCode == 3 && parsed.answers.count == 1)
    }

    @Test func survivesRandomAndCutInput() throws {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<5000 {
            let count = Int.random(in: 0...200, using: &generator)
            _ = DNSMessage(parsing: (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
        }
        let valid = message(answers: 2, body: record(wire("host.local"), 33, [0, 0, 0, 0, 0, 80] + wire("x.local"))
                            + record([0xC0, 12], 16, [3, 1, 2, 3]))
        #expect(DNSMessage(parsing: valid) != nil)
        for length in 0..<valid.count { #expect(DNSMessage(parsing: Array(valid.prefix(length))) == nil) }
        for _ in 0..<20_000 {
            var mutated = valid
            for _ in 0..<Int.random(in: 1...4) {
                mutated[Int.random(in: 0..<mutated.count)] = .random(in: 0...255)
            }
            _ = DNSMessage(parsing: mutated)
        }
    }

    @Test func reverseNames() {
        #expect(DNSMessage.reverseName(for: "192.168.1.20") == "20.1.168.192.in-addr.arpa")
        #expect(DNSMessage.reverseName(for: "2001:db8::567:89ab")
            == "b.a.9.8.7.6.5.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.8.b.d.0.1.0.0.2.ip6.arpa")
        #expect(DNSMessage.reverseName(for: "fe80::1%en0") != nil)
        #expect(DNSMessage.reverseName(for: "::ffff:192.0.2.1") != nil)
        for bad in ["", "example.com", "1:2", ":::", "1::2::3", "12345::", "::1.2.3"] {
            #expect(DNSMessage.reverseName(for: bad) == nil, "\(bad)")
        }
    }
}
