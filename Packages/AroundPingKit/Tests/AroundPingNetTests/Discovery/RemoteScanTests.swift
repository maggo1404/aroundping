import AroundPingCore
import Foundation
import Synchronization
import Testing
@testable import AroundPingNet

private let range = Subnet(containing: IPv4("10.8.0.0")!, prefix: 24)
private let server = IPv4("10.8.0.10")!
private let printer = IPv4("10.8.0.20")!

private let fast = ScanTiming(promptPatience: 0.5, deniedPatience: 0.1, pingTimeout: 0.05, tcpTimeout: 0.05,
                              presenceBudget: 60, identificationBudget: 60, browseDuration: 0.1)

private func interface(_ name: String, _ ip: String, pointToPoint: Bool = false) -> InterfaceAddress {
    InterfaceAddress(name: name, isUp: true, isLoopback: false, isPointToPoint: pointToPoint, ipv4: IPv4(ip),
                     netmask: IPv4("255.255.255.0"))
}

private final class Log: Sendable {
    private let value = Mutex<[String]>([])
    var all: [String] { value.withLock { $0 } }
    func add(_ entry: String) { value.withLock { $0.append(entry) } }
    func count(_ prefix: String) -> Int { all.filter { $0.hasPrefix(prefix) }.count }
}

private struct Remote: Sendable {
    var interfaces = [interface("pdp_ip0", "10.8.0.99", pointToPoint: true)]
    var pings: [IPv4] = [server]
    var open: [IPv4: Set<UInt16>] = [server: [22], printer: [443]]
    var names: [IPv4: ReverseAnswer] = [server: .name("nas.office.example")]
    var otherNames: ReverseAnswer = .noName
    var resolved: String? = "10.8.0.1"
    var access: LocalAccess.Verdict = .reachable
    var log = Log()
    var timing = fast
    var lookupTime = Duration.zero
    var udpTime = Duration.zero

    func scanner() -> LANScanner {
        let fake = self
        return LANScanner(timing: fast, remoteTiming: fake.timing) {
            ScanProbes(
                sweep: { hosts, _ in
                    AsyncStream { continuation in
                        for ip in fake.pings where hosts.contains(ip) { continuation.yield((ip, 0.1)) }
                        continuation.finish()
                    }
                },
                tcp: { ip, port, _ in
                    fake.log.add("tcp \(ip) \(port)")
                    return fake.open[ip]?.contains(port) == true ? .open(latency: 0.1) : .noAnswer
                },
                udp: { ip, port, _, _ in
                    fake.log.add("udp \(ip) \(port)")
                    try? await Task.sleep(for: fake.udpTime)
                    return nil
                },
                get: { _, _, _, _ in nil },
                bonjour: {
                    fake.log.add("bonjour")
                    return BonjourHandle(permission: { .granted }, hits: AsyncStream { $0.finish() },
                                         finish: {}, cancel: {})
                },
                confirmAccess: { destination, _, _ in
                    fake.log.add("access \(destination)")
                    return fake.access
                },
                interfaces: { fake.interfaces },
                resolveServer: { name in
                    fake.log.add("resolve \(name)")
                    return fake.resolved
                },
                reverse: { ip, server, _ in
                    fake.log.add("reverse \(server ?? "system") \(ip)")
                    try? await Task.sleep(for: fake.lookupTime)
                    return fake.names[ip] ?? fake.otherNames
                })
        }
    }

    func scan(_ subnet: Subnet = range, dnsServer: String? = nil, options: ScanOptions = ScanOptions())
        async throws -> (devices: [IPv4: DeviceObservation], progress: [Double], silent: Int, denied: Int) {
        var devices: [IPv4: DeviceObservation] = [:]
        var progress: [Double] = []
        var silent = 0
        var denied = 0
        for try await event in scanner().scanRemote(subnet, dnsServer: dnsServer, options: options) {
            switch event {
            case .observed(let observation): devices[observation.ip] = observation
            case .progress(let value): progress.append(value)
            case .dnsServerSilent: silent += 1
            case .dnsServerDenied: denied += 1
            }
        }
        return (devices, progress, silent, denied)
    }
}

