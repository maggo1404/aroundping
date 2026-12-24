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

/// System server and fallback are the same loopback server under two names.
private func client(port: UInt16, timeout: TimeInterval = 2) -> DNSClient {
    DNSClient(port: port, timeout: timeout, systemTimeout: 1, fallback: "localhost") { "127.0.0.1" }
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
        let answer = try await client(port: listener.port).query("example.com", type: .a, server: "127.0.0.1")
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
        for _ in 0..<200 where received.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
        lookup.cancel()
        await #expect(throws: CancellationError.self) { _ = try await lookup.value }
        #expect(await closed.value)
    }

    @Test(arguments: [true, false])
    func fallsBackWhenTheSystemServerIsSilentOrRefuses(silent: Bool) async throws {
        let server = try loopbackSocket(type: Sys.datagram, proto: Sys.udp)
        let queries = Counter()
        let task = serveUDP(server.fd) { query in
            if queries.next() == 1 { return silent ? [] : [response(to: query, flags: 0x8185, addresses: [])] }
            return [response(to: query)]
        }
        defer { task.cancel() }
        let answer = try await client(port: server.port).query("example.com", type: .a, server: nil)
        #expect(answer.server == "localhost")
        #expect(answer.records.count == 1)
        // The time spent on the first server is not part of the measured duration.
        #expect(answer.duration < 0.9)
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
            let missing = query.contains(UInt8(ascii: "x"))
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
            _ = try await client(port: server.port, timeout: 0.2).query("a.test", type: .a, server: nil)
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
