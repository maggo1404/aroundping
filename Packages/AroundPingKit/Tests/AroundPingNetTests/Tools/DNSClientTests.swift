import AroundPingCore
import Foundation
import Testing
@testable import AroundPingNet

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A response to `query` with the given flags and one A record per address.
private func response(to query: [UInt8], flags: UInt16 = 0x8180, addresses: [[UInt8]] = [[93, 184, 216, 34]]) -> [UInt8] {
    var bytes = [query[0], query[1], UInt8(flags >> 8), UInt8(flags & 0xFF), 0, 1, 0, UInt8(addresses.count), 0, 0, 0, 0]
    bytes += query[12...]
    for address in addresses {
        bytes += [0xC0, 0x0C, 0, 1, 0, 1, 0, 0, 0, 60, 0, 4] + address
    }
    return bytes
}

/// System server and fallback are the same loopback server under two names. The system timeout is
/// generous so that a loaded machine does not reach the fallback by accident.
private func client(port: UInt16, timeout: TimeInterval = 5, systemTimeout: TimeInterval = 10) -> DNSClient {
    DNSClient(port: port, timeout: timeout, systemTimeout: systemTimeout, fallback: "localhost") { "127.0.0.1" }
}

// @unchecked: guarded by `lock`.
private final class PortLog: @unchecked Sendable {
    private let lock = NSLock()
    private var ports: [UInt16] = []
    var count: Int { lock.withLock { ports.count } }

    func isFirst(_ port: UInt16) -> Bool {
        lock.withLock {
            if !ports.contains(port) { ports.append(port) }
            return ports.first == port
        }
    }
}

@Suite struct DNSClientTests {
    @Test func udpAnswerFromSystemServerIgnoringWrongID() async throws {
        let server = try loopbackSocket(type: Sys.datagram, proto: Sys.udp)
        let task = serveUDP(server.fd) { query in
            var wrong = response(to: query, addresses: [[6, 6, 6, 6]])
            wrong[1] ^= 0xFF
            return [wrong, response(to: query)]
        }
        defer { task.cancel() }
        let answer = try await client(port: server.port).query("example.com", type: .a, server: nil)
        #expect(answer.server == "127.0.0.1")
        #expect(answer.records.map(\.value) == ["93.184.216.34"])
    }

    @Test func truncatedAnswerIsRetriedOverTCP() async throws {
        let listener = try tcpListener()
        let udp = try loopbackSocket(type: Sys.datagram, proto: Sys.udp, port: listener.port)
        let udpTask = serveUDP(udp.fd) { [response(to: $0, flags: 0x8380, addresses: [])] }
        let tcpTask = serveTCPOnce(listener.fd) { response(to: $0, addresses: [[1, 2, 3, 4], [5, 6, 7, 8]]) }
        defer { udpTask.cancel(); tcpTask.cancel() }
        // Two round trips through test servers that a loaded machine may schedule late.
        let patient = client(port: listener.port, timeout: 60)
        let answer = try await patient.query("example.com", type: .a, server: "127.0.0.1")
        #expect(answer.records.map(\.value) == ["1.2.3.4", "5.6.7.8"])
    }

    @Test func cancellationClosesTheTCPSocket() async throws {
        // The server receives the query over TCP, never answers, and watches for the client's close.
        let listener = try tcpListener()
        let udp = try loopbackSocket(type: Sys.datagram, proto: Sys.udp, port: listener.port)
        let udpTask = serveUDP(udp.fd) { [response(to: $0, flags: 0x8380, addresses: [])] }
        defer { udpTask.cancel() }
        let received = Counter()
        let closed = acceptAndAwaitClose(listener.fd) { received.next() }
        let port = listener.port
        let lookup = Task {
            try await client(port: port, timeout: 30).query("example.com", type: .a, server: "127.0.0.1")
        }
        for _ in 0..<1000 where received.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
        lookup.cancel()
        await #expect(throws: CancellationError.self) { _ = try await lookup.value }
        #expect(await closed.value)
    }

    @Test(arguments: [true, false])
    func fallsBackWhenTheSystemServerIsSilentOrRefuses(silent: Bool) async throws {
        let server = try loopbackSocket(type: Sys.datagram, proto: Sys.udp)
        // The system server and the fallback are asked from different sockets. Deciding by the source
        // port instead of by the order of arrival keeps retransmissions under load from mattering.
        let ports = PortLog()
        let task = serveUDP(server.fd) { query, port in
            guard ports.isFirst(port) else { return [response(to: query)] }
            return silent ? [] : [response(to: query, flags: 0x8185, addresses: [])]
        }
        defer { task.cancel() }
        // A refusal arrives at once, so only the silent case needs a short system timeout.
        let answer = try await client(port: server.port, systemTimeout: silent ? 0.6 : 10)
            .query("example.com", type: .a, server: nil)
        #expect(answer.server == "localhost")
        #expect(answer.records.count == 1)
        #expect(ports.count == 2)
    }

    @Test func oneLostPacketStaysWithTheSystemServer() async throws {
        let server = try loopbackSocket(type: Sys.datagram, proto: Sys.udp)
        let queries = Counter()
        let task = serveUDP(server.fd) { queries.next() == 1 ? [] : [response(to: $0)] }
        defer { task.cancel() }
        let answer = try await client(port: server.port, systemTimeout: 6).query("example.com", type: .a, server: nil)
        #expect(answer.server == "127.0.0.1")
        #expect(queries.value == 2)
    }

