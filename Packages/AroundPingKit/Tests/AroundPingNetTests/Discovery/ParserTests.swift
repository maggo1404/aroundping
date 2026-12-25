import AroundPingCore
import Foundation
import Testing
@testable import AroundPingNet

private let device = IPv4(rawValue: 0xC0A8_0107) // 192.168.1.7

/// A node status response as Windows sends it.
func netBIOSResponse(names: [(String, UInt8, UInt16)], mac: [UInt8]) -> [UInt8] {
    var bytes: [UInt8] = [0x12, 0x34, 0x84, 0x00, 0, 0, 0, 1, 0, 0, 0, 0]
    bytes += [32, 0x43, 0x4B] + [UInt8](repeating: 0x41, count: 30) + [0]
    bytes += [0, 0x21, 0, 1, 0, 0, 0, 0, 0, UInt8(1 + names.count * 18 + 6), UInt8(names.count)]
    for (name, suffix, flags) in names {
        var field = Array(name.utf8.prefix(15))
        field += [UInt8](repeating: 0x20, count: 15 - field.count)
        bytes += field + [suffix, UInt8(flags >> 8), UInt8(flags & 0xFF)]
    }
    return bytes + mac
}

/// Deterministic noise for fuzzing.
private struct Noise: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

/// Truncations and random bit flips of a valid message must never crash a parser.
private func mutations(of bytes: [UInt8], count: Int = 1500) -> [[UInt8]] {
    var noise = Noise(state: 7)
    var result = (0..<bytes.count).map { Array(bytes[..<$0]) }
    for _ in 0..<count {
        var copy = bytes
        for _ in 0..<Int.random(in: 1...6, using: &noise) {
            copy[Int.random(in: 0..<copy.count, using: &noise)] = .random(in: 0...255, using: &noise)
        }
        result.append(copy)
    }
    for length in 0..<200 {
        result.append((0..<length).map { _ in .random(in: 0...255, using: &noise) })
    }
    return result
}

@Suite struct DiscoveryHostPlanTests {
    @Test func excludesNetworkAndBroadcast() {
        let hosts = HostPlan.hosts(in: Subnet(containing: device, prefix: 24), around: device, maximumHosts: 1024)
        #expect(hosts.count == 254)
        #expect(hosts.first?.description == "192.168.1.1")
        #expect(hosts.last?.description == "192.168.1.254")
    }

    @Test func smallPrefixes() {
        let own = IPv4("10.0.0.5")!
        #expect(HostPlan.hosts(in: Subnet(containing: own, prefix: 31), around: own, maximumHosts: 9)
            .map(\.description) == ["10.0.0.4", "10.0.0.5"])
        #expect(HostPlan.hosts(in: Subnet(containing: own, prefix: 32), around: own, maximumHosts: 9) == [own])
        #expect(HostPlan.hosts(in: Subnet(containing: own, prefix: 30), around: own, maximumHosts: 9).count == 2)
    }

    @Test(arguments: ["10.1.0.1", "10.1.128.7", "10.1.255.254"])
    func cutsLargeSubnetsAroundOwnAddress(address: String) {
        let own = IPv4(address)!
        let subnet = Subnet(containing: own, prefix: 16)
        let hosts = HostPlan.hosts(in: subnet, around: own, maximumHosts: 512)
        #expect(hosts.count == 512)
        #expect(hosts.contains(own))
        #expect(!hosts.contains(subnet.network) && !hosts.contains(subnet.broadcast))
    }

    @Test func extremeValuesDoNotTrap() {
        let own = IPv4("255.255.255.255")!
        #expect(HostPlan.hosts(in: Subnet(containing: own, prefix: 0), around: own, maximumHosts: 4).count == 4)
        #expect(HostPlan.hosts(in: Subnet(containing: own, prefix: 24), around: own, maximumHosts: 0).count == 1)
    }
}

@Suite struct DiscoveryNetBIOSTests {
    let response = netBIOSResponse(
        names: [("WORKGROUP", 0x00, 0x8400), ("DESKTOP-42", 0x20, 0x0400), ("DESKTOP-42", 0x00, 0x0400)],
        mac: [0xAA, 0xBB, 0xCC, 0x01, 0x02, 0x03])

