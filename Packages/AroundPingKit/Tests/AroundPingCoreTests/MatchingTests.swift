import Foundation
import Testing
@testable import AroundPingCore

private let home = NetworkInfo(interface: "en0", kind: .wifi, localIP: IPv4("192.168.1.20")!,
                               subnet: Subnet(containing: IPv4("192.168.1.0")!, prefix: 24), gateway: IPv4("192.168.1.1"))
private let macA = "00:11:32:00:00:0A"
private let macB = "00:11:32:00:00:0B"

private func at(_ host: Int, mac: String? = nil, name: String? = nil,
                _ configure: (inout DeviceObservation) -> Void = { _ in }) -> DeviceObservation {
    var observation = DeviceObservation(ip: IPv4("192.168.1.\(host)")!, mdnsName: name, mac: mac.flatMap { MACAddress($0) })
    configure(&observation)
    return observation
}

private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("aroundping-\(UUID().uuidString)")
}

private struct Run {
    let store: DataStore
    let network: UUID
    var time = Date(timeIntervalSince1970: 1_000_000)

    init(_ directory: URL = temporaryDirectory()) async throws {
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

    func tag(_ host: UInt8, _ name: String) async throws {
        var device = try #require(await store.devices(in: network).first { $0.ip.octets[3] == host })
        device.customName = name
        try await store.save(device)
    }

    /// Last octet to the user's name for the device, "-" without one.
    func tags() async -> [UInt8: String] {
        Dictionary(await store.devices(in: network).map { ($0.ip.octets[3], $0.customName ?? "-") },
                   uniquingKeysWith: { $0 + "+" + $1 })
    }
}

@Suite struct MatchingTests {
    @Test(arguments: [true, false])
    func swapWithPingsFirst(byMAC: Bool) async throws {
        var run = try await Run()
        func a(_ host: Int) -> DeviceObservation { byMAC ? at(host, mac: macA) : at(host, name: "a.local") }
        func b(_ host: Int) -> DeviceObservation { byMAC ? at(host, mac: macB) : at(host, name: "b.local") }
        try await run.scan([a(2), b(3)])
        try await run.tag(2, "A")
        try await run.tag(3, "B")
        let events = try await run.scan([at(2), at(3), b(2), a(3)])
        #expect(await run.tags() == [2: "B", 3: "A"])
        #expect(events.map(\.kind) == [.addressChanged, .addressChanged])
        #expect(try await run.scan([at(2), at(3), b(2), a(3)]).isEmpty)
        #expect(await run.tags() == [2: "B", 3: "A"])
    }

    @Test(arguments: [true, false])
    func moveWhileANamelessDeviceTakesTheOldAddress(byMAC: Bool) async throws {
        var run = try await Run()
        func a(_ host: Int) -> DeviceObservation { byMAC ? at(host, mac: macA) : at(host, name: "a.local") }
        try await run.scan([a(2)])
        try await run.tag(2, "A")
        let events = try await run.scan([at(2), at(5), a(5)])
        #expect(await run.tags() == [2: "-", 5: "A"])
        #expect(Set(events.map(\.kind)) == [.addressChanged, .newDevice])
    }

    @Test func chainWithPingsFirst() async throws {
        var run = try await Run()
        try await run.scan([at(2, mac: macA), at(3, mac: macB)])
        try await run.tag(2, "A")
        try await run.tag(3, "B")
        try await run.scan([at(3), at(4), at(3, mac: macA), at(4, mac: macB)])
        #expect(await run.tags() == [3: "A", 4: "B"])
    }

    @Test func thePhoneOnlyMatchesItself() async throws {
        var run = try await Run()
        let me: (inout DeviceObservation) -> Void = { $0.isSelf = true }
        try await run.scan([at(20, me), at(33, name: "tv.local")])
        try await run.tag(20, "Me")
        try await run.tag(33, "TV")
        try await run.scan([at(35, me), at(33, name: "tv.local"), at(20)])
        #expect(await run.tags() == [20: "-", 33: "TV", 35: "Me"])
        try await run.scan([at(33, me)])
        let phone = await run.store.devices(in: run.network).filter { $0.observation.isSelf }
        #expect(phone.map(\.customName) == ["Me"] && phone.map(\.ip) == [at(33).ip])
    }