@Suite struct RemoteScanTests {
    @Test func scansWithoutAnythingThatNeedsTheSameLink() async throws {
        let fake = Remote()
        let result = try await fake.scan()

        #expect(Set(result.devices.keys) == [server, printer])
        #expect(result.devices[server]?.reverseDNSName == "nas.office.example")
        #expect(result.devices[server]?.openPorts == [22])
        #expect(!result.devices.values.contains { $0.isSelf || $0.isGateway })
        #expect(result.silent == 0)
        #expect(result.progress == result.progress.sorted())
        #expect(result.progress.last == 1)
        #expect(fake.log.count("bonjour") == 0)
        #expect(fake.log.count("access") == 0)
        #expect(fake.log.count("resolve") == 0)
        #expect(!fake.log.all.contains { $0.hasPrefix("udp") && $0.hasSuffix(" 5353") })
        #expect(fake.log.count("udp \(server) 137") == 1)
        #expect(fake.log.count("reverse system \(server)") == 1)
    }

    @Test func nobodyThereEndsWithoutDevices() async throws {
        var fake = Remote()
        fake.pings = []
        fake.open = [:]
        let result = try await fake.scan(dnsServer: "dns.office.example")
        #expect(result.devices.isEmpty)
        #expect(result.silent == 0)
        #expect(result.progress.last == 1)
        #expect(fake.log.count("tcp ") == 254 * LANScanner.remotePresencePorts.count)
    }

    @Test func asksTheEnteredServerResolvedOnce() async throws {
        let fake = Remote()
        _ = try await fake.scan(dnsServer: " dns.office.example ")
        #expect(fake.log.count("resolve") == 1)
        #expect(fake.log.count("resolve dns.office.example") == 1)
        #expect(fake.log.count("reverse 10.8.0.1 ") == 2)
    }

    @Test(arguments: [ReverseAnswer.silent, .noName])
    func reportsOnlyAServerThatNeverReplies(answer: ReverseAnswer) async throws {
        var fake = Remote()
        fake.names = [:]
        fake.otherNames = answer
        #expect(try await fake.scan(dnsServer: "10.8.0.1").silent == (answer == .silent ? 1 : 0))
        // Without an entered server there is nothing to report.
        #expect(try await fake.scan().silent == 0)
    }

    @Test func reportsADeniedServerOnceAndGoesOn() async throws {
        var fake = Remote()
        fake.names = [server: .denied]
        fake.otherNames = .denied
        let result = try await fake.scan(dnsServer: "192.168.1.1")
        #expect(result.denied == 1)
        #expect(result.silent == 0)
        #expect(Set(result.devices.keys) == [server, printer])
        #expect(result.devices[printer]?.openPorts == [443])
        #expect(ScanProbes.reverseAnswer(for: NetworkToolError.localNetworkDenied) == .denied)
        #expect(ScanProbes.reverseAnswer(for: NetworkToolError.timedOut) == .silent)
        #expect(ScanProbes.reverseAnswer(for: NetworkToolError.hostNotFound("x")) == .noName)
    }

    @Test func skippedLookupsDoNotMakeAServerSilent() async throws {
        var fake = Remote()
        fake.names = [:]
        fake.otherNames = .skipped
        #expect(try await fake.scan(dnsServer: "10.8.0.1").silent == 0)
    }

    /// 1022 hosts whose NetBIOS and SSDP questions all time out must not use up the time for the DNS names.
    @Test func everyHostOfALargeRangeGetsItsNameFirst() async throws {
        let subnet = Subnet(containing: range.network, prefix: 22)
        var fake = Remote()
        fake.pings = (1...1022).map { IPv4(rawValue: subnet.network.rawValue + $0) }
        fake.open = [:]
        fake.names = [:]
        fake.otherNames = .name("host.office.example")
        fake.lookupTime = .milliseconds(20)
        fake.udpTime = .milliseconds(180)
        var timing = fast
        timing.identificationBudget = 6
        timing.identificationPerHost = 0
        fake.timing = timing
        let result = try await fake.scan(subnet, dnsServer: "10.8.0.1", options: ScanOptions(ports: []))
        #expect(result.devices.values.filter { $0.reverseDNSName != nil }.count == 1022)
    }