    @Test(arguments: ["nas", "printer.local", "nas.fritz.box", "host.home.arpa", "tv.lan", "db.internal"])
    func privateNamesNeverReachTheFallback(name: String) async throws {
        let server = try loopbackSocket(type: Sys.datagram, proto: Sys.udp)
        let queries = Counter()
        let task = serveUDP(server.fd) { query in
            queries.next()
            return [response(to: query, flags: 0x8185, addresses: [])]
        }
        defer { task.cancel() }
        await #expect(throws: NetworkToolError.serverRejected(5)) {
            _ = try await client(port: server.port).query(name, type: .a, server: nil)
        }
        #expect(queries.value == 1)
    }

    @Test func silentRouterStaysSilentForPrivateAddresses() async throws {
        let server = try loopbackSocket(type: Sys.datagram, proto: Sys.udp)
        await #expect(throws: NetworkToolError.timedOut) {
            _ = try await client(port: server.port, timeout: 0.2).query("192.168.1.9", type: .ptr, server: nil)
        }
        let nowhere = DNSClient(port: server.port, timeout: 0.2, fallback: "127.0.0.1") { nil }
        await #expect(throws: NetworkToolError.noLocalNetwork) {
            _ = try await nowhere.query("10.0.0.1", type: .ptr, server: nil)
        }
        withExtendedLifetime(server.fd) {}
    }

    @Test func whichNamesArePrivate() throws {
        for address in ["10.1.2.3", "172.16.0.1", "172.31.0.1", "192.168.0.1", "169.254.1.1", "100.64.0.1",
                        "fd00::1", "fe80::1", "::1"] {
            #expect(DNSClient.isPrivateName(try #require(DNSMessage.reverseName(for: address))), "\(address)")
        }
        for address in ["8.8.8.8", "172.32.0.1", "192.169.0.1", "2001:4860::8888"] {
            #expect(!DNSClient.isPrivateName(try #require(DNSMessage.reverseName(for: address))), "\(address)")
        }
        #expect(DNSClient.isPrivateName("fritz.box"))
        #expect(!DNSClient.isPrivateName("plan.example.com"))
        #expect(!DNSClient.isPrivateName("example.island"))
    }

    @Test func anExplicitServerNeverFallsBack() async throws {
        let server = try loopbackSocket(type: Sys.datagram, proto: Sys.udp)
        let task = serveUDP(server.fd) { [response(to: $0, flags: 0x8185, addresses: [])] }
        defer { task.cancel() }
        await #expect(throws: NetworkToolError.serverRejected(5)) {
            _ = try await client(port: server.port).query("example.com", type: .a, server: "127.0.0.1")
        }
    }

    @Test func umlautNamesGoOutAsPunycode() async throws {
        let server = try loopbackSocket(type: Sys.datagram, proto: Sys.udp)
        let task = serveUDP(server.fd) { query in
            let expected = Array("xn--mnchen-3ya".utf8)
            let matches = query.count > 13 + expected.count && Array(query[13..<(13 + expected.count)]) == expected
            return [response(to: query, flags: matches ? 0x8180 : 0x8183, addresses: matches ? [[1, 2, 3, 4]] : [])]
        }
        defer { task.cancel() }
        let answer = try await client(port: server.port).query("München.de", type: .a, server: "127.0.0.1")
        #expect(answer.records.map(\.value) == ["1.2.3.4"])
    }

    @Test func nameErrorAndEmptyAnswer() async throws {
        let server = try loopbackSocket(type: Sys.datagram, proto: Sys.udp)
        let task = serveUDP(server.fd) { query in
            // Only the first label: the random id in front of it can contain any byte.
            let missing = query[12..<14].elementsEqual([1, UInt8(ascii: "x")])
            return [response(to: query, flags: missing ? 0x8183 : 0x8180, addresses: [])]
        }
        defer { task.cancel() }
        await #expect(throws: NetworkToolError.hostNotFound("x.test")) {
            _ = try await client(port: server.port).query("x.test", type: .a, server: nil)
        }
        let empty = try await client(port: server.port).query("empty.test", type: .a, server: nil)
        #expect(empty.records.isEmpty)
    }

    @Test func serverFailureAndTimeout() async throws {
        let server = try loopbackSocket(type: Sys.datagram, proto: Sys.udp)
        let task = serveUDP(server.fd) { [response(to: $0, flags: 0x8182, addresses: [])] }
        await #expect(throws: NetworkToolError.serverRejected(2)) {
            _ = try await client(port: server.port).query("a.test", type: .a, server: nil)
        }
        task.cancel()
        _ = await task.value
        await #expect(throws: NetworkToolError.timedOut) {
            _ = try await client(port: server.port, timeout: 0.2, systemTimeout: 0.2).query("a.test", type: .a, server: nil)
        }
        withExtendedLifetime(server.fd) {}
    }

    @Test func questionMustMatch() throws {
        let query = try #require(DNSMessage.query(id: 7, name: "Example.com", type: .a))
        #expect(DNSClient.isAnswer(response(to: query), to: query))
        let other = try #require(DNSMessage.query(id: 7, name: "evil.com", type: .a))
        #expect(!DNSClient.isAnswer(response(to: other), to: query))
        #expect(!DNSClient.isAnswer(query, to: query))
        #expect(!DNSClient.isAnswer([0, 7], to: query))
    }
}
