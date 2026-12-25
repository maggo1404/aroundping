import Foundation
import Testing
@testable import AroundPingCore

private func observation(_ host: UInt32, _ configure: (inout DeviceObservation) -> Void = { _ in }) -> DeviceObservation {
    var result = DeviceObservation(ip: IPv4(rawValue: 0xC0A8_0100 + host))
    configure(&result)
    return result
}

private func device(_ o: DeviceObservation, type: DeviceType = .generic, isKnown: Bool = true) -> Device {
    Device(networkID: UUID(), observation: o, identity: DeviceIdentity(type: type), isKnown: isKnown,
           firstSeen: .distantPast, lastSeen: .distantPast)
}

@Suite struct CatalogTests {
    @Test func writesPortListsThatParseBack() {
        #expect(PortCatalog.text(for: [8001, 22, 80, 8000, 8002, 80, 0]) == "22, 80, 8000-8002")
        #expect(PortCatalog.text(for: [1, 2]) == "1, 2")
        #expect(PortCatalog.text(for: [65533, 65534, 65535]) == "65533-65535")
        #expect(PortCatalog.text(for: [UInt16]()) == "")
        let lists: [[UInt16]] = [PortCatalog.quick, PortCatalog.common, PortCatalog.security, [1, 65535]]
        for list in lists {
            #expect(PortCatalog.parse(PortCatalog.text(for: list)) == list.sorted())
        }
    }

    @Test func securityListFollowsTheUsersPorts() {
        let own = PortCatalog.security(including: [4711, 4711, 23, 0])
        #expect(own == Set(own).sorted())
        #expect(own.contains(4711) && own.contains(23) && !own.contains(0))
        #expect(!own.contains(32400))
        #expect(Set(PortCatalog.security(including: PortCatalog.quick)) == Set(PortCatalog.security))
        #expect(PortCatalog.maximumScanPorts == 200)
    }

    @Test func parsesPortLists() {
        #expect(PortCatalog.parse("22,80,8000-8002") == [22, 80, 8000, 8001, 8002])
        #expect(PortCatalog.parse(" 80 , 22 - 23,80") == [22, 23, 80])
        #expect(PortCatalog.parse("1-65535")?.count == 65535)
        for bad in ["", " ", "0", "65536", "9-1", "1-2-3", "a", "80,", "-5", "+5"] {
            #expect(PortCatalog.parse(bad) == nil, "\(bad)")
        }
    }

    @Test func listsAreSane() {
        #expect(PortCatalog.serviceName(for: 22) == "SSH")
        #expect(PortCatalog.quick.count == 25)
        #expect((180...260).contains(PortCatalog.common.count), "\(PortCatalog.common.count)")
        #expect(PortCatalog.common == PortCatalog.common.sorted())
        #expect(Set(PortCatalog.quick).isSubset(of: PortCatalog.common))
    }

    @Test func securityListCoversEveryRatedPort() {
        let missing: [UInt16] = [1433, 1521, 2323, 3306, 5432, 5901, 5984, 6379, 8554, 9200, 11211, 27017, 34567, 37777, 8443]
        #expect(Set(PortCatalog.quick + missing).isSubset(of: PortCatalog.security))
        #expect(PortCatalog.security == Set(PortCatalog.security).sorted())
        // No port outside the list may influence a finding.
        let listed = Set(PortCatalog.security)
        var probe = device(observation(1) { $0.isGateway = true })
        func findings(_ ports: Set<UInt16>) -> [SecurityFinding.Kind] {
            probe.observation.openPorts = ports
            return SecurityAssessor.assess(devices: [probe], audit: nil).map(\.kind)
        }
        let plain = findings([80])
        for port in 1...UInt16.max where !listed.contains(port) {
            let alone = findings([port])
            let withPage = findings([80, port])
            #expect(alone.isEmpty && withPage == plain, "\(port)")
        }
    }

    @Test func dataNoticeNamesTheLicence() {
        #expect(DataNotice.vendorData.contains("oui-data"))
        #expect(DataNotice.vendorData.contains("Redistribution and use"))
    }