    @Test func readsNameAndMAC() {
        #expect(NetBIOS.parseStatus(response) == NetBIOS.Status(name: "DESKTOP-42",
                                                               mac: MACAddress("AA:BB:CC:01:02:03")))
    }

    @Test func decodesTheOEMCodePage() {
        var bytes = netBIOSResponse(names: [("B_RO", 0x00, 0x0400)], mac: [0, 0, 0, 0, 0, 0])
        if let index = bytes.firstIndex(of: UInt8(ascii: "_")) { bytes[index] = 0x9A }
        #expect(NetBIOS.parseStatus(bytes)?.name == "BÜRO")
        #expect(NetBIOS.decodeCP850((0...255).map { $0 }).count == 256)
    }

    @Test func ignoresZeroMAC() {
        let samba = netBIOSResponse(names: [("NAS", 0x20, 0x0400)], mac: [0, 0, 0, 0, 0, 0])
        #expect(NetBIOS.parseStatus(samba) == NetBIOS.Status(name: "NAS", mac: nil))
    }

    @Test func rejectsOtherPackets() {
        #expect(NetBIOS.parseStatus(NetBIOS.statusRequest(id: 1)) == nil)
        #expect(NetBIOS.statusRequest(id: 0x1234).count == 50)
    }

    @Test func survivesMalformedInput() {
        for bytes in mutations(of: response) { _ = NetBIOS.parseStatus(bytes) }
    }
}

@Suite struct DiscoverySSDPTests {
    let answer = Array("""
    HTTP/1.1 200 OK\r
    CACHE-CONTROL: max-age=1800\r
    Location: http://192.168.1.7:1400/xml/device_description.xml\r
    SERVER: Linux UPnP/1.0 Sonos/70.3\r
    ST: upnp:rootdevice\r
    \r

    """.utf8)

    @Test func findsTheLocationCaseInsensitively() {
        let response = SSDP.parse(answer)
        #expect(response?.location?.absoluteString == "http://192.168.1.7:1400/xml/device_description.xml")
    }

    @Test func rejectsNonResponses() {
        #expect(SSDP.parse(Array("NOTIFY * HTTP/1.1\r\n".utf8)) == nil)
        #expect(SSDP.parse(Array("HTTP/1.1 404 Not Found\r\n".utf8)) == nil)
        #expect(SSDP.parse([]) == nil)
        for bytes in mutations(of: answer) { _ = SSDP.parse(bytes) }
    }

    @Test(arguments: [
        "http://192.168.1.8/d.xml", "http://example.com/d.xml", "file:///etc/passwd", "ftp://192.168.1.7/",
        "http://user@192.168.1.7/", "http://192.168.1.7.evil.example/", "http://192.168.1.7@evil.example/",
        "http://3232235783/", "//192.168.1.7/d.xml",
    ])
    func onlyTrustsTheDeviceItself(address: String) {
        if let url = URL(string: address) { #expect(!SSDP.isTrusted(url, device: device)) }
    }

    @Test func trustsOwnAddress() {
        #expect(SSDP.isTrusted(URL(string: "http://192.168.1.7:49000/igd.xml")!, device: device))
    }
}

@Suite struct DiscoveryUPnPTests {
    let xml = """
    <?xml version="1.0"?>
    <root xmlns="urn:schemas-upnp-org:device-1-0">
      <URLBase>http://192.168.1.1:49000</URLBase>
      <device>
        <deviceType>urn:schemas-upnp-org:device:InternetGatewayDevice:1</deviceType>
        <friendlyName>FRITZ!Box &amp; Friends</friendlyName>
        <manufacturer>AVM</manufacturer>
        <modelName>FRITZ!Box 7590</modelName>
        <modelNumber>avm</modelNumber>
        <deviceList><device>
          <friendlyName>WANDevice</friendlyName>
          <serviceList><service>
            <serviceType>urn:schemas-upnp-org:service:WANIPConnection:1</serviceType>
            <controlURL>/igdupnp/control/WANIPConn1</controlURL>
          </service></serviceList>
        </device></deviceList>
      </device>
    </root>
    """

    @Test func readsRootDeviceOnly() {
        let url = URL(string: "http://192.168.1.1:49000/igddesc.xml")!
        let description = UPnPXML.description(from: Data(xml.utf8), location: url)
        #expect(description?.friendlyName == "FRITZ!Box & Friends")
        #expect(description?.manufacturer == "AVM")
        #expect(description?.modelName == "FRITZ!Box 7590")
        #expect(description?.location == url)
        #expect(UPnPXML.parse(Data(xml.utf8))?.services
            == [.init(type: "urn:schemas-upnp-org:service:WANIPConnection:1", controlURL: "/igdupnp/control/WANIPConn1")])
    }