    @Test func conflictSuffixesDoNotIdentify() async throws {
        var run = try await Run()
        try await run.scan([at(2, name: "Annas-Mac.local")])
        try await run.tag(2, "Work")
        try await run.scan([at(2), at(2, name: "Annas-Mac-2.local")])
        #expect(await run.tags() == [2: "Work"])
        try await run.scan([at(3, name: "iPhone-2.local")])
        try await run.scan([at(7, name: "iPhone-2.local")])
        #expect(await run.store.devices(in: run.network).count == 3)
    }

    @Test func differentDescriptionsAtOneAddressAreDifferentDevices() async throws {
        var run = try await Run()
        func upnp(_ name: String, _ maker: String) -> DeviceObservation {
            at(2) { $0.upnp = UPnPDescription(friendlyName: name, manufacturer: maker) }
        }
        try await run.scan([upnp("Samsung TV", "Samsung")])
        try await run.tag(2, "TV")
        try await run.scan([at(2), upnp("Sonos One", "Sonos, Inc.")])
        #expect(await run.store.devices(in: run.network).compactMap(\.customName) == ["TV"])
        #expect(await run.store.devices(in: run.network).count == 2)
    }

    @Test func lossyBrowsingKeepsServicesUntilSeveralFullScansMissThem() async throws {
        var run = try await Run()
        let airplay = DiscoveredService(type: "_airplay._tcp", name: "Room", txt: ["model": "AppleTV14,1"])
        let link = DiscoveredService(type: "_companion-link._tcp", name: "Room")
        func full(_ services: [DiscoveredService]) -> DeviceObservation {
            at(2) { $0.services = services; $0.probedPorts = [80] }
        }
        try await run.scan([full([airplay, link])])
        for _ in 0..<2 { try await run.scan([full([link])]) }
        #expect(await run.store.devices(in: run.network).first?.type == .streamingBox)
        try await run.scan([at(2)])
        try await run.scan([full([link])])
        #expect(await run.store.devices(in: run.network).first?.observation.services == [link])
    }

    @Test func portScanOfADeviceNewInThisScanSurvives() async throws {
        var run = try await Run()
        try await run.scan([at(2)])
        let device = try await run.store.record(at(5), in: run.network, at: run.time)
        _ = try await run.store.recordPorts(open: [9999], probed: [9999], for: device.id)
        let again = try await run.store.record(at(5) { $0.openPorts = [80]; $0.probedPorts = [80] },
                                               in: run.network, at: run.time)
        #expect(again.observation.openPorts == [80, 9999])
    }

    @Test func emptyScansCountNoMisses() async throws {
        var run = try await Run()
        try await run.scan([at(2)])
        for _ in 0..<3 { #expect(try await run.scan([]).isEmpty) }
        #expect(await run.store.devices(in: run.network).allSatisfy { $0.isOnline })
    }

    @Test func deletedNetworksStayDeleted() async throws {
        let directory = temporaryDirectory()
        var run = try await Run(directory)
        try await run.scan([at(2)])
        let store = run.store
        let (network, time) = (run.network, run.time)
        _ = try await store.record(at(3), in: network, at: time)
        try await store.deleteNetwork(network)
        await #expect(throws: CancellationError.self) {
            _ = try await store.record(at(4, name: "secret.local"), in: network, at: time)
        }
        #expect(try await store.finishScan(in: network, seen: [at(4).ip], at: time).isEmpty)
        #expect(await store.devices(in: network).isEmpty)
        try await store.eraseAll()
        await #expect(throws: CancellationError.self) {
            _ = try await store.record(at(4), in: network, at: time)
        }
        try await Task.sleep(for: .seconds(1.3))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test(arguments: ["devices.json", "networks.json"])
    func scanAfterCorruption(file: String) async throws {
        let directory = temporaryDirectory()
        var run = try await Run(directory)
        try await run.scan([at(2), at(3)])
        try await run.scan([at(2), at(3), at(4)])
        try Data("x".utf8).write(to: directory.appendingPathComponent(file))
        let store = DataStore(directory: directory)
        let network = try await store.openNetwork(home, at: run.time).id
        for host in 2...4 { _ = try await store.record(at(host), in: network, at: run.time) }
        let events = try await store.finishScan(in: network, seen: Set((2...4).map { at($0).ip }), at: run.time)
        #expect(events.isEmpty)
        let devices = await store.devices(in: network)
        #expect(devices.count == 3)
        // A lost inventory starts over. A lost network list is rebuilt around the devices, which keep their state.
        #expect(devices.filter { !$0.isKnown }.map(\.ip) == (file == "networks.json" ? [at(4).ip] : []))
        #expect(network == run.network)
    }

