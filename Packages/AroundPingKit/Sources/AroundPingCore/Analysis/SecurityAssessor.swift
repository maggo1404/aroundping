import Foundation

/// Derives findings from open ports and the router audit.
public enum SecurityAssessor {
    private static let telnetPorts: Set<UInt16> = [23, 2323]
    private static let ftpPorts: Set<UInt16> = [21]
    private static let smbPorts: Set<UInt16> = [139, 445]
    private static let remoteDesktopPorts: Set<UInt16> = [3389]
    private static let vncPorts: Set<UInt16> = [5900, 5901]
    private static let adbPorts: Set<UInt16> = [5555]
    private static let databasePorts: Set<UInt16> = [1433, 1521, 3306, 5432, 5984, 6379, 9200, 11211, 27017]
    private static let cameraPorts: Set<UInt16> = [554, 8554, 34567, 37777]
    private static let plainAdminPorts: [UInt16] = [80, 8080]
    private static let encryptedAdminPorts: Set<UInt16> = [443, 8443]
    /// Forwarding one of these to the internet is rated high.
    private static let sensitivePorts = databasePorts.union(telnetPorts).union(ftpPorts).union(smbPorts)
        .union(remoteDesktopPorts).union(vncPorts).union(adbPorts).union([22, 554, 2375, 8554])
    /// Every port that can change a result; a scan has to probe all of them.
    static let ratedPorts = sensitivePorts.union(cameraPorts).union(plainAdminPorts).union(encryptedAdminPorts)

    /// Most severe first.
    public static func assess(devices: [Device], audit: RouterAudit?) -> [SecurityFinding] {
        var found: [String: SecurityFinding] = [:]
        func add(_ kind: SecurityFinding.Kind, _ severity: SecurityFinding.Severity, _ device: Device?, port: UInt16? = nil) {
            let finding = SecurityFinding(kind: kind, severity: severity, deviceID: device?.id,
                                          deviceName: device?.displayName, port: port)
            if let old = found[finding.id], old.severity >= severity { return }
            found[finding.id] = finding
        }

        let gateway = devices.filter { $0.observation.isGateway }.max { $0.lastSeen < $1.lastSeen }

        func checkPorts(_ ports: Set<UInt16>, _ device: Device?, isGateway: Bool) {
            for port in ports {
                switch port {
                case _ where telnetPorts.contains(port): add(.telnetOpen, .high, device, port: port)
                case _ where ftpPorts.contains(port): add(.ftpOpen, .medium, device, port: port)
                // 139 and 445 are one service; report it once, preferably on 445.
                case _ where smbPorts.contains(port) && !(port == 139 && ports.contains(445)):
                    add(.smbExposed, isGateway ? .medium : .low, device, port: port)
                case _ where remoteDesktopPorts.contains(port): add(.remoteDesktopOpen, .medium, device, port: port)
                case _ where vncPorts.contains(port): add(.vncOpen, .medium, device, port: port)
                case _ where adbPorts.contains(port): add(.adbOpen, .high, device, port: port)
                case _ where databasePorts.contains(port): add(.databaseOpen, .medium, device, port: port)
                default: break
                }
            }
            if isGateway, let port = plainAdminPorts.first(where: { ports.contains($0) }) {
                // With HTTPS next to it the plain page is usually only a redirect.
                let encrypted = !ports.isDisjoint(with: encryptedAdminPorts)
                add(.routerAdminUnencrypted, encrypted ? .info : .medium, device, port: port)
            }
        }

        for device in devices where !device.observation.isSelf {
            let isGateway = device.id == gateway?.id
            if !device.isKnown, !device.observation.isGateway { add(.unknownDevice, .low, device) }
            guard device.isOnline else { continue }
            var ports = device.observation.openPorts
            if isGateway, let audit { ports.formUnion(audit.openPorts) }
            checkPorts(ports, device, isGateway: device.observation.isGateway)
            if isPossibleCamera(device) { add(.possibleCamera, .info, device) }
        }

        if let audit {
            if gateway.map({ !$0.isOnline || $0.observation.isSelf }) ?? true {
                checkPorts(audit.openPorts, gateway, isGateway: true)
            }
            if let mappings = audit.portMappings {
                add(.upnpEnabled, .low, gateway)
                for mapping in mappings {
                    let target = devices.filter { $0.ip.description == mapping.internalClient }
                        .max { ($0.isOnline ? 1 : 0, $0.lastSeen) < ($1.isOnline ? 1 : 0, $1.lastSeen) }
                    let risky = sensitivePorts.contains(mapping.internalPort) || sensitivePorts.contains(mapping.externalPort)
                    add(.portForwarded, risky ? .high : .medium, target, port: mapping.externalPort)
                }
            }
        }

        let order = SecurityFinding.Kind.allCases
        return found.values.sorted { a, b in
            if a.severity != b.severity { return a.severity > b.severity }
            let (x, y) = (order.firstIndex(of: a.kind) ?? 0, order.firstIndex(of: b.kind) ?? 0)
            if x != y { return x < y }
            return (a.deviceName ?? "", a.port ?? 0, a.id) < (b.deviceName ?? "", b.port ?? 0, b.id)
        }
    }

    public static func isPossibleCamera(_ d: Device) -> Bool {
        switch d.type {
        case .camera, .doorbell: return true
        // The user's own classification wins over port heuristics.
        case _ where d.customType != nil: return false
        case .tv, .speaker, .streamingBox, .phone, .tablet, .router: return false
        default: break
        }
        let o = d.observation
        if !o.openPorts.isDisjoint(with: cameraPorts) { return true }
        if o.services.contains(where: { $0.type.hasPrefix("_rtsp.") || $0.type == "_rtsp" || $0.type.hasPrefix("_axis-video") }) {
            return true
        }
        let vendor = (d.identity.vendor ?? "").lowercased()
        return ["hikvision", "dahua", "reolink", "axis communications", "amcrest", "foscam"].contains { vendor.contains($0) }
    }
}
