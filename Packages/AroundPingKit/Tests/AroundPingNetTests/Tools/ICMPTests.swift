import AroundPingCore
import Foundation
import Testing
@testable import AroundPingNet

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

private func ipHeader(source: [UInt8], destination: [UInt8], words: UInt8 = 5) -> [UInt8] {
    var header: [UInt8] = [0x40 | words, 0, 0, 0, 0, 0, 0, 0, 64, 1, 0, 0]
    header += source + destination
    header += [UInt8](repeating: 0, count: Int(words) * 4 - 20)
    return header
}

private let target: [UInt8] = [93, 184, 216, 34]
private let router: [UInt8] = [192, 168, 1, 1]
private let phone: [UInt8] = [192, 168, 1, 2]

private func timeExceeded(identifier: UInt16, sequence: UInt16, type: UInt8 = 11) -> [UInt8] {
    let original = ICMPPacket.echoRequest(identifier: identifier, sequence: sequence, ipv6: false)
    return [type, 0, 0, 0, 0, 0, 0, 0] + ipHeader(source: phone, destination: target, words: 6) + original.prefix(8)
}

@Suite struct ICMPPacketTests {
    @Test func checksumMatchesRFC1071() {
        #expect(ICMPPacket.checksum([0x00, 0x01, 0xF2, 0x03, 0xF4, 0xF5, 0xF6, 0xF7]) == 0x220D)
        #expect(ICMPPacket.checksum([0x01]) == 0xFEFF)
        let packet = ICMPPacket.echoRequest(identifier: 0xBEEF, sequence: 3, ipv6: false)
        #expect(ICMPPacket.checksum(packet) == 0)
        #expect(Array(packet[4..<8]) == [0xBE, 0xEF, 0, 3])
    }

    @Test func echoReplyInLinuxAndDarwinLayout() {
        let reply: [UInt8] = [0, 0, 0, 0, 0x12, 0x34, 0, 9]
        let expected = ICMPPacket.Message.echoReply(identifier: 0x1234, sequence: 9)
        #expect(ICMPPacket.parseIPv4(reply, includesIPHeader: false) == expected)
        let darwin = ipHeader(source: target, destination: phone) + reply
        #expect(ICMPPacket.parseIPv4(darwin, includesIPHeader: true) == expected)
    }

    @Test func timeExceededInLinuxAndDarwinLayout() {
        let message = timeExceeded(identifier: 5, sequence: 6)
        let expected = ICMPPacket.Message.timeExceeded(identifier: 5, sequence: 6, destination: target)
        #expect(ICMPPacket.parseIPv4(message, includesIPHeader: false) == expected)
        let darwin = ipHeader(source: router, destination: phone) + message
        #expect(ICMPPacket.parseIPv4(darwin, includesIPHeader: true) == expected)
        #expect(ICMPPacket.parseIPv4(timeExceeded(identifier: 5, sequence: 6, type: 3), includesIPHeader: false)
            == .unreachable(identifier: 5, sequence: 6, destination: target))
    }

    @Test func icmpv6() {
        #expect(ICMPPacket.parseIPv6([129, 0, 0, 0, 0, 1, 0, 2]) == .echoReply(identifier: 1, sequence: 2))
        var inner = [UInt8](repeating: 0, count: 40)
        inner[0] = 0x60
        inner[6] = 58
        inner[39] = 1
        let message = [3, 0, 0, 0, 0, 0, 0, 0] + inner + ICMPPacket.echoRequest(identifier: 4, sequence: 5, ipv6: true).prefix(8)
        var destination = [UInt8](repeating: 0, count: 16)
        destination[15] = 1
        #expect(ICMPPacket.parseIPv6(message) == .timeExceeded(identifier: 4, sequence: 5, destination: destination))
    }

    @Test func truncatedAndRandomInputNeverCrashes() {
        let full = ipHeader(source: router, destination: phone) + timeExceeded(identifier: 1, sequence: 1)
        for length in 0..<full.count {
            _ = ICMPPacket.parseIPv4(Array(full.prefix(length)), includesIPHeader: true)
            _ = ICMPPacket.parseIPv6(Array(full.prefix(length)))
        }
        for _ in 0..<3000 {
            var bytes = (0..<Int.random(in: 0...120)).map { _ in UInt8.random(in: .min ... .max) }
            if Bool.random(), !bytes.isEmpty { bytes[0] = [0x45, 0x4F, 0x0B, 0x03].randomElement()! }
            _ = ICMPPacket.parseIPv4(bytes, includesIPHeader: true)
            _ = ICMPPacket.parseIPv4(bytes, includesIPHeader: false)
            _ = ICMPPacket.parseIPv6(bytes)
        }
    }
}