    @Test func unreadableFilesAreRetriedAndNeverOverwritten() async throws {
        let directory = temporaryDirectory()
        var run = try await Run(directory)
        try await run.scan([at(2)])
        let url = directory.appendingPathComponent("devices.json")
        let content = try Data(contentsOf: url)
        // A directory in the file's place cannot be read, much like a protected file.
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        let store = DataStore(directory: directory)
        let (network, time) = (run.network, run.time)
        await #expect(throws: (any Error).self) { _ = try await store.record(at(3), in: network, at: time) }
        try FileManager.default.removeItem(at: url)
        try content.write(to: url)
        #expect(await store.devices(in: network).map(\.ip) == [at(2).ip])
    }

    @Test func corruptNetworkListKeepsUserData() async throws {
        let directory = temporaryDirectory()
        var run = try await Run(directory)
        try await run.scan([at(2)])
        try await run.tag(2, "Mine")
        try Data("x".utf8).write(to: directory.appendingPathComponent("networks.json"))
        let store = DataStore(directory: directory)
        #expect(await store.devices(in: run.network).map(\.customName) == ["Mine"])
        #expect(await store.networks().map(\.id) == [run.network])
    }

    @Test func oneMachineWithTwoHardwareAddresses() async throws {
        var run = try await Run()
        let first = "3C:22:FB:00:00:01"
        let second = "F0:18:98:00:00:02"
        try await run.scan([at(2, mac: first, name: "Studio-Mac.local")])
        try await run.tag(2, "Mac")
        #expect(try await run.scan([at(2), at(2, mac: second, name: "Studio-Mac.local")]).isEmpty)
        // Both are remembered, so either one finds it after a move.
        try await run.scan([at(7, mac: first)])
        try await run.scan([at(8, mac: second)])
        #expect(await run.tags() == [8: "Mac"])
    }

    @Test(arguments: [true, false])
    func severalUPnPServersOnOneHost(gateway: Bool) async throws {
        var run = try await Run()
        func upnp(_ name: String, _ maker: String) -> DeviceObservation {
            at(1) { $0.upnp = UPnPDescription(friendlyName: name, manufacturer: maker); $0.isGateway = gateway }
        }
        try await run.scan([upnp("Box", "OpenWrt")])
        let other = gateway ? upnp("Other", "Somebody") : upnp("Box: minidlna", "Justin Maggard")
        try await run.scan([at(1) { $0.isGateway = gateway }, other])
        #expect(await run.store.devices(in: run.network).count == 1)
    }

    @Test func renamedServicesReplaceTheOldName() async throws {
        var run = try await Run()
        func named(_ name: String) -> DeviceObservation {
            at(2) { $0.services = [DiscoveredService(type: "_airplay._tcp", name: name, txt: ["model": "AppleTV14,1"])] }
        }
        try await run.scan([named("Flur")])
        try await run.scan([named("Wohnzimmer")])
        #expect(await run.store.devices(in: run.network).first?.identity.name == "Wohnzimmer")
    }

    @Test func editsOfAProvisionalEntryReachTheKnownDevice() async throws {
        var run = try await Run()
        try await run.scan([at(2, name: "alpha.local")])
        var provisional = try await run.store.record(at(9), in: run.network, at: run.time)
        provisional.customName = "typed"
        try await run.store.save(provisional)
        let known = try await run.store.record(at(9, name: "alpha.local"), in: run.network, at: run.time)
        #expect(known.customName == "typed")
    }

    @Test func typedHardwareAddressNeverRulesADeviceOut() async throws {
        var run = try await Run()
        try await run.scan([at(2, name: "pc-anna.local"), at(4)])
        for (host, name, mac) in [(UInt8(2), "PC", "AA:BB:CC:00:00:09"), (4, "Nameless", "A8:BB:CC:00:00:08")] {
            var device = try #require(await run.store.devices(in: run.network).first { $0.ip.octets[3] == host })
            device.customName = name
            device.customMAC = MACAddress(mac)
            try await run.store.save(device)
        }
        let events = try await run.scan([at(8, mac: macB, name: "pc-anna.local"), at(4, mac: macA)])
        #expect(await run.tags() == [8: "PC", 4: "Nameless"])
        #expect(events.map(\.kind) == [.addressChanged])
    }

