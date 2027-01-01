import Foundation
import Testing
@testable import AroundPingCore

private let range = Subnet(containing: IPv4("10.1.2.0")!, prefix: 24)
private let start = Date(timeIntervalSince1970: 1_000_000.123)
private let later = start + 600

private func device(_ host: Int, mac: String? = nil, dns: String? = nil, netbios: String? = nil,
                    ports: Set<UInt16> = [], probed: Set<UInt16> = [], isSelf: Bool = false) -> Device {
    let observation = DeviceObservation(ip: IPv4("10.1.2.\(host)")!, reverseDNSName: dns, netbiosName: netbios,
                                        mac: mac.flatMap { MACAddress($0) }, openPorts: ports, probedPorts: probed,
                                        isSelf: isSelf)
    return Device(networkID: UUID(), observation: observation, identity: DeviceClassifier.identify(observation),
                  firstSeen: .distantPast, lastSeen: .distantPast)
}

private func saved(_ devices: [Device]) -> SavedRemoteScan {
    var devices = devices
    for index in devices.indices {
        devices[index].firstSeen = start
        devices[index].lastSeen = start
    }
    return SavedRemoteScan(subnet: range, dnsServer: nil, created: start, updated: start, isComplete: true, devices: devices)
}

private let macA = "00:11:32:00:00:0A"
private let macB = "00:11:32:00:00:0B"

@Suite struct SavedScanMergeTests {
    @Test func hardwareAddressWinsOverTheAddress() {
        var old = device(2, mac: macA)
        old.customName = "NAS"
        old.notes = "keller"
        let scan = saved([old, device(3, mac: macB)])
        let result = scan.updated(with: [device(3, mac: macA), device(2, mac: macB)], isComplete: true, at: later)
        #expect(result.devices.map(\.ip.description) == ["10.1.2.2", "10.1.2.3"])
        let moved = result.devices[1]
        #expect(moved.id == old.id && moved.customName == "NAS" && moved.notes == "keller")
        #expect(moved.firstSeen == start && moved.lastSeen == later)
        #expect(result.newDevices.isEmpty)
        #expect(result.created == start && result.updated == later && result.id == scan.id)
    }

    @Test func aContradictingHardwareAddressMakesANewDevice() {
        let old = device(2, mac: macA)
        let result = saved([old]).updated(with: [device(2, mac: macB)], isComplete: true, at: later)
        #expect(result.devices.count == 2)
        #expect(result.newDevices.map(\.mac) == [MACAddress(macB)])
        #expect(result.devices.first { $0.id == old.id }?.isOnline == false)
        #expect(result.devices.first { $0.id == old.id }?.lastSeen == start)
    }

    @Test(arguments: [
        (device(2, netbios: "NAS-KELLER", ports: [445, 5000]), device(2, netbios: "DRUCKER-EG", ports: [9100])),
        (device(2, dns: "nas.office.example", ports: [445, 5000]), device(2, dns: "laptop-max.office.example", ports: [9100])),
        (device(2, netbios: "PC-01", ports: [445, 5000]), device(2, netbios: "PC-02", ports: [9100])),
    ])
    func anotherDeviceAtTheAddressDoesNotTakeOverTheEntry(before: Device, after: Device) {
        var old = before
        old.customName = "Keller"
        for isComplete in [true, false] {
            let result = saved([old]).updated(with: [after], isComplete: isComplete, at: later)
            #expect(result.devices.count == 2)
            let kept = result.devices.first { $0.id == old.id }
            #expect(kept?.isOnline == false && kept?.customName == "Keller" && kept?.observation.openPorts == [445, 5000])
            #expect(result.newDevices.map(\.observation.openPorts) == [[9100]])
            #expect(result.newDevices.first?.customName == nil)
        }
    }