/// Answers every request according to `reply`, without a network.
// @unchecked: guarded by `lock`.
private final class FakeTransport: ICMPTransport, @unchecked Sendable {
    typealias Answer = (message: ICMPPacket.Message, source: Endpoint)
    let identifier: UInt16 = 42
    private let lock = NSLock()
    private var queue: [Answer] = []
    private let reply: @Sendable (_ sequence: UInt16, _ destination: Endpoint, _ ttl: Int?) -> (Int32, [Answer])

    init(_ reply: @escaping @Sendable (UInt16, Endpoint, Int?) -> (Int32, [Answer])) { self.reply = reply }

    func send(sequence: UInt16, to destination: Endpoint, ttl: Int?) -> Int32 {
        let (code, answers) = reply(sequence, destination, ttl)
        lock.withLock { queue += answers }
        return code
    }

    func receive(until deadline: Deadline) async -> Answer? {
        let next = lock.withLock { queue.isEmpty ? nil : queue.removeFirst() }
        if next == nil {
            let remaining = deadline.seconds(since: .now)
            if remaining > 0 { try? await Task.sleep(for: .seconds(remaining)) }
        }
        return next
    }
}

private func echo(_ sequence: UInt16, from source: Endpoint) -> FakeTransport.Answer {
    (.echoReply(identifier: 42, sequence: sequence), source)
}

private var canOpenPingSocket6: Bool { (try? ICMPSocket(ipv6: true)) != nil }
private var canOpenPingSocket: Bool { (try? ICMPSocket(ipv6: false)) != nil }

@Suite struct PingTests {
    @Test func matchesSequenceAndSource() async throws {
        let pinger = ICMPPinger(access: access()) { _ in
            FakeTransport { sequence, destination, _ in
                let stranger = Endpoint(ip: IPv4(rawValue: 0x0A00_0009), port: 0)
                switch sequence {
                case 1: return (0, [echo(9, from: destination), echo(1, from: stranger), echo(1, from: destination)])
                case 2: return (0, [echo(2, from: stranger)])
                case 3: return (EHOSTUNREACH, [])
                default:
                    let original = Array(destination.addressBytes)
                    return (0, [(.unreachable(identifier: 42, sequence: sequence, destination: original), stranger)])
                }
            }
        }
        var outcomes: [PingReply.Outcome] = []
        for try await reply in pinger.ping(host: "10.0.0.1", count: 4, interval: 0.05, timeout: 0.1) {
            #expect(reply.address == "10.0.0.1")
            outcomes.append(reply.outcome)
        }
        #expect(outcomes.count == 4)
        guard case .reply = outcomes.first else { Issue.record("no reply: \(outcomes)"); return }
        #expect(Array(outcomes.dropFirst()) == [.timeout, .unreachable, .unreachable])
    }

