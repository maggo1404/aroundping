import Foundation
import Testing
@testable import AroundPingCore

private let home = NetworkInfo(interface: "en0", kind: .wifi, localIP: IPv4("192.168.1.20")!,
                               subnet: Subnet(containing: IPv4("192.168.1.0")!, prefix: 24), gateway: IPv4("192.168.1.1"))

private func seen(_ host: Int, mac: String? = nil, name: String? = nil, ports: Set<UInt16> = [],
                  probed: Set<UInt16> = []) -> DeviceObservation {
    var observation = DeviceObservation(ip: IPv4("192.168.1.\(host)")!, mdnsName: name,
                                        mac: mac.flatMap { MACAddress($0) }, openPorts: ports)
    observation.probedPorts = probed
    return observation
}

private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("aroundping-\(UUID().uuidString)")
}

/// Runs one complete scan and returns its events.
private struct Scanner {
    let store: DataStore
    let network: UUID
    var time = Date(timeIntervalSince1970: 1_000_000)

    init(directory: URL = temporaryDirectory()) async throws {
        store = DataStore(directory: directory)
        network = try await store.openNetwork(home, at: time).id
    }

    @discardableResult
    mutating func scan(_ observations: [DeviceObservation]) async throws -> [NetworkEvent] {
        time += 600
        _ = try await store.openNetwork(home, at: time)
        for observation in observations { _ = try await store.record(observation, in: network, at: time) }
        return try await store.finishScan(in: network, seen: Set(observations.map(\.ip)), at: time)
    }

    func devices() async -> [Device] { await store.devices(in: network) }
}

@Suite struct StoreTests {
    @Test func firstScanMarksEverythingKnown() async throws {
        var scanner = try await Scanner()
        let events = try await scanner.scan([seen(2), seen(3)])
        #expect(events.isEmpty)
        #expect(await scanner.devices().allSatisfy { $0.isKnown && $0.isOnline })
        let later = try await scanner.scan([seen(2), seen(3), seen(4)])
        #expect(later.map(\.kind) == [.newDevice])
        #expect(await scanner.devices().filter { !$0.isKnown }.map(\.ip.description) == ["192.168.1.4"])
    }

    @Test func offlineAfterTwoMissesAndBack() async throws {
        var scanner = try await Scanner()
        try await scanner.scan([seen(2), seen(3)])
        #expect(try await scanner.scan([seen(2)]).isEmpty)
        #expect(await scanner.devices().allSatisfy(\.isOnline))
        #expect(try await scanner.scan([seen(2)]).map(\.kind) == [.wentOffline])
        #expect(try await scanner.scan([seen(2)]).isEmpty)
        #expect(try await scanner.scan([seen(2), seen(3)]).map(\.kind) == [.cameOnline])
        #expect(await scanner.devices().count == 2)
    }

    @Test func followsAddressChangeByHardwareAddressOrName() async throws {
        var scanner = try await Scanner()
        try await scanner.scan([seen(2, mac: "00:11:32:00:00:01"), seen(3, name: "Studio-Mac.local")])
        let events = try await scanner.scan([seen(12, mac: "00:11:32:00:00:01"), seen(13, name: "Studio-Mac.local")])
        #expect(events.map(\.kind) == [.addressChanged, .addressChanged])
        #expect(await scanner.devices().map(\.ip.description) == ["192.168.1.12", "192.168.1.13"])
    }

    @Test func reassignedAddressIsANewDevice() async throws {
        var scanner = try await Scanner()
        try await scanner.scan([seen(2, name: "alpha.local")])
        // The bare ping answer arrives first and must be undone once the name is known.
        let events = try await scanner.scan([seen(2), seen(2, name: "beta.local")])
        #expect(events.map(\.kind) == [.newDevice])
        #expect(await scanner.devices().compactMap(\.observation.mdnsName).sorted() == ["alpha.local", "beta.local"])
    }