    @Test(arguments: [
        (device(2, dns: "nas.office.example", netbios: "NAS"), device(2, dns: "storage.office.example", netbios: "NAS")),
        (device(2, mac: macA, dns: "nas.office.example"), device(2, mac: macA, dns: "storage.office.example")),
        (device(2, dns: "nas.office.example"), device(2)),
        (device(2), device(2, dns: "nas.office.example")),
        (device(2, dns: "nas.o.example"), device(2, dns: "nas.lan")),
        (device(2, dns: "pc.o.example", netbios: "PC-01"), device(2, dns: "pc.o.example", netbios: "PC-02")),
    ])
    func theSameDeviceStillMatches(before: Device, after: Device) {
        let result = saved([before]).updated(with: [after], isComplete: true, at: later)
        #expect(result.devices.map(\.id) == [before.id])
    }

    @Test func aSpecificNameFollowsTheDevice() {
        let nas = device(2, dns: "nas.office.example")
        let phone = device(3, dns: "iphone.office.example")
        // The NAS moved and something else took its address.
        let result = saved([nas, phone]).updated(
            with: [device(2, dns: "printer.office.example"), device(8, dns: "NAS.office.example."),
                   device(9, dns: "iphone.office.example")],
            isComplete: true, at: later)
        #expect(result.devices.first { $0.ip.description == "10.1.2.8" }?.id == nas.id)
        #expect(result.newDevices.map(\.ip.description) == ["10.1.2.2", "10.1.2.9"])
        #expect(result.devices.first { $0.id == phone.id }?.isOnline == false)
    }

    @Test func aSharedNameIdentifiesNobody() {
        let result = saved([device(2, netbios: "WORKGROUP-PC"), device(3, netbios: "WORKGROUP-PC")])
            .updated(with: [device(7, netbios: "WORKGROUP-PC")], isComplete: true, at: later)
        #expect(result.devices.count == 3)
        #expect(result.newDevices.count == 1)
    }

    @Test func aWeakerScanKeepsNamesAndUnprobedPorts() {
        let old = device(2, dns: "nas.office.example", netbios: "NAS", ports: [22, 80, 445], probed: [22, 80, 445])
        let result = saved([old]).updated(with: [device(2, ports: [80], probed: [80, 445])], isComplete: false, at: later)
        let merged = result.devices[0].observation
        #expect(merged.reverseDNSName == "nas.office.example" && merged.netbiosName == "NAS")
        #expect(merged.openPorts == [22, 80])
        #expect(!result.isComplete)
    }

    @Test func onlyACompleteScanTakesDevicesOffline() {
        let scan = saved([device(2), device(3)])
        let partial = scan.updated(with: [device(2)], isComplete: false, at: later)
        #expect(partial.devices.allSatisfy { $0.isOnline })
        let full = partial.updated(with: [device(2)], isComplete: true, at: later + 600)
        #expect(full.devices.map(\.isOnline) == [true, false])
        #expect(full.devices[1].lastSeen == start)
    }

    @Test func foundTwiceCountsOnceAndNewOnesAreSorted() {
        let result = saved([device(5)]).updated(
            with: [device(9), device(5), device(1), device(9, ports: [22])], isComplete: true, at: later)
        #expect(result.devices.map(\.ip.description) == ["10.1.2.1", "10.1.2.5", "10.1.2.9"])
        #expect(result.newDevices.map(\.ip.description) == ["10.1.2.1", "10.1.2.9"])
        #expect(result.devices[2].observation.openPorts == [22])
        #expect(Set(result.devices.map(\.id)).count == 3)
    }

    @Test func thePhoneOnlyMatchesThePhone() {
        let own = device(2, isSelf: true)
        let result = saved([own]).updated(with: [device(2), device(4, isSelf: true)], isComplete: true, at: later)
        #expect(result.devices.first { $0.id == own.id }?.ip.description == "10.1.2.4")
        #expect(result.devices.count == 2)
    }
}