    @Test func aLargeRangeGetsItsFirstPortsBeforeTheSlowQuestions() async throws {
        let subnet = Subnet(containing: range.network, prefix: 22)
        var fake = Remote()
        fake.pings = (1...1022).map { IPv4(rawValue: subnet.network.rawValue + $0) }
        fake.open = [:]
        fake.udpTime = .milliseconds(180)
        var timing = fast
        timing.identificationBudget = 6
        timing.identificationPerHost = 0
        fake.timing = timing
        let result = try await fake.scan(subnet, options: ScanOptions(ports: [80, 22]))
        #expect(result.devices.values.filter { $0.probedPorts.isSuperset(of: [80, 22]) }.count == 1022)
        #expect(fake.log.count("tcp ") == 2 * 1022)
    }

    /// The first lookups can wait behind the local network prompt for longer than the identification budget.
    @Test func aWaitForTheServerDoesNotCostThePortProbes() async throws {
        var fake = Remote()
        fake.pings = (1...6).map { IPv4(rawValue: range.network.rawValue + $0) }
        fake.open = [:]
        fake.lookupTime = .seconds(4)
        var timing = fast
        timing.identificationBudget = 3
        timing.identificationPerHost = 0
        fake.timing = timing
        let result = try await fake.scan(dnsServer: "10.8.0.1", options: ScanOptions(ports: [22]))
        #expect(result.devices.values.filter { $0.probedPorts.contains(22) }.count == 6)
    }

    @Test func theDNSPassHasItsOwnLimit() async throws {
        var fake = Remote()
        fake.pings = (1...200).map { IPv4(rawValue: range.network.rawValue + $0) }
        fake.open = [:]
        fake.names = [:]
        fake.otherNames = .name("host.office.example")
        fake.lookupTime = .milliseconds(100)
        var timing = fast
        timing.dnsPassBudget = 0.15
        fake.timing = timing
        let result = try await fake.scan(options: ScanOptions(ports: [22]))
        #expect(result.devices.values.filter { $0.reverseDNSName != nil }.count < 200)
        #expect(result.devices.values.filter { $0.probedPorts.contains(22) }.count == 200)
    }

    @Test func leavesADeadServerAlone() async throws {
        var fake = Remote()
        fake.pings = (1...200).map { IPv4(rawValue: range.network.rawValue + $0) }
        fake.open = [:]
        fake.names = [:]
        fake.otherNames = .silent
        #expect(try await fake.scan(dnsServer: "10.8.0.1").silent == 1)
        // The lookups already under way, at most one per host worked on at once.
        #expect(fake.log.count("reverse") <= 32)
    }

    @Test func reportsAnUnresolvableServerWithoutAskingAnother() async throws {
        var fake = Remote()
        fake.resolved = nil
        let result = try await fake.scan(dnsServer: "no.such.host.invalid")
        #expect(result.silent == 1)
        #expect(fake.log.count("reverse") == 0)
    }

    @Test func marksOnlyAnAddressThatIsReallyInTheRange() async throws {
        var fake = Remote()
        fake.interfaces.append(interface("utun3", "10.8.0.7", pointToPoint: true))
        let result = try await fake.scan()
        let own = IPv4("10.8.0.7")!
        #expect(result.devices.values.filter(\.isSelf).map(\.ip) == [own])
        #expect(fake.log.count("tcp \(own) ") == 0)
    }

    @Test func checksThePermissionOnlyForAConnectedNetwork() async throws {
        var fake = Remote()
        fake.access = .denied
        #expect(try await fake.scan().devices.count == 2)

        fake.interfaces = [interface("en0", "10.8.0.99")]
        await #expect(throws: NetworkToolError.localNetworkDenied) { _ = try await fake.scan() }
        #expect(fake.log.count("access") == 1)
    }

