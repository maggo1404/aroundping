import AroundPingCore
import Foundation
import Synchronization
import Testing
@testable import AroundPingNet
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

private let own = IPv4("192.168.1.10")!
private let gateway = IPv4("192.168.1.1")!
private let pc = IPv4("192.168.1.20")!
private let quiet = IPv4("192.168.1.30")!
private let speaker = IPv4("192.168.1.40")!
private let network = NetworkInfo(interface: "en0", kind: .wifi, localIP: own,
                                  subnet: Subnet(containing: own, prefix: 24), gateway: gateway)

private let fast = ScanTiming(promptPatience: 0.5, deniedPatience: 0.1, pingTimeout: 0.05,
                              tcpTimeout: 0.05, presenceBudget: 60, identificationBudget: 60, browseDuration: 0.1)

/// A PTR answer to the given query.
private func pointerResponse(to query: [UInt8], name: String) -> [UInt8] {
    var bytes = query
    bytes[2] = 0x84
    bytes[7] = 1
    var target: [UInt8] = []
    for label in name.split(separator: ".") {
        target.append(UInt8(label.utf8.count))
        target += Array(label.utf8)
    }
    target.append(0)
    let header: [UInt8] = [0xC0, 12, 0, 12, 0, 1, 0, 0, 0, 60, 0, UInt8(target.count)]
    return bytes + header + target
}

private struct FakeNetwork: Sendable {
    var pings: [IPv4] = []
    var open: [IPv4: Set<UInt16>] = [:]
    var refusing: Set<IPv4> = []
    var bonjour: [BonjourHit] = []
    var permission: @Sendable () -> LocalNetworkPermission = { .granted }
    var access: @Sendable () -> LocalAccess.Verdict = { .reachable }
    var delay: Duration = .zero
    /// Ports whose probe cannot be carried out.
    var failing: Set<UInt16> = []
    var onProbe: @Sendable () -> Void = {}

    func probes(requests: Requests = Requests()) -> ScanProbes {
        let fake = self
        return ScanProbes(
            sweep: { hosts, _ in
                AsyncStream { continuation in
                    for ip in fake.pings where hosts.contains(ip) { continuation.yield((ip, 0.002)) }
                    continuation.finish()
                }
            },
            tcp: { ip, port, _ in
                fake.onProbe()
                try? await Task.sleep(for: fake.delay)
                if fake.failing.contains(port) { return nil }
                if fake.open[ip]?.contains(port) == true { return .open(latency: 0.003) }
                return fake.refusing.contains(ip) ? .refused(latency: 0.004) : .noAnswer
            },
            udp: { ip, port, payload, _ in
                switch (ip, port) {
                case (gateway, 53): pointerResponse(to: payload, name: "host.fritz.box")
                case (pc, 5353): pointerResponse(to: payload, name: "pc.local")
                case (pc, 137): netBIOSResponse(names: [("GAMER", 0x00, 0x0400)], mac: [2, 0, 0, 0, 0, 1])
                case (speaker, 1900):
                    Array("HTTP/1.1 200 OK\r\nLOCATION: http://192.168.1.40:1400/d.xml\r\n\r\n".utf8)
                // A device pointing somewhere else must not be followed.
                case (pc, 1900): Array("HTTP/1.1 200 OK\r\nLOCATION: http://192.168.1.99/d.xml\r\n\r\n".utf8)
                default: nil
                }
            },
            get: { url, ip, _, _ in
                requests.add(url)
                if url.path == "/d.xml" {
                    let xml = "<root><device><friendlyName>Play</friendlyName></device></root>"
                    return LocalHTTPResponse(status: 200, body: Data(xml.utf8))
                }
                return LocalHTTPResponse(status: 200, server: "nginx",
                                         body: Data("<title>Admin</title>".utf8))
            },
            bonjour: {
                let hits = AsyncStream<BonjourHit> { continuation in
                    for hit in fake.bonjour { continuation.yield(hit) }
                    continuation.finish()
                }
                requests.browse()
                return BonjourHandle(permission: fake.permission, hits: hits, finish: {}, cancel: {})
            },
            confirmAccess: { _, _, _ in fake.access() })
    }
}