    @Test func rejectsBadInput() async {
        await #expect(throws: NetworkToolError.invalidInput) {
            for try await _ in ICMPPinger().ping(host: "", count: 1, interval: 1, timeout: 1) {}
        }
        await #expect(throws: NetworkToolError.invalidInput) {
            for try await _ in ICMPPinger().ping(host: "127.0.0.1", count: 0, interval: 1, timeout: 1) {}
        }
    }

    @Test func sweepYieldsEachResponderOnce() async {
        let hosts = (1...100).map { IPv4(rawValue: 0x0A00_0000 + $0) }
        let pinger = ICMPPinger { _ in
            FakeTransport { sequence, destination, _ in
                let even = (destination.ipv4?.rawValue ?? 1) % 2 == 0
                return (0, even ? [echo(sequence, from: destination), echo(sequence, from: destination)] : [])
            }
        }
        var found: [IPv4] = []
        for await (ip, _) in pinger.sweep(hosts, timeout: 0.3) { found.append(ip) }
        #expect(found.sorted() == hosts.filter { $0.rawValue % 2 == 0 })
    }

    @Test(.enabled(if: canOpenPingSocket, "ICMP sockets need net.ipv4.ping_group_range"))
    func pingsLoopback() async throws {
        var replies = 0
        for try await reply in ICMPPinger().ping(host: "127.0.0.1", count: 2, interval: 0.1, timeout: 1) {
            if reply.latency != nil { replies += 1 }
        }
        #expect(replies == 2)
        var swept: [IPv4] = []
        for await (ip, _) in ICMPPinger().sweep([localhost], timeout: 1) { swept.append(ip) }
        #expect(swept == [localhost])
    }
}

@Suite struct LoopbackICMPTests {
    @Test(.enabled(if: canOpenPingSocket6, "ICMPv6 sockets need net.ipv4.ping_group_range"))
    func pingsIPv6Loopback() async throws {
        var replies = 0
        for try await reply in ICMPPinger().ping(host: "::1", count: 2, interval: 0.1, timeout: 1) {
            if reply.latency != nil { replies += 1 }
        }
        #expect(replies == 2)
    }

    @Test(.enabled(if: canOpenPingSocket6, "ICMPv6 sockets need net.ipv4.ping_group_range"))
    func tracesIPv6Loopback() async throws {
        var hops: [TracerouteHop] = []
        for try await hop in ICMPTracer().trace(host: "::1", maximumHops: 3) { hops.append(hop) }
        #expect(hops.map(\.address) == ["::1"])
        #expect(hops.first?.isDestination == true)
    }

    @Test(.enabled(if: canOpenPingSocket, "ICMP sockets need net.ipv4.ping_group_range"))
    func tracesLoopback() async throws {
        var hops: [TracerouteHop] = []
        for try await hop in ICMPTracer().trace(host: "127.0.0.1", maximumHops: 3) { hops.append(hop) }
        #expect(hops.map(\.address) == ["127.0.0.1"])
        #expect(hops.first?.isDestination == true)
    }
}

@Suite struct TracerTests {
    @Test func walksHopsUntilTheDestination() async throws {
        let routerAddress = Endpoint(ip: IPv4(rawValue: 0xC0A8_0101), port: 0)
        let tracer = ICMPTracer(probeTimeout: 0.05, makeTransport: { _ in
            FakeTransport { sequence, destination, ttl in
                switch ttl {
                case 1:
                    let original = Array(destination.addressBytes)
                    return (0, [(.timeExceeded(identifier: 42, sequence: sequence, destination: original), routerAddress)])
                case 2: return (0, [])
                default: return (0, [echo(sequence, from: destination)])
                }
            }
        }, reverseName: { $0 == routerAddress ? "router.lan" : nil })
        var hops: [TracerouteHop] = []
        for try await hop in tracer.trace(host: "93.184.216.34", maximumHops: 30) { hops.append(hop) }
        #expect(hops.map(\.ttl) == [1, 2, 3])
        #expect(hops.map(\.address) == ["192.168.1.1", nil, "93.184.216.34"])
        #expect(hops.map(\.hostname) == ["router.lan", nil, nil])
        #expect(hops.map(\.latencies.count) == [3, 0, 3])
        #expect(hops.map(\.isDestination) == [false, false, true])
    }
}
