import Foundation

/// The invented home network behind `NetworkServices.demo`. Deterministic, so screenshots and UI tests are stable.
enum DemoHome {
    static let network = NetworkInfo(
        interface: "en0", kind: .wifi, localIP: ip(20),
        subnet: Subnet(containing: ip(0), prefix: 24), gateway: ip(1),
        dnsServers: ["192.168.178.1"], ipv6Addresses: ["fe80::1c2a:4bff:fe10:2030"])

    static func ip(_ host: UInt32) -> IPv4 { IPv4(rawValue: 0xC0A8_B200 | host & 0xFF) }

    /// Joins from the second scan on, so that rescanning shows a new, unrecognised device.
    static let stranger = DeviceObservation(ip: ip(87), latency: 0.064, mac: MACAddress("DA:41:7C:09:5E:B3"))

    static let devices: [DeviceObservation] = [
        DeviceObservation(
            ip: ip(1), latency: 0.002, reverseDNSName: "fritz.box", mac: MACAddress("3C:A6:2F:12:34:56"),
            upnp: UPnPDescription(friendlyName: "FRITZ!Box 7590", manufacturer: "AVM", modelName: "FRITZ!Box 7590",
                                  deviceType: "urn:schemas-upnp-org:device:InternetGatewayDevice:1"),
            httpTitle: "FRITZ!Box", openPorts: [53, 80, 443], isGateway: true),
        DeviceObservation(ip: ip(20), latency: 0.0002, mdnsName: "iPhone.local", isSelf: true),
        DeviceObservation(
            ip: ip(2), latency: 0.004, reverseDNSName: "fritz.repeater", mac: MACAddress("3C:A6:2F:AB:CD:01"),
            httpTitle: "FRITZ!Repeater 2400", openPorts: [80, 443]),
        DeviceObservation(
            ip: ip(21), latency: 0.006, mdnsName: "MacBook-Pro-von-Alex.local",
            services: [DiscoveredService(type: "_device-info._tcp", name: "MacBook Pro von Alex", txt: ["model": "MacBookPro18,3"]),
                       DiscoveredService(type: "_ssh._tcp", name: "MacBook Pro von Alex", port: 22)],
            openPorts: [22, 445]),
        DeviceObservation(
            ip: ip(22), latency: 0.018, mdnsName: "iPad.local",
            services: [DiscoveredService(type: "_airplay._tcp", name: "iPad Wohnzimmer", port: 7000, txt: ["model": "iPad13,4"])],
            openPorts: [62078]),
        DeviceObservation(
            ip: ip(30), latency: 0.008, mdnsName: "Apple-TV.local",
            services: [DiscoveredService(type: "_airplay._tcp", name: "Wohnzimmer", port: 7000, txt: ["model": "AppleTV14,1"])],
            openPorts: [7000]),
        DeviceObservation(
            ip: ip(31), latency: 0.011, mdnsName: "HomePod-Kueche.local",
            services: [DiscoveredService(type: "_airplay._tcp", name: "Küche", port: 7000, txt: ["model": "AudioAccessory5,1"])],
            openPorts: [7000]),
        DeviceObservation(
            ip: ip(32), latency: 0.014, mdnsName: "Sonos-000E58A1.local", mac: MACAddress("00:0E:58:A1:B2:C3"),
            services: [DiscoveredService(type: "_sonos._tcp", name: "Büro", port: 1443)],
            upnp: UPnPDescription(friendlyName: "Büro", manufacturer: "Sonos, Inc.", modelName: "Sonos One",
                                  deviceType: "urn:schemas-upnp-org:device:ZonePlayer:1"),
            openPorts: [1400]),
        DeviceObservation(
            ip: ip(33), latency: 0.021, mac: MACAddress("8C:79:F5:22:10:9A"),
            upnp: UPnPDescription(friendlyName: "Samsung TV Schlafzimmer", manufacturer: "Samsung Electronics",
                                  modelName: "UE55AU7170", deviceType: "urn:schemas-upnp-org:device:MediaRenderer:1"),
            openPorts: [8001, 8080]),
        DeviceObservation(
            ip: ip(40), latency: 0.003, mdnsName: "DiskStation.local", netbiosName: "DISKSTATION",
            mac: MACAddress("00:11:32:4A:5B:6C"),
            services: [DiscoveredService(type: "_smb._tcp", name: "DiskStation", port: 445)],
            httpServer: "nginx", httpTitle: "Synology DiskStation", openPorts: [22, 80, 445, 5000, 5001]),
        DeviceObservation(
            ip: ip(41), latency: 0.027, mdnsName: "BRN0080776F21AA.local", mac: MACAddress("00:80:77:6F:21:AA"),
            services: [DiscoveredService(type: "_ipp._tcp", name: "Brother HL-L2350DW", port: 631,
                                         txt: ["ty": "Brother HL-L2350DW series", "usb_MFG": "Brother"])],
            openPorts: [80, 515, 631, 9100]),
        DeviceObservation(
            ip: ip(50), latency: 0.033, reverseDNSName: "kamera-garten.fritz.box", mac: MACAddress("44:19:B6:7D:01:E4"),
            httpServer: "webserver", openPorts: [80, 554]),
        DeviceObservation(
            ip: ip(51), latency: 0.009, mdnsName: "Philips-hue.local", mac: MACAddress("00:17:88:6A:0C:41"),
            services: [DiscoveredService(type: "_hue._tcp", name: "Hue Bridge", port: 443)],
            openPorts: [80, 443]),
        DeviceObservation(
            ip: ip(52), latency: 0.005, reverseDNSName: "raspberrypi.fritz.box", mac: MACAddress("B8:27:EB:3C:9D:70"),
            openPorts: [22, 23, 80]),
    ]

