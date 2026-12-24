import AroundPingCore
import Foundation
import Testing
@testable import AroundPingNet

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

private let target = IPv4(rawValue: 0xC0A8_0132) // 192.168.1.50
private let router = IPv4(rawValue: 0xC0A8_0101)

@Suite struct LocalAccessTests {
    @Test func aRefusedTargetWithAWorkingRouterIsJustDead() async throws {
        let sent = Counter()
        // A wrong verdict would sit out this patience.
        let check = access(patience: 60) { ip in
            sent.next()
            #expect(ip != target && ip != IPv4(rawValue: 0xC0A8_0117))
            return ip == router ? 0 : EHOSTUNREACH
        }
        let start = Deadline.now
        #expect(try await check.confirm(EHOSTUNREACH, destination: target) == .reachable)
        #expect(Deadline.now.seconds(since: start) < 20)
        #expect(sent.value == 1)
    }

    @Test func everythingRejectedMeansDeniedAfterWaiting() async throws {
        let check = access { _ in EHOSTUNREACH }
        let start = Deadline.now
        #expect(try await check.confirm(EPERM, destination: target) == .denied)
        #expect(Deadline.now.seconds(since: start) >= 0.2)
    }

    @Test func rejectedThenAllowedContinues() async throws {
        let sent = Counter()
        let check = access(patience: 5) { _ in sent.next() < 9 ? EHOSTUNREACH : 0 }
        #expect(try await check.confirm(EHOSTUNREACH, destination: target) == .granted)
    }

    @Test func waitingIsCancellable() async throws {
        let check = access(patience: 30) { _ in EHOSTUNREACH }
        let task = Task { try await check.confirm(EHOSTUNREACH, destination: target) }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func nothingToCompareWithNeverMeansDenied() async throws {
        var check = access { _ in EHOSTUNREACH }
        check.interfaces = {
            var interface = homeNetwork()[0]
            interface.netmask = IPv4("255.255.255.252")
            interface.ipv4 = IPv4("192.168.1.49")
            return [interface]
        }
        check.gateway = { nil }
        #expect(try await check.confirm(EHOSTUNREACH, destination: target) == .reachable)
    }

    @Test func offlineIsNamedAsSuch() {
        var check = access()
        #expect(check.failure(ENETDOWN) == .system(code: ENETDOWN))
        check.interfaces = { [] }
        #expect(check.failure(ENETDOWN) == .offline)
    }
}

private func scan(
    _ host: String, access check: LocalAccess, attempt: @escaping TCPPortScanner.Attempt
) async throws -> [PortScanProgress] {
    var steps: [PortScanProgress] = []
    let scanner = TCPPortScanner(access: check, attempt: attempt)
    for try await step in scanner.scan(host: host, ports: [22, 80, 443], timeout: 1) { steps.append(step) }
    return steps
}

@Suite struct ScanFailureTests {
    @Test func silentHostNeverCountsAsAResponse() async throws {
        let steps = try await scan("192.168.1.50", access: access()) { _, _ in (.noAnswer, 0) }
        #expect(steps.map(\.hostResponded) == [false, false, false])
    }

    @Test(arguments: [EHOSTUNREACH, EHOSTDOWN])
    func aDeadNeighbourEndsNormally(code: Int32) async throws {
        let steps = try await scan("192.168.1.50", access: access()) { _, _ in (.noAnswer, code) }
        #expect(steps.count == 3)
        #expect(steps.allSatisfy { !$0.hostResponded })
    }

    @Test(arguments: [ENETUNREACH, ENETDOWN, EADDRNOTAVAIL, EHOSTUNREACH])
    func localFailuresAreNotAResult(code: Int32) async {
        await #expect(throws: NetworkToolError.system(code: code)) {
            _ = try await scan("203.0.113.9", access: access()) { _, _ in (.noAnswer, code) }
        }
    }

    @Test func noConnectionIsOffline() async {
        var check = access()
        check.interfaces = { [] }
        await #expect(throws: NetworkToolError.offline) {
            _ = try await scan("203.0.113.9", access: check) { _, _ in (.noAnswer, ENETUNREACH) }
        }
    }

    @Test func refusedPermissionIsReported() async {
        await #expect(throws: NetworkToolError.localNetworkDenied) {
            _ = try await scan("192.168.1.50", access: access { _ in EHOSTUNREACH }) { _, _ in (.noAnswer, EHOSTUNREACH) }
        }
    }

    @Test func grantedPermissionRepeatsTheRefusedProbes() async throws {
        let sent = Counter()
        let attempts = Counter()
        let check = access(patience: 5) { _ in sent.next() < 5 ? EHOSTUNREACH : 0 }
        let steps = try await scan("192.168.1.50", access: check) { _, _ in
            attempts.next() <= 3 ? (.noAnswer, EHOSTUNREACH) : (.open(latency: 0.01), 0)
        }
        #expect(steps.map(\.completed) == [1, 2, 3])
        #expect(Set(steps.compactMap(\.openPort)) == [22, 80, 443])
    }
}

/// Fails to send, or dies while receiving.
private struct BrokenTransport: ICMPTransport {
    let identifier: UInt16 = 1
    var sendError: Int32 = 0
    var failure: Int32?
    func send(sequence: UInt16, to destination: Endpoint, ttl: Int?) -> Int32 { sendError }
    func receive(until deadline: Deadline) async -> (message: ICMPPacket.Message, source: Endpoint)? { nil }
}

