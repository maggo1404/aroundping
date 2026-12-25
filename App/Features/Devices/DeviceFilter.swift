import AroundPingCore
import Foundation

nonisolated enum DeviceSort: String, CaseIterable {
    case address, name, recent

    var title: LocalizedStringResource {
        switch self {
        case .address: LocalizedStringResource("IP Address")
        case .name: LocalizedStringResource("Name")
        case .recent: LocalizedStringResource("Last Seen")
        }
    }

    func areInOrder(_ a: Device, _ b: Device) -> Bool {
        switch self {
        case .address:
            return a.ip < b.ip
        case .name:
            let order = a.displayName.localizedStandardCompare(b.displayName)
            return order == .orderedSame ? a.ip < b.ip : order == .orderedAscending
        case .recent:
            return a.lastSeen == b.lastSeen ? a.ip < b.ip : a.lastSeen > b.lastSeen
        }
    }
}

nonisolated enum DeviceFilter: CaseIterable {
    case all, online, offline, favorites

    var title: LocalizedStringResource {
        switch self {
        case .all: LocalizedStringResource("All Devices")
        case .online: LocalizedStringResource("Online Only")
        case .offline: LocalizedStringResource("Offline Only")
        case .favorites: LocalizedStringResource("Favourites Only")
        }
    }

    func includes(_ device: Device) -> Bool {
        switch self {
        case .all: true
        case .online: device.isOnline
        case .offline: !device.isOnline
        case .favorites: device.isFavorite
        }
    }
}

nonisolated extension Device {
    func matches(_ query: String) -> Bool {
        [displayName, ip.description, identity.vendor, identity.model, mac?.description]
            .compactMap { $0 }
            .contains { $0.localizedStandardContains(query) }
    }
}
