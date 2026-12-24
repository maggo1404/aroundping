import AroundPingCore
import Foundation

/// The declared service types. Must equal NSBonjourServices in project.yml, or iOS silently returns nothing.
enum BonjourCatalog {
    static let types = [
        "_airplay._tcp", "_raop._tcp", "_googlecast._tcp", "_spotify-connect._tcp", "_sonos._tcp", "_hap._tcp",
        "_hap._udp", "_matter._tcp", "_matterc._udp", "_homekit._tcp", "_companion-link._tcp", "_device-info._tcp",
        "_ipp._tcp", "_ipps._tcp", "_printer._tcp", "_pdl-datastream._tcp", "_scanner._tcp", "_uscan._tcp",
        "_smb._tcp", "_afpovertcp._tcp", "_nfs._tcp", "_ftp._tcp", "_ssh._tcp", "_sftp-ssh._tcp", "_rfb._tcp",
        "_http._tcp", "_https._tcp", "_workstation._tcp", "_adisk._tcp", "_androidtvremote2._tcp", "_amzn-wplay._tcp",
        "_hue._tcp", "_shelly._tcp", "_esphomelib._tcp", "_home-assistant._tcp", "_mqtt._tcp", "_axis-video._tcp",
        "_rtsp._tcp", "_nvstream._tcp", "_plexmediasvr._tcp", "_octoprint._tcp", "_wled._tcp", "_fbx-api._tcp",
    ]

    static let deviceInfo = "_device-info._tcp"
}

struct BonjourHit: Sendable, Equatable {
    var ip: IPv4
    var service: DiscoveredService
}

/// `_device-info` has no service record to resolve, so when a browse reports it, it is attached to whichever host
/// advertises other services under the same instance name. Many Apple devices publish only its TXT record and
/// then do not show up in a browse at all; the TXT record is not queried separately.
struct BonjourCorrelator {
    private var info: [String: DiscoveredService] = [:]
    private var hosts: [String: Set<IPv4>] = [:]

    mutating func deviceInfo(_ service: DiscoveredService) -> [BonjourHit] {
        guard info.count < 512 else { return [] }
        info[service.name] = service
        return (hosts[service.name] ?? []).map { BonjourHit(ip: $0, service: service) }
    }

    mutating func resolved(_ hit: BonjourHit) -> [BonjourHit] {
        let name = hit.service.name
        let isNew = hosts[name, default: []].insert(hit.ip).inserted
        guard isNew, let known = info[name] else { return [hit] }
        return [hit, BonjourHit(ip: hit.ip, service: known)]
    }
}

enum BonjourEvidence {
    /// TXT records are attacker controlled: keep them small.
    static func bounded(_ txt: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for key in txt.keys.sorted().prefix(32) {
            result[String(key.prefix(64))] = String((txt[key] ?? "").prefix(255))
        }
        return result
    }

    /// Some services publish the device's own hardware address.
    static func mac(from services: [DiscoveredService]) -> MACAddress? {
        func find(_ type: String, _ candidate: (DiscoveredService) -> String?) -> MACAddress? {
            for service in services where service.type == type {
                if let text = candidate(service), let mac = MACAddress(text), mac.bytes.contains(where: { $0 != 0 }) {
                    return mac
                }
            }
            return nil
        }
        return find("_airplay._tcp") { $0.txt["deviceid"] }
            ?? find("_raop._tcp") { service in
                service.name.firstIndex(of: "@").map { String(service.name[..<$0]) }
            }
            ?? find("_workstation._tcp") { service in
                guard let open = service.name.lastIndex(of: "["), service.name.hasSuffix("]") else { return nil }
                return String(service.name[service.name.index(after: open)...].dropLast())
            }
    }
}