private final class Requests: Sendable {
    private let value = Mutex<[URL]>([])
    var all: [URL] { value.withLock { $0 } }
    func add(_ url: URL) { value.withLock { $0.append(url) } }
    private let browseCount = Mutex(0)
    var browses: Int { browseCount.withLock { $0 } }
    func browse() { browseCount.withLock { $0 += 1 } }
}

private struct Result {
    var progress: [Double] = []
    var observations: [IPv4: DeviceObservation] = [:]
    var events: [ScanEvent] = []
}

private func collect(_ scanner: LANScanner, _ options: ScanOptions = ScanOptions()) async throws -> Result {
    var result = Result()
    for try await event in scanner.scan(network, options: options) {
        result.events.append(event)
        switch event {
        case .progress(let value): result.progress.append(value)
        case .observed(let observation): result.observations[observation.ip] = observation
        case .dnsServerSilent, .dnsServerDenied: break
        }
    }
    return result
}

@Suite struct DiscoveryScannerTests {
    private var home: FakeNetwork {
        var fake = FakeNetwork()
        fake.pings = [gateway, pc]
        fake.open = [gateway: [80, 53], pc: [445, 9100], speaker: [443]]
        fake.refusing = [quiet]
        fake.bonjour = [
            BonjourHit(ip: speaker, service: DiscoveredService(type: "_raop._tcp", name: "A1B2C3D4E5F6@Box", port: 7000)),
            BonjourHit(ip: IPv4("192.168.1.50")!, service: DiscoveredService(type: "_hap._udp", name: "Bulb")),
            BonjourHit(ip: IPv4("10.9.9.9")!, service: DiscoveredService(type: "_http._tcp", name: "Elsewhere")),
        ]
        return fake
    }