    @Test func enrichmentFindsTheMovedDeviceAndKeepsIdentifiers() async throws {
        var scanner = try await Scanner()
        try await scanner.scan([seen(2, name: "alpha.local")])
        let events = try await scanner.scan([seen(9), seen(9, name: "alpha.local")])
        #expect(events.map(\.kind) == [.addressChanged])
        #expect(await scanner.devices().count == 1)

        let first = try await scanner.store.record(seen(30), in: scanner.network, at: scanner.time)
        let second = try await scanner.store.record(seen(30, ports: [80]), in: scanner.network, at: scanner.time)
        #expect(first.id == second.id && first.firstSeen == second.firstSeen)
    }

    @Test func genericNamesNeverMerge() async throws {
        var scanner = try await Scanner()
        try await scanner.scan([seen(2, name: "iPhone.local")])
        try await scanner.scan([seen(3, name: "iPhone.local")])
        #expect(await scanner.devices().count == 2)
    }

    @Test func sharedNameAtTwoAddressesStaysTwoDevices() async throws {
        var scanner = try await Scanner()
        try await scanner.scan([seen(2, name: "tv.local")])
        for order in [[3, 2], [2, 3], [3, 2]] {
            try await scanner.scan(order.map { seen($0, name: "tv.local") })
            #expect(await scanner.devices().map(\.ip.description) == ["192.168.1.2", "192.168.1.3"])
        }
    }

    @Test func oneHardwareAddressAtTwoAddressesDoesNotFlipFlop() async throws {
        var scanner = try await Scanner()
        let mac = "00:11:32:00:00:01"
        try await scanner.scan([seen(2, mac: mac)])
        for order in [[3, 2], [2, 3], [3, 2]] {
            let events = try await scanner.scan(order.map { seen($0, mac: mac) })
            #expect(events.isEmpty)
            #expect(await scanner.devices().map(\.ip.description) == ["192.168.1.2"])
        }
    }

    @Test func userValuesAndEvidenceSurvive() async throws {
        var scanner = try await Scanner()
        try await scanner.scan([seen(2, name: "box.local", ports: [22])])
        var edited = try #require(await scanner.devices().first)
        edited.customName = "Server"
        edited.customType = .server
        edited.notes = "cellar"
        edited.isFavorite = true
        try await scanner.store.save(edited)
        try await scanner.scan([seen(2)])
        let device = try #require(await scanner.devices().first)
        #expect(device.customName == "Server" && device.type == .server && device.notes == "cellar" && device.isFavorite)
        #expect(device.observation.openPorts == [22] && device.observation.mdnsName == "box.local")
    }

    @Test func portScanResultsSurviveSmallerScans() async throws {
        var scanner = try await Scanner()
        try await scanner.scan([seen(2, ports: [22, 80])])
        let id = try #require(await scanner.devices().first?.id)
        let updated = try #require(try await scanner.store.recordPorts(open: [23, 9999], probed: [22, 23, 9999], for: id))
        #expect(updated.observation.openPorts == [23, 80, 9999])
        // Nothing probed, or only other ports: everything stays.
        try await scanner.scan([seen(2)])
        try await scanner.scan([seen(2, ports: [80], probed: [80, 443])])
        #expect(await scanner.devices().first?.observation.openPorts == [23, 80, 9999])
        // Probed and closed ports disappear, unprobed ones stay.
        try await scanner.scan([seen(2, ports: [631], probed: [23, 80, 631])])
        #expect(await scanner.devices().first?.observation.openPorts == [631, 9999])
        #expect(try await scanner.store.recordPorts(open: [1], probed: [1], for: UUID()) == nil)
    }

    @Test func portScanDuringAScanSurvivesEnrichment() async throws {
        var scanner = try await Scanner()
        try await scanner.scan([seen(2)])
        let first = try await scanner.store.record(seen(2), in: scanner.network, at: scanner.time)
        _ = try await scanner.store.recordPorts(open: [9100], probed: [9100], for: first.id)
        let second = try await scanner.store.record(seen(2), in: scanner.network, at: scanner.time)
        #expect(second.observation.openPorts == [9100] && second.type == .printer)
    }

    @Test func probedPortsCloseDuringARunningScan() async throws {
        var scanner = try await Scanner()
        try await scanner.scan([seen(2, ports: [23, 80, 9999])])
        let store = scanner.store
        _ = try await store.openNetwork(home, at: scanner.time)
        let first = try await store.record(seen(2), in: scanner.network, at: scanner.time)
        #expect(first.observation.openPorts == [23, 80, 9999])
        let second = try await store.record(seen(2, ports: [80], probed: [23, 80]), in: scanner.network, at: scanner.time)
        #expect(second.observation.openPorts == [80, 9999])
    }