    @Test func looksUpVendors() throws {
        func vendor(_ text: String) -> String? { MACAddress(text).flatMap(VendorDatabase.vendor(for:))?.lowercased() }
        #expect(vendor("B8:27:EB:00:00:01")?.contains("raspberry") == true)
        #expect(vendor("00:11:32:00:00:01")?.contains("synology") == true)
        #expect(vendor("00:0E:58:00:00:01")?.contains("sonos") == true)
        #expect(vendor("3C:A6:2F:00:00:01")?.contains("avm") == true)
        #expect(vendor("44:19:B6:00:00:01")?.contains("hikvision") == true)
        #expect(vendor("00:80:77:00:00:01")?.contains("brother") == true)
        #expect(vendor("DA:41:7C:09:5E:B3") == nil)
        #expect(vendor("01:00:5E:00:00:01") == nil)
    }
}

@Suite struct AnalysisTests {
    @Test func pingStatistics() throws {
        var statistics = PingStatistics()
        #expect(statistics.loss == 0 && statistics.average == nil && statistics.jitter == nil)
        let outcomes: [PingReply.Outcome] = [.reply(latency: 0.010), .timeout, .reply(latency: 0.030),
                                             .unreachable, .reply(latency: 0.020)]
        for (index, outcome) in outcomes.enumerated() {
            statistics.add(PingReply(sequence: index, address: "a", outcome: outcome))
        }
        #expect(statistics.sent == 5 && statistics.received == 3 && abs(statistics.loss - 0.4) < 1e-9)
        #expect(statistics.minimum == 0.010 && statistics.maximum == 0.030)
        #expect(abs(try #require(statistics.average) - 0.020) < 1e-9)
        #expect(abs(try #require(statistics.jitter) - 0.015) < 1e-9)
    }

    @Test func assessesSecurity() throws {
        let gateway = device(observation(1) { $0.isGateway = true; $0.openPorts = [80] }, type: .router)
        let server = device(observation(5) { $0.openPorts = [23, 80, 3306, 445, 139] }, isKnown: false)
        let audit = RouterAudit(openPorts: [80], portMappings: [
            PortMapping(externalPort: 2222, internalPort: 22, internalClient: "192.168.1.5", transport: "TCP", label: ""),
            PortMapping(externalPort: 2222, internalPort: 22, internalClient: "192.168.1.5", transport: "UDP", label: ""),
        ])
        let findings = SecurityAssessor.assess(devices: [gateway, server], audit: audit)
        #expect(Set(findings.map(\.id)).count == findings.count)
        #expect(findings.map(\.severity) == findings.map(\.severity).sorted(by: >))
        #expect(findings.filter { $0.kind == .routerAdminUnencrypted }.map(\.deviceID) == [gateway.id])
        #expect(findings.filter { $0.kind == .smbExposed }.count == 1)
        #expect(findings.first { $0.kind == .portForwarded }?.severity == .high)
        #expect(findings.first { $0.kind == .telnetOpen }?.severity == .high)
        for kind in [SecurityFinding.Kind.databaseOpen, .unknownDevice, .upnpEnabled] {
            #expect(findings.contains { $0.kind == kind })
        }
        #expect(!SecurityAssessor.assess(devices: [gateway], audit: RouterAudit(openPorts: [], portMappings: nil))
            .contains { $0.kind == .upnpEnabled })
        #expect(SecurityAssessor.assess(devices: [], audit: RouterAudit(openPorts: [23], portMappings: nil)).count == 1)
    }

    @Test func recognisesPossibleCameras() {
        let stream = device(observation(9) { $0.openPorts = [554] })
        #expect(SecurityAssessor.isPossibleCamera(stream))
        var corrected = stream
        corrected.customType = .computer
        #expect(!SecurityAssessor.isPossibleCamera(corrected))
        #expect(!SecurityAssessor.isPossibleCamera(device(observation(9), type: .printer)))
    }

    @Test func exportsCSVSafely() throws {
        var entry = device(observation(3) { $0.openPorts = [80, 22] })
        entry.customName = "=HYPERLINK(\"x\")"
        entry.notes = "line one\r\nline \"two\", end"
        let csv = DeviceExport.csv([entry])
        #expect(csv.hasPrefix("\u{FEFF}Name,Type,IP address"))
        #expect(csv.contains("\"'=HYPERLINK(\"\"x\"\")\""))
        #expect(csv.contains("\"line one\r\nline \"\"two\"\", end\""))
        #expect(csv.contains("22 80") && csv.hasSuffix("\r\n"))
        for dangerous in ["+1", "-1", "@a", "  =1", "\tx", "\r\n=1"] {
            entry.customName = dangerous
            let row = DeviceExport.csv([entry]).dropFirst(DeviceExport.csv([]).count)
            #expect(row.hasPrefix("'") || row.hasPrefix("\"'"), "\(dangerous.debugDescription)")
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        #expect(try decoder.decode([Device].self, from: DeviceExport.json([entry])).first?.notes == entry.notes)
    }
}

