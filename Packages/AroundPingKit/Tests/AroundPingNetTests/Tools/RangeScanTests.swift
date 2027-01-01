@testable import AroundPingCore
import Foundation
import Synchronization
import Testing
@testable import AroundPingNet

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif


private func range(_ text: String) throws -> AddressRange { try #require(AddressRange.parse(text)).get() }

private let noNetwork = LocalAccess(interfaces: { [] }, gateway: { nil }, send: { _ in 0 }, memory: AccessMemory())

private func connected(_ ip: String) -> LocalAccess {
    let interface = InterfaceAddress(name: "en0", isUp: true, isLoopback: false, isPointToPoint: false,
                                     ipv4: IPv4(ip), netmask: IPv4("255.255.255.0"))
    return LocalAccess(interfaces: { [interface] }, gateway: { nil }, send: { _ in 0 }, memory: AccessMemory())
}

private func steps(_ scanner: TCPPortScanner, _ range: AddressRange, _ ports: [UInt16]) async throws
    -> [RangePortScanProgress] {
    var result: [RangePortScanProgress] = []
    for try await step in scanner.scan(range: range, ports: ports, timeout: 1) { result.append(step) }
    return result
}

@Suite struct RangeScanTests {
    @Test func triesPortByPortAndReportsEachProbeOnce() async throws {
        let order = Mutex<[String]>([])
        let scanner = TCPPortScanner(access: connected("10.9.0.99")) { endpoint, _ in
            order.withLock { $0.append("\(endpoint.port)") }
            if endpoint.ipv4 == IPv4("10.0.0.2"), endpoint.port == 80 { return (.open(latency: 0.01), 0) }
            if endpoint.ipv4 == IPv4("10.0.0.2") { return (.refused(latency: 0.01), ECONNREFUSED) }
            return (.noAnswer, endpoint.ipv4 == IPv4("10.0.0.3") ? EHOSTUNREACH : 0)
        }
        let result = try await steps(scanner, try range("10.0.0.1-200"), [22, 80, 22])
        #expect(result.map(\.completed) == Array(1...400))
        #expect(result.allSatisfy { $0.total == 400 })
        #expect(result.filter(\.isOpen).map { "\($0.ip):\($0.port)" } == ["10.0.0.2:80"])
        #expect(result.filter(\.answered).count == 2)
        // The first port has been tried everywhere before the second is done anywhere near the start.
        #expect(order.withLock { $0.prefix(96).allSatisfy { $0 == "22" } })
    }

    @Test(arguments: [EHOSTUNREACH, ENETUNREACH])
    func noWayThereIsReported(code: Int32) async throws {
        let scanner = TCPPortScanner(access: noNetwork) { _, _ in (.noAnswer, code) }
        await #expect(throws: NetworkToolError.offline) {
            _ = try await steps(scanner, try range("10.0.0.1-5"), [22])
        }
    }

    @Test func unreachableNeighboursAreJustSilent() async throws {
        let scanner = TCPPortScanner(access: connected("10.0.0.99")) { _, _ in (.noAnswer, EHOSTDOWN) }
        #expect(try await steps(scanner, try range("10.0.0.1-5"), [22]).count == 5)
    }

    @Test func runningOutOfDescriptorsIsNotAResult() async throws {
        let scanner = TCPPortScanner(access: connected("10.9.0.99")) { _, _ in (.noAnswer, EMFILE) }
        await #expect(throws: NetworkToolError.system(code: EMFILE)) {
            _ = try await steps(scanner, try range("10.0.0.1-2"), [22])
        }
    }

    @Test func refusedProbesRunAgainOnceAccessIsGranted() async throws {
        let sent = Mutex(0)
        var access = connected("10.0.0.99")
        access.isDarwin = true
        access.pause = 0.01
        access.patience = 30
        // Refused while the prompt is open, allowed after a few tries.
        access.send = { _ in sent.withLock { $0 += 1; return $0 < 9 ? EHOSTUNREACH : 0 } }
        let open = Mutex(false)
        let scanner = TCPPortScanner(access: access) { _, _ in
            if sent.withLock({ $0 }) >= 9 { return (.refused(latency: 0.01), ECONNREFUSED) }
            open.withLock { $0 = true }
            return (.noAnswer, EHOSTUNREACH)
        }
        let result = try await steps(scanner, try range("10.0.0.1-5"), [22, 80])
        #expect(result.count == 10)
        #expect(result.allSatisfy { $0.answered })
    }

    @Test func rejectsTooManyProbesAndPortZero() async throws {
        let scanner = TCPPortScanner(access: noNetwork) { _, _ in (.noAnswer, 0) }
        let large = try range("10.0.0.0/22")
        await #expect(throws: NetworkToolError.invalidInput) { _ = try await steps(scanner, large, Array(1...65)) }
        await #expect(throws: NetworkToolError.invalidInput) { _ = try await steps(scanner, large, [0]) }
    }

    @Test func cancellationStopsTheScan() async throws {
        let started = Mutex(0)
        let scanner = TCPPortScanner(access: connected("10.9.0.99")) { _, _ in
            started.withLock { $0 += 1 }
            try? await Task.sleep(for: .seconds(60))
            return (.noAnswer, 0)
        }
        let all = try range("10.0.0.0/22")
        let task = Task { try await steps(scanner, all, [22]) }
        while started.withLock({ $0 }) == 0 { await Task.yield() }
        task.cancel()
        _ = await task.result
        #expect(started.withLock { $0 } <= 96)
    }

    @Test func findsARealOpenPort() async throws {
        let server = try tcpListener()
        let loopback = AddressRange(first: IPv4("127.0.0.1")!, last: IPv4("127.0.0.1")!)
        let result = try await steps(TCPPortScanner(), loopback, [server.port])
        #expect(result.map(\.isOpen) == [true])
        withExtendedLifetime(server.fd) {}
    }
}