    @Test func throttlesScanWritesButNotUserEdits() async throws {
        let directory = temporaryDirectory()
        let scanner = try await Scanner(directory: directory)
        let store = scanner.store
        let first = try await store.record(seen(2), in: scanner.network, at: scanner.time)
        _ = try await store.record(seen(3), in: scanner.network, at: scanner.time)
        func stored() async -> [Device] { await DataStore(directory: directory).devices(in: scanner.network) }
        #expect(await stored().count == 1)
        var edited = first
        edited.notes = "now"
        try await store.save(edited)
        #expect(await stored().count == 2)
        #expect(await stored().first?.notes == "now")
        // A scan that is never finished still reaches the disk.
        _ = try await store.record(seen(4), in: scanner.network, at: scanner.time)
        try await Task.sleep(for: .seconds(1.5))
        #expect(await stored().count == 3)
    }

    @Test func savingDoesNotResurrectDeletedDevices() async throws {
        var scanner = try await Scanner()
        try await scanner.scan([seen(2)])
        var device = try #require(await scanner.devices().first)
        #expect(try await scanner.store.save(device))
        try await scanner.store.deleteDevice(device.id)
        device.notes = "late edit"
        #expect(try await scanner.store.save(device) == false)
        #expect(await scanner.devices().isEmpty)
    }

    @Test func recognisesNetworks() async throws {
        let store = DataStore(directory: temporaryDirectory())
        let first = try await store.openNetwork(home, at: .now)
        var other = home
        other.gateway = IPv4("192.168.1.254")
        let second = try await store.openNetwork(other, at: .now)
        #expect(first.id != second.id)
        #expect(try await store.openNetwork(home, at: .now).id == first.id)
        try await store.renameNetwork(first.id, to: "Zuhause")
        #expect(await store.networks().first { $0.id == first.id }?.name == "Zuhause")
        try await store.deleteNetwork(first.id)
        #expect(await store.networks().map(\.id) == [second.id])
    }

    @Test func persistsAndRecoversFromCorruption() async throws {
        let directory = temporaryDirectory()
        var scanner = try await Scanner(directory: directory)
        try await scanner.scan([seen(2)])
        try await scanner.scan([seen(2), seen(3)])
        try await scanner.store.add(SpeedTestResult(date: .now, download: 1, upload: 2, latency: 3, jitter: 4, kind: .wifi))

        let reopened = DataStore(directory: directory)
        #expect(await reopened.devices(in: scanner.network) == scanner.devices())
        #expect(await reopened.events(in: scanner.network).map(\.kind) == [.newDevice])
        #expect(await reopened.speedTests().count == 1)

        try Data("{ broken".utf8).write(to: directory.appendingPathComponent("devices.json"))
        let recovered = DataStore(directory: directory)
        #expect(await recovered.devices(in: scanner.network).isEmpty)
        #expect(await recovered.networks().count == 1)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(names.contains { $0.hasPrefix("devices.json.corrupt-") })

        try await recovered.eraseAll()
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        #expect(await recovered.networks().isEmpty)
    }

    @Test func limitsHistory() async throws {
        var scanner = try await Scanner()
        try await scanner.scan([seen(2)])
        for index in 0..<520 {
            try await scanner.store.add(SpeedTestResult(date: Date(timeIntervalSince1970: Double(index)), download: 1,
                                                        upload: 1, latency: 1, jitter: 1, kind: .wifi))
        }
        let tests = await scanner.store.speedTests()
        #expect(tests.count == 500 && tests.first?.date == Date(timeIntervalSince1970: 519))
    }
}