    @Test func refusesEntitiesAndOddEncodings() {
        let external = """
        <?xml version="1.0"?><!DOCTYPE r [<!ENTITY x SYSTEM "file:///etc/passwd">]>
        <root><device><friendlyName>&x;</friendlyName></device></root>
        """
        let laughs = """
        <?xml version="1.0"?><!doctype r [<!ENTITY a "aaaaaaaaaa"><!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;">]>
        <root><device><friendlyName>&b;</friendlyName></device></root>
        """
        #expect(UPnPXML.parse(Data(external.utf8)) == nil)
        #expect(UPnPXML.parse(Data(laughs.utf8)) == nil)
        #expect(UPnPXML.parse(external.data(using: .utf16)!) == nil)
    }

    @Test func honoursTheDeclaredCharset() {
        let body = Array("<r><device><friendlyName>B".utf8) + [0xFC] + Array("ro</friendlyName></device></r>".utf8)
        func name(_ declaration: String) -> String? {
            UPnPXML.parse(Data(Array(declaration.utf8) + body))?.description.friendlyName
        }
        #expect(name(#"<?xml version="1.0" encoding="ISO-8859-1"?>"#) == "Büro")
        #expect(name("<?xml version='1.0' encoding='latin1' ?>") == "Büro")
        #expect(name(#"<?xml version="1.0" encoding="UTF-8"?>"#) == "B\u{FFFD}ro")
        #expect(name(#"<?xml version="1.0"?>"#) == "B\u{FFFD}ro")
        for charset in ["windows-1252", "CP1252", "ISO-8859-15"] {
            #expect(name("<?xml version=\"1.0\" encoding=\"\(charset)\"?>") == "Büro")
        }
        for charset in ["UTF-7", "UTF-16", "Shift_JIS"] {
            #expect(name("<?xml version=\"1.0\" encoding=\"\(charset)\"?>") == "B\u{FFFD}ro")
        }
        let hidden = #"<?xml version="1.0" encoding="Shift_JIS"?><!DOCTYPE r><r/>"#
        #expect(UPnPXML.parse(Data(hidden.utf8)) == nil)
        #expect(name(#"<?xml version="1.0""#) == nil)
    }

    @Test func limitsSizeAndDepth() {
        let deep = String(repeating: "<a>", count: 2000) + String(repeating: "</a>", count: 2000)
        #expect(UPnPXML.parse(Data(deep.utf8)) == nil)
        #expect(UPnPXML.parse(Data(repeating: UInt8(ascii: "<"), count: UPnPXML.maximumBytes + 1)) == nil)
        let long = "<r><device><friendlyName>\(String(repeating: "x", count: 50_000))</friendlyName></device></r>"
        #expect(UPnPXML.parse(Data(long.utf8))?.description.friendlyName?.count == 256)
    }

    @Test func keepsWhatPrecedesABrokenTail() {
        let cut = "<root><device><friendlyName>TV</friendlyName><modelName>"
        #expect(UPnPXML.parse(Data(cut.utf8))?.description.friendlyName == "TV")
        #expect(UPnPXML.parse(Data("not xml".utf8)) == nil)
    }

    @Test func survivesMalformedInput() {
        for bytes in mutations(of: Array(xml.utf8), count: 600) { _ = UPnPXML.parse(Data(bytes)) }
    }
}

@Suite struct DiscoveryHTMLTitleTests {
    private func title(_ html: String, _ type: String? = nil) -> String? {
        HTMLTitle.extract(from: Data(html.utf8), contentType: type)
    }

    @Test func extractsAndDecodes() {
        #expect(title("<html><head><TITLE lang=de>\n  Router &amp; Co &#8211; &#x41; &auml; </TITLE></head>")
            == "Router & Co – A ä")
    }

    @Test func skipsCommentsAndScripts() {
        #expect(title("<!-- <title>no</title> --><script>'<title>no</title>'</script><title>yes</title>") == "yes")
        #expect(title("<titlebar>no</titlebar>") == nil)
        #expect(title("<title></title>") == nil)
        #expect(title("<title>unclosed") == nil)
    }

    @Test func honoursCharsetAndFallsBack() {
        let latin = Data("<title>B".utf8) + Data([0xFC]) + Data("ro</title>".utf8)
        #expect(HTMLTitle.extract(from: latin, contentType: "text/html; charset=ISO-8859-1") == "Büro")
        #expect(HTMLTitle.extract(from: latin) == "Büro")
        #expect(HTMLTitle.extract(from: latin, contentType: "text/html; charset=utf-8") == "Büro")
    }

    @Test func capsSizeAndStripsControlCharacters() {
        #expect(title(String(repeating: " ", count: HTMLTitle.maximumBytes) + "<title>late</title>") == nil)
        #expect(title("<title>a\u{202E}b\u{7}c</title>") == "abc")
        #expect(title("<title>\(String(repeating: "y", count: 400))</title>")?.count == 120)
        for html in ["<", "<!--", "<title", "<title>&", "&#99999999999;<title>&#xD800;</title>", "<script"] {
            _ = title(html)
        }
    }
}