    @Test func collectsEvidence() async throws {
        let requests = Requests()
        let fake = home
        let result = try await collect(LANScanner(timing: fast) { fake.probes(requests: requests) })
        let seen = result.observations

        #expect(Set(seen.keys.map(\.description)) == ["192.168.1.1", "192.168.1.10", "192.168.1.20",
                                                      "192.168.1.30", "192.168.1.40", "192.168.1.50"])
        #expect(seen[own]?.isSelf == true)
        #expect(seen[gateway]?.isGateway == true)
        #expect(seen[gateway]?.httpTitle == "Admin")
        #expect(seen[gateway]?.httpServer == "nginx")
        #expect(seen[pc]?.netbiosName == "GAMER")
        #expect(seen[pc]?.mac == MACAddress("02:00:00:00:00:01"))
        #expect(seen[pc]?.mdnsName == "pc.local")
        #expect(seen[pc]?.reverseDNSName == "host.fritz.box")
        #expect(seen[pc]?.openPorts == [445, 9100])
        #expect(seen[pc]?.upnp == nil)
        #expect(seen[quiet]?.latency == 0.004)
        #expect(seen[speaker]?.upnp?.friendlyName == "Play")
        #expect(seen[speaker]?.mac == MACAddress("A1:B2:C3:D4:E5:F6"))
        #expect(seen[speaker]?.services.count == 1)
        #expect(!requests.all.contains { $0.host == "192.168.1.99" || $0.port == 9100 })

        #expect(result.progress == result.progress.sorted())
        #expect(result.progress.last == 1)
        // The phone comes first, before anything was probed.
        let first = result.events.compactMap { if case .observed(let o) = $0 { o.ip } else { nil } }.first
        #expect(first == own)
    }

    @Test func recordsWhichPortsWereProbed() async throws {
        var fake = home
        fake.failing = [22]
        fake.open[quiet] = [7000]
        fake.refusing = []
        let result = try await collect(LANScanner(timing: fast) { [fake] in fake.probes() })
        let everything = Set(PortCatalog.quick).union(LANScanner.presencePorts)

        // Alive and completely probed: open ports and timeouts count, failed probes do not.
        #expect(result.observations[quiet]?.probedPorts == everything.subtracting([22]))
        #expect(result.observations[quiet]?.openPorts == [7000])
        // Answered ping, so only the identification ports were tried.
        #expect(result.observations[pc]?.probedPorts == Set(PortCatalog.quick).subtracting([22]))
        #expect(result.observations[own]?.probedPorts == [])
        // Timeouts alone never make an address appear.
        #expect(result.observations.count == 6)
    }

    @Test func probedPortsExcludeWhatWasNeverTried() async throws {
        let presence = try await collect(LANScanner(timing: fast) { [home] in home.probes() }, .presenceOnly)
        #expect(presence.observations[pc]?.probedPorts == [])
        // Alive at the first port that answered; later ports are skipped and must not be listed.
        #expect(presence.observations[speaker]?.probedPorts.contains(443) == true)
        #expect(presence.observations[speaker]?.probedPorts.contains(8080) == false)

        var noTime = fast
        noTime.presenceBudget = 0
        noTime.identificationBudget = 0
        noTime.identificationPerHost = 0
        let late = try await collect(LANScanner(timing: noTime) { [home] in home.probes() })
        #expect(late.observations.values.allSatisfy { $0.probedPorts.isEmpty })
    }

    @Test func presenceOnlyAsksNothingElse() async throws {
        let requests = Requests()
        let fake = home
        let result = try await collect(LANScanner(timing: fast) { fake.probes(requests: requests) }, .presenceOnly)
        #expect(requests.all.isEmpty)
        #expect(result.observations[pc]?.netbiosName == nil)
        #expect(result.observations[speaker] != nil)
        #expect(result.progress.last == 1)
    }

    @Test func emptyNetworkIsNoDenial() async throws {
        let fake = FakeNetwork()
        let result = try await collect(LANScanner(timing: fast) {
            var probes = fake.probes()
            probes.udp = { _, _, _, _ in nil }
            return probes
        })
        #expect(Set(result.observations.keys) == [own])
    }

    @Test(arguments: [ScanOptions(), .presenceOnly])
    func silentGatewayIsNotReportedOnline(options: ScanOptions) async throws {
        var fake = home
        fake.pings = [pc]
        fake.open[gateway] = nil
        let probes = fake
        let scanner = LANScanner(timing: fast) {
            var quietRouter = probes.probes()
            let udp = quietRouter.udp
            quietRouter.udp = { ip, port, payload, timeout in
                ip == gateway ? nil : await udp(ip, port, payload, timeout)
            }
            return quietRouter
        }
        let result = try await collect(scanner, options)
        #expect(result.observations[gateway] == nil)
        #expect(result.observations[pc] != nil)
        #expect(result.progress.last == 1)
    }

    @Test func gatewayAppearsOnAnyEvidence() async throws {
        // Ping only.
        var fake = FakeNetwork()
        fake.pings = [gateway]
        let pinged = try await collect(LANScanner(timing: fast) { [fake] in fake.probes() }, .presenceOnly)
        #expect(pinged.observations[gateway]?.isGateway == true)

        // TCP DNS only, also without identification.
        var dnsOnly = FakeNetwork()
        dnsOnly.open = [gateway: [53]]
        let tcp = try await collect(LANScanner(timing: fast) { [dnsOnly] in dnsOnly.probes() }, .presenceOnly)
        #expect(tcp.observations[gateway]?.openPorts == [53])

        // A UDP answer only.
        let silent = FakeNetwork()
        let scanner = LANScanner(timing: fast) {
            var router = silent.probes()
            router.udp = { ip, port, payload, _ in
                (ip, port) == (gateway, 53) ? pointerResponse(to: payload, name: "router.lan") : nil
            }
            return router
        }
        let udp = try await collect(scanner)
        #expect(udp.observations[gateway]?.reverseDNSName == "router.lan")
    }

    @Test func gatewayOutsideTheCutRangeIsStillProbed() async throws {
        var fake = FakeNetwork()
        fake.pings = [gateway]
        let wide = NetworkInfo(interface: "en0", kind: .wifi, localIP: IPv4("192.168.200.10")!,
                               subnet: Subnet(containing: own, prefix: 16), gateway: gateway)
        let scanner = LANScanner(timing: fast) { [fake] in fake.probes() }
        var seen: Set<IPv4> = []
        for try await case .observed(let observation) in scanner.scan(wide, options: .presenceOnly) {
            seen.insert(observation.ip)
        }
        #expect(seen.contains(gateway))
    }

    /// The browsers may say "ready" while the prompt is open; only the errno check counts.
    @Test(arguments: [LocalNetworkPermission.granted, .unknown, .denied])
    func reportsDenialWhateverTheBrowserSays(browser: LocalNetworkPermission) async {
        var fake = home
        fake.permission = { browser }
        fake.access = { .denied }
        let scanner = LANScanner(timing: fast) { [fake] in fake.probes() }
        for _ in 0..<2 {
            await #expect(throws: NetworkToolError.localNetworkDenied) { try await collect(scanner) }
        }
    }

    @Test func promptThatOnlyShowsDuringTheScanIsNoSuccess() async {
        let calls = Mutex(0)
        var fake = FakeNetwork()
        fake.access = { calls.withLock { $0 += 1; return $0 == 1 ? .reachable : .denied } }
        let scanner = LANScanner(timing: fast) { [fake] in
            var probes = fake.probes()
            probes.udp = { _, _, _, _ in nil }
            return probes
        }
        await #expect(throws: NetworkToolError.localNetworkDenied) { try await collect(scanner) }
    }

    @Test func scansAgainWithNewBrowsersOnceGranted() async throws {
        let calls = Mutex(0)
        let requests = Requests()
        var fake = FakeNetwork()
        fake.access = { calls.withLock { $0 += 1; return $0 == 1 ? .reachable : .granted } }
        let later = home
        let scanner = LANScanner(timing: fast) { [fake] in
            var probes = fake.probes(requests: requests)
            // Silent until the permission has been given.
            let udp = later.probes().udp, sweep = later.probes().sweep
            probes.udp = { ip, port, payload, timeout in
                calls.withLock { $0 } < 2 ? nil : await udp(ip, port, payload, timeout)
            }
            probes.sweep = { hosts, timeout in
                calls.withLock { $0 } < 2 ? AsyncStream { $0.finish() } : sweep(hosts, timeout)
            }
            return probes
        }
        let result = try await collect(scanner)
        #expect(result.observations[pc] != nil)
        #expect(requests.browses == 2)
        // The repeated pass still has room to move.
        #expect(result.progress.filter { $0 > 0.5 && $0 < 1 }.count > 10)
        #expect(result.progress == result.progress.sorted())
        #expect(result.progress.last == 1)
    }

    @Test func grantedAtTheStartReplacesTheBrowsers() async throws {
        let requests = Requests()
        var fake = home
        fake.access = { .granted }
        _ = try await collect(LANScanner(timing: fast) { [fake] in fake.probes(requests: requests) })
        #expect(requests.browses == 2)
    }

    /// Renewed browsers that are still refused, on a network where nobody answers.
    @Test func refusedBrowsersAndSilenceAreADenial() async {
        let requests = Requests()
        var fake = FakeNetwork()
        fake.permission = { .denied }
        let scanner = LANScanner(timing: fast) { [fake] in
            var probes = fake.probes(requests: requests)
            probes.udp = { _, _, _, _ in nil }
            return probes
        }
        await #expect(throws: NetworkToolError.localNetworkDenied) { try await collect(scanner) }
        #expect(requests.browses == 2)
    }

    /// With anyone answering, the browser state alone does not fail the scan.
    @Test func refusedBrowsersWithAnswersAreNoDenial() async throws {
        var fake = home
        fake.permission = { .denied }
        let result = try await collect(LANScanner(timing: fast) { [fake] in fake.probes() })
        #expect(result.progress.last == 1)
    }

    @Test(arguments: [0, 3, 1000])
    func confirmsDenialByErrno(refusals: Int) async throws {
        let sent = Mutex(0)
        var access = LocalAccess()
        access.isDarwin = true
        // Only the permanent refusal is meant to run out of time.
        access.patience = refusals > 100 ? 0.2 : 60
        access.pause = 0.02
        access.gateway = { gateway }
        access.interfaces = {
            [InterfaceAddress(name: "en0", isUp: true, isLoopback: false, isPointToPoint: false, ipv4: own,
                              netmask: IPv4("255.255.255.0"))]
        }
        access.send = { _ in sent.withLock { $0 += 1; return $0 <= refusals ? EHOSTUNREACH : 0 } }
        let verdict = try await ScanProbes.confirm(gateway, with: access) { _ in (.noAnswer, EHOSTUNREACH) }
        #expect(verdict == (refusals == 0 ? .reachable : refusals == 3 ? .granted : .denied))
        // Any answer or a plain timeout needs no further proof.
        #expect(try await ScanProbes.confirm(gateway, with: access) { _ in (.refused(latency: 0), 0) } == .reachable)
        #expect(try await ScanProbes.confirm(gateway, with: access) { _ in (.noAnswer, 0) } == .reachable)
    }

    @Test func identificationBudgetGrowsWithLiveHosts() async throws {
        var fake = home
        fake.delay = .milliseconds(100)
        var timing = fast
        timing.identificationBudget = 0
        timing.identificationPerHost = 1
        let result = try await collect(LANScanner(timing: timing) { [fake] in fake.probes() })
        #expect(result.observations[pc]?.netbiosName == "GAMER")
    }

    @Test func rejectsCellular() async {
        var cellular = network
        cellular.kind = .cellular
        let fake = FakeNetwork()
        let scanner = LANScanner(timing: fast) { fake.probes() }
        await #expect(throws: NetworkToolError.noLocalNetwork) {
            for try await _ in scanner.scan(cellular, options: ScanOptions()) {}
        }
    }

    @Test func cancellationStopsQuickly() async throws {
        // Without cancellation this scan would take many minutes.
        var fake = FakeNetwork()
        fake.delay = .seconds(30)
        var timing = fast
        timing.presenceBudget = 600
        let closed = Mutex(false)
        let scanner = LANScanner(timing: timing) { [fake] in
            var probes = fake.probes()
            probes.close = { closed.withLock { $0 = true } }
            return probes
        }
        let task = Task { try await collect(scanner) }
        try await Task.sleep(for: .milliseconds(300))
        let start = ContinuousClock.now
        task.cancel()
        _ = try? await task.value
        while !closed.withLock({ $0 }), start.duration(to: .now) < .seconds(20) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(closed.withLock { $0 })
        #expect(start.duration(to: .now) < .seconds(15))
    }

    @Test func probesExactlyTheListedPorts() async throws {
        var fake = home
        fake.open[pc] = [445, 9100, 4000]
        let result = try await collect(LANScanner(timing: fast) { [fake] in fake.probes() },
                                       ScanOptions(ports: [4000, 4001, 4000, 0]))
        #expect(result.observations[pc]?.probedPorts == [4000, 4001])
        #expect(result.observations[pc]?.openPorts == [4000])
        #expect(result.progress == result.progress.sorted())
        #expect(result.progress.last == 1)
    }

    /// Ports found while looking for hosts still lead to the web page.
    @Test func anEmptyPortListStillWorks() async throws {
        let requests = Requests()
        let fake = home
        let result = try await collect(LANScanner(timing: fast) { fake.probes(requests: requests) },
                                       ScanOptions(ports: []))
        #expect(result.observations[pc]?.probedPorts == [])
        #expect(result.observations[pc]?.netbiosName == "GAMER")
        #expect(result.observations[speaker]?.openPorts == [443])
        #expect(requests.all.contains { $0.host == "192.168.1.40" && $0.port == 443 })
        #expect(result.progress.last == 1)
    }

    @Test func longListsAreCutAndProbedInRounds() async throws {
        let ports = [UInt16](1000..<1400)
        var fake = home
        fake.open[pc] = [1000, 1199, 1200]
        let result = try await collect(LANScanner(timing: fast) { [fake] in fake.probes() }, ScanOptions(ports: ports))
        #expect(result.observations[pc]?.probedPorts.count == PortCatalog.maximumScanPorts)
        #expect(result.observations[pc]?.openPorts == [1000, 1199])

        let rounds = LANScanner.rounds(for: Array(ports.prefix(60)) + [9100, 80, 443])
        #expect(rounds.map(\.count) == [25, 25, 13])
        #expect(rounds.first?.prefix(3) == [80, 443, 9100])
        #expect(LANScanner.rounds(for: []) == [[]])
    }

    @Test func rechecksRememberedPortsOfThatHostOnly() async throws {
        var fake = home
        fake.open[pc] = [445, 9100, 6000]
        let options = ScanOptions(ports: [4000], recheckedPorts: [pc: [6000, 6001, 4000, 0], quiet: [6002]])
        let result = try await collect(LANScanner(timing: fast) { [fake] in fake.probes() }, options)
        // 6001 is gone: probed and not open. The open 6000 stays.
        #expect(result.observations[pc]?.probedPorts == [4000, 6000, 6001])
        #expect(result.observations[pc]?.openPorts == [6000])
        #expect(result.observations[quiet]?.probedPorts.contains(6002) == true)
        #expect(result.observations[quiet]?.probedPorts.contains(6001) == false)
        #expect(result.observations[speaker]?.probedPorts.contains(6000) == false)
    }

    @Test func rechecksAreCappedAndOnlyForIdentification() async throws {
        let many = Set<UInt16>(10_000..<10_500)
        let fake = home
        let full = try await collect(LANScanner(timing: fast) { fake.probes() },
                                     ScanOptions(ports: [], recheckedPorts: [pc: many]))
        #expect(full.observations[pc]?.probedPorts == Set(10_000..<10_100))
        var presence = ScanOptions.presenceOnly
        presence.recheckedPorts = [pc: many]
        let light = try await collect(LANScanner(timing: fast) { fake.probes() }, presence)
        #expect(light.observations[pc]?.probedPorts == [])
    }

    @Test func theStartingHostChangesFromScanToScan() {
        let hosts = (1...251).map { IPv4(rawValue: 0xC0A8_0100 + $0) }
        let router = hosts[0]
        var firstQuarter: Set<IPv4> = []
        for turn in 1...4 {
            let order = LANScanner.turned(hosts, router: router, turn: turn)
            #expect(order.first == router)
            #expect(order.sorted() == hosts)
            firstQuarter.formUnion(order.dropFirst().prefix(63))
        }
        #expect(firstQuarter.count == 250)
        #expect(LANScanner.turned([], router: nil, turn: 3).isEmpty)
        #expect(LANScanner.turned([router], router: router, turn: 3) == [router])
    }

    /// Counts probes instead of seconds: without the budget all of them would be made, loaded machine or not.
    @Test func keepsTheTimeBudget() async throws {
        let probed = Mutex(0)
        var fake = FakeNetwork()
        fake.delay = .milliseconds(500)
        fake.onProbe = { probed.withLock { $0 += 1 } }
        var timing = fast
        timing.presenceBudget = 0.3
        timing.identificationBudget = 0.3
        timing.identificationPerHost = 0
        let result = try await collect(LANScanner(timing: timing) { [fake] in fake.probes() })
        #expect(probed.withLock { $0 } < 500)
        #expect(result.progress.last == 1)
    }
}