@Suite struct DemoTests {
    @Test func demoScanFeedsTheStore() async throws {
        let services = NetworkServices.demo
        let info = try #require(await services.networkInfo.currentNetwork())
        let store = DataStore(directory: temporaryDirectory())
        var counts: [Int] = []
        var events: [NetworkEvent] = []
        for round in 0..<2 {
            let date = Date(timeIntervalSince1970: Double(round) * 1000)
            let network = try await store.openNetwork(info, at: date).id
            var seen: Set<IPv4> = []
            for try await event in services.scanner.scan(info, options: ScanOptions()) {
                if case .observed(let observation) = event {
                    seen.insert(observation.ip)
                    _ = try await store.record(observation, in: network, at: date)
                }
            }
            events = try await store.finishScan(in: network, seen: seen, at: date)
            counts.append(await store.devices(in: network).count)
        }
        #expect(counts == [14, 15])
        #expect(events.map(\.kind) == [.newDevice])
        let devices = await store.devices(in: try #require(await store.networks().first).id)
        let types = Dictionary(uniqueKeysWithValues: devices.map { ($0.ip.octets[3], $0.type) })
        #expect(types == [1: .router, 2: .accessPoint, 20: .phone, 21: .laptop, 22: .tablet, 30: .streamingBox, 31: .speaker,
                          32: .speaker, 33: .tv, 40: .nas, 41: .printer, 50: .camera, 51: .hub, 52: .computer, 87: .generic])
        let findings = SecurityAssessor.assess(devices: devices, audit: try await services.routerAudit.audit(gateway: info.gateway ?? info.localIP))
        for kind in [SecurityFinding.Kind.telnetOpen, .unknownDevice, .possibleCamera, .portForwarded] {
            #expect(findings.contains { $0.kind == kind })
        }
    }

    @Test func demoHasBothAddresses() async throws {
        let addresses = try await NetworkServices.demo.internet.publicAddresses()
        #expect(addresses.v4?.ip == "203.0.113.42")
        #expect(addresses.v6?.ip.hasPrefix("2001:db8:") == true)
        #expect(addresses.primary == .v6)
        #expect(addresses.v4 == PublicIPInfo(ip: "203.0.113.42", countryCode: "DE"))
        #expect(addresses.v6?.provider != nil && addresses.v6?.asn != nil && addresses.v6?.city != nil)
    }

    @Test(arguments: [[UInt16](), [22, 4711]])
    func demoScanFollowsThePortList(ports: [UInt16]) async throws {
        let services = NetworkServices.demo
        let info = try #require(await services.networkInfo.currentNetwork())
        var latest: [IPv4: DeviceObservation] = [:]
        for try await case .observed(let observation) in services.scanner.scan(info, options: ScanOptions(ports: ports)) {
            latest[observation.ip] = observation
        }
        #expect(latest.values.allSatisfy { $0.openPorts.isSubset(of: ports) && $0.probedPorts.isSubset(of: ports) })
        #expect(latest.values.contains { $0.openPorts == [22] } == ports.contains(22))
    }

    @Test func demoScanRechecksRememberedPorts() async throws {
        let services = NetworkServices.demo
        let info = try #require(await services.networkInfo.currentNetwork())
        let gateway = try #require(info.gateway)
        let options = ScanOptions(ports: [], recheckedPorts: [gateway: [53, 4711]])
        var latest: [IPv4: DeviceObservation] = [:]
        for try await case .observed(let observation) in services.scanner.scan(info, options: options) {
            latest[observation.ip] = observation
        }
        #expect(latest[gateway]?.probedPorts == [53, 4711])
        #expect(latest[gateway]?.openPorts == [53])
        #expect(latest.values.filter { $0.ip != gateway }.allSatisfy { $0.probedPorts.isEmpty })
    }

    /// The time limit is the failure mode: a ping without count only ends through cancellation.
    @Test(.timeLimit(.minutes(1))) func demoStreamsStopWhenCancelled() async throws {
        // Cancel only once replies flow. A fixed delay says nothing about whether a busy machine got that far.
        let (running, signal) = AsyncStream.makeStream(of: Void.self)
        let task = Task {
            var count = 0
            for try await _ in NetworkServices.demo.pinger.ping(host: "192.168.178.1", count: nil, interval: 0.05, timeout: 1) {
                count += 1
                if count == 3 { signal.finish() }
            }
            // Also releases the test if the stream ends early.
            signal.finish()
            return count
        }
        for await _ in running {}
        task.cancel()
        #expect(try await task.value >= 3)
    }
}
