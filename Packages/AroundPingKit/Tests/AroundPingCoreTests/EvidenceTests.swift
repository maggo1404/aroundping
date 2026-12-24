import Testing
@testable import AroundPingCore

private func identify(mac: String? = nil, _ configure: (inout DeviceObservation) -> Void) -> DeviceIdentity {
    var observation = DeviceObservation(ip: IPv4(rawValue: 0x0A00_0009), mac: mac.flatMap { MACAddress($0) })
    configure(&observation)
    return DeviceClassifier.identify(observation)
}

private func service(_ type: String, _ txt: [String: String] = [:], _ name: String = "X") -> DiscoveredService {
    DiscoveredService(type: type + "._tcp", name: name, txt: txt)
}

private func renderer(_ maker: String, _ model: String) -> UPnPDescription {
    UPnPDescription(friendlyName: "Living", manufacturer: maker, modelName: model,
                    deviceType: "urn:schemas-upnp-org:device:MediaRenderer:1")
}

@Suite struct EvidenceTests {
    @Test func combinedEvidence() {
        func type(mac: String? = nil, _ configure: (inout DeviceObservation) -> Void) -> DeviceType {
            identify(mac: mac, configure).type
        }
        let airplayTV = type { $0.services = [service("_airplay", ["manufacturer": "Samsung"]), service("_spotify-connect")] }
        let upnpTV = type { $0.upnp = renderer("Samsung Electronics", "UE55RU7179") }
        let console = type { $0.reverseDNSName = "PS5-1.fritz.box"; $0.services = [service("_spotify-connect")] }
        let spotify = type { $0.services = [service("_spotify-connect")] }
        let tablet = type { $0.mdnsName = "iPad-von-Anna.local"; $0.services = [service("_apple-mobdev2")] }
        #expect([airplayTV, upnpTV, console, spotify, tablet] == [.tv, .tv, .gameConsole, .speaker, .tablet])
        #expect(identify { $0.openPorts = [62078] } == DeviceIdentity(type: .generic, vendor: "Apple"))
        for model in ["HT-A7000", "HW-Q990C", "SRS-X"] {
            let found = type { $0.services = [service("_airplay", ["manufacturer": "Sony", "model": model])] }
            #expect(found == .speaker)
        }
        let repeater = type {
            $0.upnp = UPnPDescription(friendlyName: "FRITZ!Repeater 2400", deviceType: "urn:x:device:InternetGatewayDevice:1")
        }
        let exporter = type(mac: "B8:27:EB:00:00:01") { $0.openPorts = [22, 9100] }
        let watch = type { $0.reverseDNSName = "Galaxy-Watch6.fritz.box" }
        let book = type { $0.netbiosName = "GALAXY-BOOK3" }
        let bulb = type { $0.mdnsName = "shellycolorbulb-AA.local"; $0.services = [service("_shelly")] }
        let sensor = type { $0.mdnsName = "shellyplusht-AA.local"; $0.services = [service("_shelly")] }
        #expect([repeater, exporter, watch, book, bulb, sensor]
            == [.accessPoint, .computer, .watch, .laptop, .light, .generic])
        let server = type { $0.mdnsName = "Ipadress-server.local" }
        let printer = type { $0.reverseDNSName = "BRW1234567890AB.fritz.box" }
        let chip = type { $0.mdnsName = "ESP_ABC123.local" }
        let nas = type {
            $0.services = [service("_smb"), service("_raop", ["am": "AudioStation"]), service("_device-info", ["model": "Xserve"])]
        }
        #expect([server, printer, chip, nas] == [.generic, .printer, .microcontroller, .nas])
    }

    @Test func namesFromCombinedEvidence() {
        let sonos = UPnPDescription(friendlyName: "192.168.1.9 - Sonos One - RINCON_B8E901400", manufacturer: "Sonos, Inc.")
        let plain = identify { $0.upnp = sonos }
        let room = identify { $0.upnp = sonos; $0.services = [service("_airplay", [:], "Wohnzimmer")] }
        let hue = identify { $0.upnp = UPnPDescription(friendlyName: "Hue Bridge (192.168.1.9)") }
        let media = identify { $0.upnp = UPnPDescription(friendlyName: "ALEX\\Media") }
        #expect([plain.name, room.name, hue.name, media.name] == ["Sonos One", "Wohnzimmer", "Hue Bridge", "ALEX\\Media"])
        let group = service("_googlecast", ["md": "Google Cast Group", "fn": "Alle"])
        let mini = service("_googlecast", ["md": "Google Nest Mini", "fn": "Küche"])
        for services in [[group, mini], [mini, group]] {
            let identity = identify { $0.services = services }
            #expect(identity.name == "Küche" && identity.type == .speaker)
        }
    }

    @Test(arguments: [
        ("Gartenkamera", DeviceType.camera), ("Farbdrucker", .printer), ("AnnasMacBook", .laptop),
        ("AnnasiPhone", .phone), ("AnnasiPad", .tablet), ("Ipadress-server", .generic), ("Reolink-Doorbell", .doorbell),
    ])
    func compoundHostNames(name: String, type: DeviceType) {
        #expect(identify { $0.mdnsName = name }.type == type)
    }

    @Test func limitsAndFormats() {
        let repeated = PortCatalog.parse(Array(repeating: "1-65535", count: 2000).joined(separator: ","))
        #expect(repeated?.count == 65535)
        #expect(PortCatalog.parse("5-9,1-6,9,65535") == [1, 2, 3, 4, 5, 6, 7, 8, 9, 65535])
        #expect(DNSMessage.query(id: 1, name: "münchen.de", type: .a) == nil)
        #expect(DNSMessage.query(id: 1, name: "Küche._airplay._tcp.local", type: .srv) != nil)
        for port: UInt16 in [5901, 8554, 2375] {
            let audit = RouterAudit(openPorts: [], portMappings: [
                PortMapping(externalPort: port, internalPort: port, internalClient: "x", transport: "TCP", label: "")])
            #expect(SecurityAssessor.assess(devices: [], audit: audit).first?.severity == .high)
        }
    }
}
