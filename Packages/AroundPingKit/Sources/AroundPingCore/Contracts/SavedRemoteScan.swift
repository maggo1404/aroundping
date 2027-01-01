import Foundation

/// The results of a remote scan the user chose to keep. Separate from the devices of the local networks.
public struct SavedRemoteScan: Identifiable, Hashable, Sendable, Codable {
    public var id: UUID
    /// nil until the user names it.
    public var name: String?
    public var subnet: Subnet
    /// As entered; nil = the system's DNS server.
    public var dnsServer: String?
    public var created: Date
    /// When `devices` was last brought up to date.
    public var updated: Date
    /// false when the last scan was stopped early.
    public var isComplete: Bool
    /// Sorted by address. `isOnline` is false for devices the last complete scan no longer found;
    /// `firstSeen` later than `created` means the device appeared in a later update.
    public var devices: [Device]

    public init(id: UUID = UUID(), name: String? = nil, subnet: Subnet, dnsServer: String?, created: Date,
                updated: Date, isComplete: Bool, devices: [Device]) {
        self.id = id; self.name = name; self.subnet = subnet; self.dnsServer = dnsServer; self.created = created
        self.updated = updated; self.isComplete = isComplete; self.devices = devices
    }

    /// Devices the latest update found for the first time.
    public var newDevices: [Device] { updated > created ? devices.filter { $0.firstSeen == updated } : [] }

    /// Merges a new scan of the same range. Devices keep their id and `firstSeen`. Missing ones are kept and marked
    /// offline, but only by a complete scan.
    public func updated(with found: [Device], isComplete: Bool, at date: Date) -> SavedRemoteScan {
        var result = self
        result.devices = ScanMerge.devices(devices, with: found, isComplete: isComplete, at: date)
        result.isComplete = isComplete
        result.updated = date
        return result
    }
}