@Suite struct SavedScanStoreTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("aroundping-\(UUID().uuidString)")
    }

    @Test func savesRenamesAndDeletes() async throws {
        let folder = directory()
        let store = DataStore(directory: folder)
        var first = saved([device(2, dns: "nas.office.example", ports: [22])])
        var second = saved([])
        second.updated = later
        try await store.save(first)
        try await store.save(second)
        first.isComplete = false
        try await store.save(first)
        try await store.renameSavedScan(first.id, to: "  Office ")
        first.name = "Office"
        let reloaded = DataStore(directory: folder)
        #expect(await reloaded.savedScans() == [second, first])
        // A later update is still recognisable after the round trip through the file.
        let update = first.updated(with: [device(7)], isComplete: true, at: later + 1.000001)
        try await reloaded.save(update)
        #expect(await DataStore(directory: folder).savedScans().first?.newDevices.count == 1)
        try await reloaded.renameSavedScan(first.id, to: " ")
        #expect(await reloaded.savedScans().first?.name == nil)
        try await reloaded.deleteSavedScan(first.id)
        #expect(await DataStore(directory: folder).savedScans() == [second])
        try await reloaded.eraseAll()
        #expect(await DataStore(directory: folder).savedScans().isEmpty)
    }

    @Test func mergesIntoTheStoredRecordAndNeverRecreatesIt() async throws {
        let folder = directory()
        let store = DataStore(directory: folder)
        let scan = saved([device(2)])
        try await store.save(scan)
        try await store.renameSavedScan(scan.id, to: "Office")
        let result = try #require(try await store.mergeSavedScan(scan.id, found: [device(2), device(3)],
                                                                 isComplete: true, at: later))
        #expect(result.name == "Office" && result.updated == later && result.newDevices.count == 1)
        #expect(await DataStore(directory: folder).savedScans() == [result])
        try await store.deleteSavedScan(scan.id)
        #expect(try await store.mergeSavedScan(scan.id, found: [device(4)], isComplete: true, at: later) == nil)
        #expect(await DataStore(directory: folder).savedScans().isEmpty)
    }

    @Test func aLateOlderRunOnlyFillsGaps() async throws {
        let store = DataStore(directory: directory())
        let scan = saved([device(2), device(3)])
        try await store.save(scan)
        let newer = try #require(try await store.mergeSavedScan(
            scan.id, found: [device(2, ports: [80], probed: [22, 80]), device(5)], isComplete: true, at: later))
        let result = try #require(try await store.mergeSavedScan(
            scan.id, found: [device(2, dns: "nas.office.example", ports: [22, 445], probed: [22, 445]),
                             device(3), device(9)], isComplete: true, at: later - 60))
        #expect(result.updated == later && result.isComplete)
        let nas = result.devices[0].observation
        #expect(nas.reverseDNSName == "nas.office.example" && nas.openPorts == [80, 445])
        #expect(result.devices.map(\.ip.description) == ["10.1.2.2", "10.1.2.3", "10.1.2.5", "10.1.2.9"])
        // 3 stays offline and 5 online; the late one is neither present nor new.
        #expect(result.devices.map(\.isOnline) == [true, false, true, false])
        #expect(result.newDevices.map(\.id) == newer.newDevices.map(\.id))
    }

    @Test func dataWithoutTheFileLoadsAndACorruptFileIsSetAside() async throws {
        let folder = directory()
        let info = NetworkInfo(interface: "en0", kind: .wifi, localIP: IPv4("192.168.1.2")!,
                               subnet: Subnet(containing: IPv4("192.168.1.0")!, prefix: 24), gateway: nil)
        _ = try await DataStore(directory: folder).openNetwork(info, at: start)
        let store = DataStore(directory: folder)
        #expect(await store.savedScans().isEmpty)
        #expect(await store.networks().count == 1)

        try Data("[{".utf8).write(to: folder.appendingPathComponent("savedScans.json"))
        let repaired = DataStore(directory: folder)
        #expect(await repaired.savedScans().isEmpty)
        #expect(await repaired.networks().count == 1)
        try await repaired.save(saved([]))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names.contains { $0.hasPrefix("savedScans.json.corrupt-") })
    }

    @Test func anUnreadableFileIsNeverOverwritten() async throws {
        let folder = directory()
        try await DataStore(directory: folder).save(saved([]))
        let file = folder.appendingPathComponent("savedScans.json")
        // A directory in its place cannot be read, like a protected file before the first unlock.
        let content = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let store = DataStore(directory: folder)
        await #expect(throws: (any Error).self) { try await store.save(saved([])) }
        try FileManager.default.removeItem(at: file)
        try content.write(to: file)
        #expect(await store.savedScans().count == 1)
    }
}