    @Test func offlineAndPublicRangesAreRefused() async throws {
        var fake = Remote()
        await #expect(throws: NetworkToolError.invalidInput) {
            _ = try await fake.scan(Subnet(containing: IPv4("8.8.8.0")!, prefix: 24))
        }
        fake.interfaces = []
        await #expect(throws: NetworkToolError.offline) { _ = try await fake.scan() }
        #expect(fake.log.count("tcp") == 0)
    }

    @Test func cancellationEndsTheScan() async throws {
        var fake = Remote()
        fake.pings = []
        fake.open = [:]
        let log = fake.log
        let task = Task { [fake] in try await fake.scan(Subnet(containing: range.network, prefix: 22)) }
        while log.count("tcp") == 0 { await Task.yield() }
        task.cancel()
        _ = await task.result
        #expect(log.count("tcp") < 1022 * LANScanner.remotePresencePorts.count)
    }
}

@Suite struct ReverseLookupTests {
    private let address = IPv4("192.168.7.9")!

    private func answer(flags: UInt16, name: String?) async throws -> ReverseAnswer {
        let socket = try loopbackSocket(type: Sys.datagram, proto: Sys.udp)
        let task = serveUDP(socket.fd) { query in
            var bytes = [query[0], query[1], UInt8(flags >> 8), UInt8(flags & 0xFF), 0, 1, 0, name == nil ? 0 : 1, 0, 0, 0, 0]
            bytes += query[12...]
            if let name {
                var target: [UInt8] = []
                for label in name.split(separator: ".") { target += [UInt8(label.utf8.count)] + Array(label.utf8) }
                target.append(0)
                bytes += [0xC0, 12, 0, 12, 0, 1, 0, 0, 0, 60, 0, UInt8(target.count)] + target
            }
            return [bytes]
        }
        defer { task.cancel() }
        return await ScanProbes.liveReverse(address, server: "127.0.0.1", port: socket.port, timeout: 30)
    }

    @Test func readsTheNameAndTellsADenialFromSilence() async throws {
        #expect(try await answer(flags: 0x8180, name: "nas.office.example") == .name("nas.office.example"))
        #expect(try await answer(flags: 0x8183, name: nil) == .noName)
        #expect(try await answer(flags: 0x8185, name: nil) == .noName)
        let mute = try loopbackSocket(type: Sys.datagram, proto: Sys.udp)
        #expect(await ScanProbes.liveReverse(address, server: "127.0.0.1", port: mute.port, timeout: 0.2) == .silent)
    }
}

@Suite struct ReverseResolverTests {
    /// Like a resolver that answers for every other address and blocks on the rest.
    private func names(limit: Int) async -> (found: Int, abandoned: Int, after: Int) {
        let release = DispatchSemaphore(value: 0)
        let resolver = ReverseResolver(limit: limit) { endpoint in
            guard let ip = endpoint.ipv4, ip.rawValue % 2 == 0 else {
                _ = release.wait(timeout: .now() + 60)
                return nil
            }
            return "host"
        }
        let found = Mutex(0)
        await discoveryForEach((1...254).map { IPv4(rawValue: 0x0A00_0000 + $0) }, width: 24) { ip in
            if await resolver.name(of: Endpoint(ip: ip, port: 0), timeout: 0.5) == .name("host") {
                found.withLock { $0 += 1 }
            }
        }
        let abandoned = resolver.abandonedCalls
        for _ in 0..<abandoned { release.signal() }
        let end = ContinuousClock.now + .seconds(30)
        while resolver.abandonedCalls > 0, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(10)) }
        return (found.withLock { $0 }, abandoned, resolver.abandonedCalls)
    }

    @Test func blockedLookupsCostTheOthersNothing() async {
        let result = await names(limit: 128)
        #expect(result.found == 127)
        #expect(result.abandoned == 127)
        #expect(result.after == 0)
    }

    @Test func stopsAskingWhenTooManyCallsAreBlocked() async {
        let result = await names(limit: 16)
        // Those under way when the limit was reached still come on top.
        #expect(result.abandoned >= 16 && result.abandoned <= 40)
        #expect(result.after == 0)
        print("limit 16 found \(result.found)")
    }
}

@Suite struct DescriptorLimitTests {
    @Test func raisesTowards1024WithinTheHardLimitAndNeverLowers() {
        #expect(DescriptorLimit.target(soft: 256, hard: 10_000) == 1024)
        #expect(DescriptorLimit.target(soft: 256, hard: 512) == 512)
        #expect(DescriptorLimit.target(soft: 4096, hard: 10_000) == 4096)
        DescriptorLimit.raise
    }
}