@Suite struct ClassifierTests {
    private func type(_ configure: (inout DeviceObservation) -> Void) -> DeviceType {
        DeviceClassifier.identify(observation(10, configure)).type
    }

    private func service(_ type: String, _ txt: [String: String] = [:], name: String = "x") -> DiscoveredService {
        DiscoveredService(type: type, name: name, txt: txt)
    }

    @Test func appleModels() {
        let identity = DeviceClassifier.identify(observation(2) {
            $0.services = [service("_airplay._tcp", ["model": "AppleTV14,1"], name: "Wohnzimmer")]
        })
        #expect(identity == DeviceIdentity(name: "Wohnzimmer", type: .streamingBox, vendor: "Apple", model: "Apple TV"))
        #expect(type { $0.services = [service("_device-info._tcp", ["model": "MacBookPro18,3"])] } == .laptop)
        #expect(type { $0.services = [service("_device-info._tcp", ["model": "Xserve"]), service("_smb._tcp")] } != .server)
    }

    @Test func servicesAndDescriptions() {
        #expect(type { $0.services = [service("_googlecast._tcp", ["md": "Chromecast Ultra"])] } == .streamingBox)
        #expect(type { $0.services = [service("_hap._tcp", ["ci": "5"])] } == .light)
        #expect(type { $0.services = [service("_ipp._tcp", ["ty": "HL"])] } == .printer)
        #expect(type { $0.services = [service("_ipp._tcp"), service("_ssh._tcp")] } == .generic)
        #expect(type { $0.upnp = UPnPDescription(deviceType: "urn:x:device:InternetGatewayDevice:1") } == .router)
        #expect(type { $0.openPorts = [9100] } == .printer)
        #expect(type { $0.mac = MACAddress("00:0E:58:00:00:01") } == .speaker)
        #expect(type { $0.isGateway = true } == .router)
        #expect(type { $0.reverseDNSName = "pc.fritz.box" } == .computer)
    }

    @Test func staysCautious() {
        #expect(type { _ in } == .generic)
        #expect(type { $0.openPorts = [22, 80, 443] } == .generic)
        #expect(type { $0.reverseDNSName = "host7.fritz.box" } == .generic)
    }

    @Test func cleansNames() {
        func name(_ configure: (inout DeviceObservation) -> Void) -> String? {
            DeviceClassifier.identify(observation(4, configure)).name
        }
        #expect(name { $0.mdnsName = "Kitchen\\032Speaker.local." } == "Kitchen Speaker")
        #expect(name { $0.reverseDNSName = "drucker.fritz.box" } == "drucker")
        #expect(name { $0.reverseDNSName = "192-168-1-4.lan" } == nil)
        #expect(name { $0.reverseDNSName = "fritz.box" } == "FRITZ!Box")
        #expect(name { $0.services = [service("_raop._tcp", name: "AABBCCDDEEFF@Küche")] } == "Küche")
    }
}