@Suite struct AddressRangeTests {
    @Test(arguments: [
        ("192.168.1.0/24", "192.168.1.1-192.168.1.254"), ("10.0.0.1/24", "10.0.0.1-10.0.0.254"),
        ("10.0.0.4/31", "10.0.0.4-10.0.0.5"), ("10.0.0.4/32", "10.0.0.4-10.0.0.4"),
        ("192.168.1.10-192.168.1.50", "192.168.1.10-192.168.1.50"), (" 192.168.1.10 - 50 ", "192.168.1.10-192.168.1.50"),
        ("192.168.1.10-10", "192.168.1.10-192.168.1.10"), ("10.0.0.0-10.0.3.255", "10.0.0.0-10.0.3.255"),
    ])
    func parses(text: String, expected: String) throws {
        #expect(try #require(AddressRange.parse(text)).get().description == expected)
    }

    @Test(arguments: ["nas.local", "192.168.1.5", "my-nas.local", "nas-2", "a - b", "", "2001:db8::1"])
    func hostsAreNoRanges(text: String) {
        #expect(AddressRange.parse(text) == nil)
    }

    @Test(arguments: [
        ("192.168.1.50-10", RemoteRange.Problem.malformed), ("192.168.1.10-", .malformed), ("192.168.1-5", .malformed),
        ("192.168.1.1-2-3", .malformed), ("192.168.1.10-256", .malformed), ("192.168.1.10-x", .malformed),
        ("192.168.1.0/33", .malformed), ("10.0.0.0-10.0.4.0", .tooLarge), ("10.0.0.0/21", .tooLarge),
        ("8.8.8.1-9", .notPrivate), ("192.167.255.250-192.168.0.5", .notPrivate), ("1.1.1.0/24", .notPrivate),
    ])
    func rejects(text: String, problem: RemoteRange.Problem) {
        #expect(AddressRange.parse(text) == .failure(problem))
    }
}

@Suite struct DemoSavedScanTests {
    private func scan(_ services: NetworkServices, _ text: String) async throws -> [Device] {
        var devices: [IPv4: Device] = [:]
        let subnet = try RemoteRange.parse(text).get()
        for try await event in services.scanner.scanRemote(subnet, dnsServer: nil, options: ScanOptions()) {
            if case .observed(let o) = event {
                devices[o.ip] = Device(networkID: UUID(), observation: o, identity: DeviceClassifier.identify(o),
                                       firstSeen: start, lastSeen: start)
            }
        }
        return devices.values.sorted { $0.ip < $1.ip }
    }

    @Test(arguments: [("10.1.2.0/24", 6), ("10.1.2.8/29", 3)])
    func aRepeatedScanShowsOneNewAndOneMissingDevice(text: String, count: Int) async throws {
        let services = NetworkServices.demo
        let first = try await scan(services, text)
        let second = try await scan(services, text)
        #expect(first.count == count && second.count == count)
        var kept = saved(first)
        kept = kept.updated(with: second, isComplete: true, at: later)
        #expect(kept.newDevices.count == 1)
        #expect(kept.devices.filter { !$0.isOnline }.count == 1)
    }

    @Test func rangeScanShowsHomeAndOfficeDevices() async throws {
        for (text, open, hosts) in [("192.168.178.1-60", 40, 10), ("10.1.2.0/24", 2, 6)] {
            let range = try #require(AddressRange.parse(text)).get()
            var steps: [RangePortScanProgress] = []
            for try await step in NetworkServices.demo.portScanner.scan(range: range, ports: [445, 22], timeout: 1) {
                steps.append(step)
            }
            #expect(steps.map(\.completed) == Array(1...range.count * 2))
            #expect(steps.contains { $0.isOpen && $0.port == 445 && $0.ip.octets[3] == UInt8(open) })
            #expect(Set(steps.filter(\.answered).map(\.ip)).count >= hosts)
        }
    }
}