@Suite struct ICMPFailureTests {
    @Test(arguments: [true, false])
    func aDeadSocketIsReplacedOnce(failsOnSend: Bool) async {
        let made = Counter()
        let pinger = ICMPPinger(access: access()) { _ in
            made.next()
            return failsOnSend ? BrokenTransport(sendError: EBADF) : BrokenTransport(failure: EBADF)
        }
        await #expect(throws: NetworkToolError.system(code: EBADF)) {
            for try await _ in pinger.ping(host: "192.168.1.50", count: nil, interval: 0.05, timeout: 0.05) {}
        }
        #expect(made.value == 2)
    }

    @Test func pingReportsADeniedPermission() async {
        let pinger = ICMPPinger(access: access { _ in EHOSTUNREACH }) { _ in BrokenTransport(sendError: EHOSTUNREACH) }
        await #expect(throws: NetworkToolError.localNetworkDenied) {
            for try await _ in pinger.ping(host: "192.168.1.50", count: 1, interval: 0.05, timeout: 0.05) {}
        }
    }

    @Test func pingOfADeadNeighbourIsUnreachable() async throws {
        let pinger = ICMPPinger(access: access()) { _ in BrokenTransport(sendError: EHOSTUNREACH) }
        var outcomes: [PingReply.Outcome] = []
        for try await reply in pinger.ping(host: "192.168.1.50", count: 2, interval: 0.05, timeout: 0.05) {
            outcomes.append(reply.outcome)
        }
        #expect(outcomes == [.unreachable, .unreachable])
    }

    @Test func traceEndsWhenNothingCanBeSent() async throws {
        func tracer(_ code: Int32) -> ICMPTracer {
            ICMPTracer(probeTimeout: 0.05, access: access(),
                       makeTransport: { _ in BrokenTransport(sendError: code) }, reverseName: { _ in nil })
        }
        await #expect(throws: NetworkToolError.system(code: ENETUNREACH)) {
            for try await _ in tracer(ENETUNREACH).trace(host: "203.0.113.9", maximumHops: 30) {}
        }
        var hops: [TracerouteHop] = []
        for try await hop in tracer(EHOSTDOWN).trace(host: "192.168.1.50", maximumHops: 30) { hops.append(hop) }
        #expect(hops.map(\.address) == [nil])
    }
}

@Suite struct ResolverTests {
    @Test(arguments: ["192.168.1", "1234", "10.1", "0x7f.1", "1.2.3.4.5", "256.1.1.1"])
    func shorthandNumbersAreRejected(host: String) async {
        await #expect(throws: NetworkToolError.invalidInput) { _ = try await Resolver.resolve(host) }
    }

    @Test func namesWithDigitsAreNames() {
        #expect(!Resolver.isShorthandNumeric("host1"))
        #expect(!Resolver.isShorthandNumeric("1.example.com"))
        #expect(!Resolver.isShorthandNumeric("192.168.1.1"))
    }

    @Test func mappingsBeforePunycode() throws {
        #expect(try IDNA.ascii("日本語。jp") == "xn--wgv71a119e.jp")
        #expect(try IDNA.ascii("ＥＸＡＭＰＬＥ.com") == "example.com")
        #expect(try IDNA.ascii("exam\u{AD}ple.com") == "example.com")
        #expect(try IDNA.ascii("\u{212A}elvin.example") == "kelvin.example")
        #expect(try Resolver.hostName("ＥＸＡＭＰＬＥ.com") == "example.com")
        #expect(throws: NetworkToolError.invalidInput) { try Resolver.hostName("１２３４") }
    }

    @Test func aRefusalIsRememberedUntilAccessIsProven() async throws {
        let check = access { _ in EHOSTUNREACH }
        var patient = check
        patient.patience = 60
        patient.deniedPatience = 0.1
        #expect(try await check.confirm(EHOSTUNREACH, destination: target) == .denied)
        let start = Deadline.now
        #expect(try await patient.confirm(EHOSTUNREACH, destination: target) == .denied)
        #expect(Deadline.now.seconds(since: start) < 30)
        patient.recordAnswer(from: IPv4("8.8.8.8"))
        #expect(patient.memory.wasDenied)
        patient.recordAnswer(from: router)
        #expect(!patient.memory.wasDenied)
    }

    @Test func punycode() throws {
        #expect(try IDNA.ascii("bücher.example") == "xn--bcher-kva.example")
        #expect(try IDNA.ascii("MÜNCHEN.de") == "xn--mnchen-3ya.de")
        #expect(try IDNA.ascii("例え.jp") == "xn--r8jz45g.jp")
        #expect(try IDNA.ascii("faß.de") == "xn--fa-hia.de")
        #expect(try IDNA.ascii("Küche.local") == "Küche.local")
        #expect(try IDNA.ascii("plain.example") == "plain.example")
        // Decomposed input must encode like the precomposed form.
        #expect(try IDNA.ascii("bu\u{308}cher.de") == "xn--bcher-kva.de")
    }

    @Test func routableAddressesComeFirst() throws {
        let four = Endpoint(ip: target, port: 0)
        let six = try #require(try Resolver.lookupLiteral("::1"))
        #expect(Resolver.order([six, four]) { _ in true } == [four, six])
        #expect(Resolver.order([four, six]) { $0.isIPv6 } == [six, four])
        #expect(Resolver.order([six, four]) { _ in false } == [four, six])
    }
}

extension Resolver {
    fileprivate static func lookupLiteral(_ text: String) throws -> Endpoint? {
        var address = sockaddr_in6()
        #if canImport(Darwin)
        address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        #endif
        address.sin6_family = sa_family_t(AF_INET6)
        guard inet_pton(AF_INET6, text, &address.sin6_addr) == 1 else { return nil }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Endpoint(address: $0, length: socklen_t(MemoryLayout<sockaddr_in6>.size))
            }
        }
    }
}