    static func device(at host: String) -> DeviceObservation? {
        let lower = host.lowercased()
        return (devices + [stranger]).first {
            $0.ip.description == host || $0.mdnsName?.lowercased() == lower || $0.reverseDNSName?.lowercased() == lower
        }
    }
}

/// The invented office network behind a demo remote scan.
enum DemoRemote {
    static let slowRange = Subnet(containing: IPv4(rawValue: 0x0A14_2800), prefix: 24)
    static let slowDuration: TimeInterval = 18

    /// Up to six devices, placed from the first usable address on; small ranges hold fewer.
    static func devices(in subnet: Subnet) -> [DeviceObservation] {
        let spare: UInt32 = subnet.prefix < 31 ? 1 : 0
        let first = subnet.network.rawValue + spare
        let last = subnet.broadcast.rawValue - spare
        func device(_ offset: UInt32, _ latency: TimeInterval, _ name: String, netbios: String? = nil,
                    title: String? = nil, ports: Set<UInt16>) -> (UInt32, DeviceObservation) {
            (offset, DeviceObservation(
                ip: IPv4(rawValue: first &+ offset), latency: latency, reverseDNSName: name + ".office.example",
                netbiosName: netbios, httpTitle: title, openPorts: ports))
        }
        return [
            device(0, 0.042, "gateway", title: "Router", ports: [53, 80, 443]),
            device(1, 0.047, "nas", netbios: "OFFICE-NAS", title: "Synology DiskStation", ports: [22, 80, 445, 5000]),
            device(4, 0.051, "printer", title: "Brother HL-L2350DW", ports: [80, 631, 9100]),
            device(9, 0.055, "pc-reception", netbios: "RECEPTION", ports: [445, 3389]),
            device(19, 0.044, "server", ports: [22, 80, 443]),
            device(30, 0.063, "camera", ports: [80, 554]),
        ].filter { $0.0 <= last - first }.map(\.1)
    }

    /// What a later scan of the same range finds: the last device is gone and a new one has joined.
    static func changedDevices(in subnet: Subnet) -> [DeviceObservation] {
        let before = devices(in: subnet)
        let spare: UInt32 = subnet.prefix < 31 ? 1 : 0
        let first = subnet.network.rawValue + spare
        let span = subnet.broadcast.rawValue - spare - first
        let used = Set(before.map { $0.ip.rawValue - first })
        guard let offset = ([41] + Array(0...min(span, 40))).first(where: { $0 <= span && !used.contains($0) })
        else { return before }
        let joined = DeviceObservation(ip: IPv4(rawValue: first + offset), latency: 0.071,
                                       reverseDNSName: "laptop-guest.office.example", openPorts: [22])
        return (before.dropLast() + [joined]).sorted { $0.ip < $1.ip }
    }
}