    @Test func sharedModelNameDoesNotOutweighTheHardwareAddress() async throws {
        var run = try await Run()
        func tv(_ host: Int, _ mac: String) -> DeviceObservation {
            at(host, mac: mac) { $0.upnp = UPnPDescription(friendlyName: "Samsung TV", manufacturer: "Samsung") }
        }
        try await run.scan([tv(2, macA), at(3)])
        try await run.tag(2, "TV1")
        try await run.scan([at(2), tv(2, macB), at(3)])
        for _ in 0..<2 {
            try await run.scan([at(2), at(5), at(3), tv(2, macB), tv(5, macA)])
            #expect(await run.tags() == [2: "-", 3: "-", 5: "TV1"])
        }
    }

    @Test(arguments: [24, 23, 22, 16, 25], [true, false])
    func rebuiltNetworkIsRecognisedWithAnyPrefix(prefix: Int, hasGateway: Bool) async throws {
        let directory = temporaryDirectory()
        var info = home
        info.subnet = Subnet(containing: home.localIP, prefix: prefix)
        var store = DataStore(directory: directory)
        let original = try await store.openNetwork(info, at: .now).id
        for observation in [at(1) { $0.isGateway = hasGateway }, at(2)] {
            _ = try await store.record(observation, in: original, at: .now)
        }
        _ = try await store.finishScan(in: original, seen: [at(1).ip, at(2).ip], at: .now)
        try Data("x".utf8).write(to: directory.appendingPathComponent("networks.json"))
        // The mark has to survive a restart before the network is opened.
        _ = DataStore(directory: directory)
        store = DataStore(directory: directory)
        let profile = try await store.openNetwork(info, at: .now)
        #expect(profile.id == original && profile.subnet == info.subnet)
        #expect(await store.networks().count == 1)
        #expect(await store.devices(in: original).count == 2)
    }

    @Test func forgetsTheOldestHardwareAddressFirst() async throws {
        var run = try await Run()
        func mac(_ index: Int) -> String { "3C:22:FB:00:01:0" + String(index, radix: 16) }
        for index in 0...12 { try await run.scan([at(2, mac: mac(index), name: "studio.local")]) }
        try await run.tag(2, "M")
        let reopened = run.store
        try await run.scan([at(9, mac: mac(11))])
        #expect(await run.tags() == [9: "M"])
        // Long gone from the list: a different machine as far as anyone can tell.
        try await run.scan([at(10, mac: mac(1))])
        #expect(await reopened.devices(in: run.network).count == 2)
    }

    @Test func recordingStaysFast() async throws {
        let run = try await Run()
        let clock = ContinuousClock()
        let elapsed = try await clock.measure {
            for round in 0..<6 {
                for host in 2..<62 {
                    let observation = round == 0 ? at(host) : at(host, name: "device-name\(host)x.local") {
                        $0.netbiosName = "NB\(host)X"
                        $0.upnp = UPnPDescription(friendlyName: "Friendly \(host) thing", manufacturer: "M")
                    }
                    _ = try await run.store.record(observation, in: run.network, at: run.time)
                }
            }
        }
        // Far above the normal time even in a debug build on a busy machine; catches quadratic regressions.
        #expect(elapsed < .seconds(10))
    }

    @Test func keepsTheNewestThousandEvents() async throws {
        var run = try await Run()
        try await run.scan([at(2, mac: macA)])
        for index in 0..<1010 { try await run.scan([at(3 + index % 2, mac: macA)]) }
        let events = await run.store.events(in: run.network)
        #expect(events.count == 1000 && events.first?.date == run.time)
        #expect(zip(events, events.dropFirst()).allSatisfy { $0.date >= $1.date })
    }

    @Test func rejectsNonFiniteSpeedTests() async throws {
        let run = try await Run()
        let store = run.store
        await #expect(throws: NetworkToolError.invalidInput) {
            try await store.add(SpeedTestResult(date: .now, download: .infinity, upload: 1, latency: 1, jitter: 1,
                                                kind: .wifi))
        }
        try await store.add(SpeedTestResult(date: .now, download: 1, upload: 1, latency: 1, jitter: 1, kind: .wifi))
        #expect(await store.speedTests().count == 1)
    }

    @Test func unmeasuredUploadPersists() async throws {
        let directory = temporaryDirectory()
        let store = DataStore(directory: directory)
        try await store.add(SpeedTestResult(date: .now, download: 1, upload: nil, latency: 1, jitter: 1, kind: .wifi))
        await #expect(throws: NetworkToolError.invalidInput) {
            try await store.add(SpeedTestResult(date: .now, download: 1, upload: .nan, latency: 1, jitter: 1, kind: .wifi))
        }
        let reloaded = await DataStore(directory: directory).speedTests()
        #expect(reloaded.count == 1 && reloaded.first?.upload == nil && reloaded.first?.download == 1)
    }
}