@Suite struct DiscoveryBonjourTests {
    @Test func declaredTypesMatchProjectFile() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { root.deleteLastPathComponent() }
        let yaml = try String(contentsOf: root.appendingPathComponent("project.yml"), encoding: .utf8)
        let lines = yaml.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let start = try #require(lines.firstIndex(of: "NSBonjourServices:"))
        let declared = lines[(start + 1)...].prefix { $0.hasPrefix("- ") }.map { String($0.dropFirst(2)) }
        #expect(declared == BonjourCatalog.types)
        #expect(Set(declared).count == declared.count)
    }

    @Test func deviceInfoFollowsTheHostWithTheSameName() {
        var correlator = BonjourCorrelator()
        let info = DiscoveredService(type: BonjourCatalog.deviceInfo, name: "Mac", txt: ["model": "Mac14,2"])
        let smb = BonjourHit(ip: device, service: DiscoveredService(type: "_smb._tcp", name: "Mac"))
        #expect(correlator.resolved(smb) == [smb])
        #expect(correlator.deviceInfo(info) == [BonjourHit(ip: device, service: info)])

        var late = BonjourCorrelator()
        #expect(late.deviceInfo(info).isEmpty)
        #expect(late.resolved(smb) == [smb, BonjourHit(ip: device, service: info)])
    }

    @Test func derivesMACFromServices() {
        let raop = DiscoveredService(type: "_raop._tcp", name: "A1B2C3D4E5F6@Kitchen")
        let airplay = DiscoveredService(type: "_airplay._tcp", name: "Kitchen", txt: ["deviceid": "11:22:33:44:55:66"])
        let workstation = DiscoveredService(type: "_workstation._tcp", name: "pi [b8:27:eb:00:00:01]")
        #expect(BonjourEvidence.mac(from: [raop]) == MACAddress("A1:B2:C3:D4:E5:F6"))
        #expect(BonjourEvidence.mac(from: [raop, airplay]) == MACAddress("11:22:33:44:55:66"))
        #expect(BonjourEvidence.mac(from: [workstation]) == MACAddress("B8:27:EB:00:00:01"))
        #expect(BonjourEvidence.mac(from: [DiscoveredService(type: "_raop._tcp", name: "@"),
                                           DiscoveredService(type: "_workstation._tcp", name: "[]")]) == nil)
    }
}

@Suite struct DiscoveryMetaTests {
    @Test func parsesMetaTraceAndIpify() {
        let meta = #"{"clientIp":"203.0.113.9","asn":3320,"asOrganization":"DTAG","city":"Berlin","country":"DE","colo":{"iata":"TXL"}}"#
        #expect(CloudflareMeta.parse(json: Data(meta.utf8))
            == .init(ip: "203.0.113.9", provider: "DTAG", asn: 3320, city: "Berlin", countryCode: "DE", colo: "TXL"))
        #expect(CloudflareMeta.parse(trace: Data("ip=2001:db8::1\ncolo=FRA\nloc=DE\n".utf8))
            == .init(ip: "2001:db8::1", countryCode: "DE", colo: "FRA"))
        #expect(CloudflareMeta.parse(json: Data(#"{"ip":"198.51.100.4"}"#.utf8))?.ip == "198.51.100.4")
        #expect(CloudflareMeta.parse(json: Data(#"{"ip":"<html>"}"#.utf8)) == nil)
        #expect(CloudflareMeta.parse(json: Data("[1]".utf8)) == nil)
        #expect(CloudflareMeta.parse(trace: Data("<html></html>".utf8)) == nil)
    }

    @Test func latencyAndThroughputMaths() {
        let latency = SpeedMath.latency([0.010, 0.030, 0.020])
        #expect(latency?.median == 0.020)
        #expect(abs((latency?.jitter ?? 0) - 0.015) < 1e-9)
        #expect(SpeedMath.latency([]) == nil)
        // 1 MB per second after a slow first second.
        let samples = [(0.5, 0), (1.0, 100_000), (2.0, 1_100_000), (3.0, 2_100_000)]
            .map { SpeedMath.Sample(time: $0.0, bytes: $0.1) }
        #expect(SpeedMath.sustained(samples, rampUp: 1) == 8_000_000)
        #expect(SpeedMath.current(samples) == 8_000_000)
        #expect(SpeedMath.sustained(samples, rampUp: 10) == nil)
    }
}
