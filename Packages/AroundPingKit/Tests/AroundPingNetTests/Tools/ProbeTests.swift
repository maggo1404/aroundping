import AroundPingCore
import Foundation
import Testing
@testable import AroundPingNet

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

@Suite struct ProbeTests {
    @Test func tcpOpenAndRefused() async throws {
        let server = try tcpListener()
        let open = await TCPProbe.connect(ip: localhost, port: server.port, timeout: 2)
        guard case .open = open else { Issue.record("expected open, got \(open)"); return }

        // Bound but not listening: the port is ours and refuses.
        let closed = try loopbackSocket(type: Sys.stream, proto: Sys.tcp)
        let refused = await TCPProbe.connect(ip: localhost, port: closed.port, timeout: 2)
        guard case .refused = refused else { Issue.record("expected refused, got \(refused)"); return }
        withExtendedLifetime((server.fd, closed.fd)) {}
    }

    @Test func udpExchange() async throws {
        let server = try loopbackSocket(type: Sys.datagram, proto: Sys.udp)
        let task = serveUDP(server.fd) { [$0.reversed()] }
        defer { task.cancel() }
        let answer = await UDPProbe.exchange(ip: localhost, port: server.port, payload: [1, 2, 3], timeout: 2)
        #expect(answer == [3, 2, 1])
    }

    @Test func udpSilentServerTimesOut() async throws {
        let server = try loopbackSocket(type: Sys.datagram, proto: Sys.udp)
        let answer = await UDPProbe.exchange(ip: localhost, port: server.port, payload: [1], timeout: 0.1)
        #expect(answer == nil)
        withExtendedLifetime(server.fd) {}
    }

    @Test func cancellationEndsPendingHandshakes() async throws {
        // A listener that never accepts, with a full backlog, usually makes further handshakes hang
        // (SYN cookies can let them through, so their state before cancelling is not asserted).
        let server = try tcpListener(backlog: 0)
        let tasks = (0..<8).map { _ in
            Task { await TCPProbe.connect(ip: localhost, port: server.port, timeout: 30) }
        }
        try await Task.sleep(for: .milliseconds(200))
        let start = Deadline.now
        tasks.forEach { $0.cancel() }
        for task in tasks { _ = await task.value }
        #expect(Deadline.now.seconds(since: start) < 2)
        // The kernel drops a closed socket only once the poll thread has returned from waiting on it.
        try await Task.sleep(for: .milliseconds(100))
        #if os(Linux)
        #expect(socketsConnected(toPort: server.port, state: "02") == 0)
        #endif
        withExtendedLifetime(server.fd) {}
    }

    @Test func cancellationEndsUDPExchange() async throws {
        let server = try loopbackSocket(type: Sys.datagram, proto: Sys.udp)
        let port = server.port
        let task = Task { await UDPProbe.exchange(ip: localhost, port: port, payload: [1], timeout: 30) }
        try await Task.sleep(for: .milliseconds(100))
        let start = Deadline.now
        task.cancel()
        #expect(await task.value == nil)
        #expect(Deadline.now.seconds(since: start) < 2)
        withExtendedLifetime(server.fd) {}
    }

    @Test func limiterHandsOutSlotsAndHonoursCancellation() async {
        let limiter = Limiter(limit: 1)
        #expect(await limiter.acquire())
        let cancelled = Task { await limiter.acquire() }
        try? await Task.sleep(for: .milliseconds(20))
        cancelled.cancel()
        #expect(await cancelled.value == false)
        let next = Task { await limiter.acquire() }
        try? await Task.sleep(for: .milliseconds(20))
        limiter.release()
        #expect(await next.value)
    }
}

@Suite struct PortScannerTests {
    @Test func reportsEveryPortAndTheOpenOnes() async throws {
        let server = try tcpListener()
        var closed: [(fd: OwnedFD, port: UInt16)] = []
        for _ in 0..<30 { closed.append(try loopbackSocket(type: Sys.stream, proto: Sys.tcp)) }
        let ports = closed.map(\.port) + [server.port]
        var steps: [PortScanProgress] = []
        for try await step in TCPPortScanner().scan(host: "127.0.0.1", ports: ports, timeout: 2) {
            steps.append(step)
        }
        #expect(steps.map(\.completed) == Array(1...31))
        #expect(steps.allSatisfy { $0.total == 31 })
        #expect(steps.compactMap(\.openPort) == [server.port])
        #expect(steps.allSatisfy { $0.hostResponded })
        withExtendedLifetime((server.fd, closed.map(\.fd))) {}
    }

    @Test func refusedPortsCountAsAResponse() async throws {
        let closed = try loopbackSocket(type: Sys.stream, proto: Sys.tcp)
        var responded: [Bool] = []
        for try await step in TCPPortScanner().scan(host: "127.0.0.1", ports: [closed.port], timeout: 2) {
            #expect(step.openPort == nil)
            responded.append(step.hostResponded)
        }
        #expect(responded == [true])
        withExtendedLifetime(closed.fd) {}
    }

    @Test func cancellationStopsQuickly() async throws {
        let consumer = Task {
            var last = 0
            for try await step in TCPPortScanner().scan(host: "127.0.0.1", ports: Array(1...UInt16.max), timeout: 2) {
                last = step.completed
            }
            return last
        }
        try await Task.sleep(for: .milliseconds(50))
        let start = Deadline.now
        consumer.cancel()
        let completed = try await consumer.value
        #expect(Deadline.now.seconds(since: start) < 2)
        #expect(completed < Int(UInt16.max))
    }

    @Test func rejectsPortZero() async {
        await #expect(throws: NetworkToolError.invalidInput) {
            for try await _ in TCPPortScanner().scan(host: "127.0.0.1", ports: [0], timeout: 1) {}
        }
    }

    @Test func rejectsBadHost() async {
        await #expect(throws: NetworkToolError.invalidInput) {
            for try await _ in TCPPortScanner().scan(host: "a b", ports: [80], timeout: 1) {}
        }
    }
}
