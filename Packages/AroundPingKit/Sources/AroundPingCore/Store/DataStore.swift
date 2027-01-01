import Foundation

/// Remembered networks, devices, history and speed tests, kept as JSON files that are written atomically.
public actor DataStore {
    private static let eventLimit = 1000
    private static let speedTestLimit = 500
    private static let serviceLimit = 64
    private static let hardwareLimit = 8
    /// Full scans a Bonjour service may be missing before it is forgotten; browsing is lossy.
    private static let serviceExpiry = 3
    /// Scan results are written at most this often; user edits are written at once.
    private static let writeInterval: Duration = .seconds(1)
    /// Longest pause between two observations that still belong to the same scan.
    private static let scanTimeout: TimeInterval = 300

    private enum File: String, CaseIterable {
        case networks, devices, events, speedTests, state, savedScans
        var name: String { rawValue + ".json" }
    }

    /// Bookkeeping that is not part of the public models.
    private struct State: Codable {
        var serviceMisses: [UUID: [String: Int]] = [:]
        var missedScans: [UUID: Int] = [:]
        /// Hardware addresses a device has shown, oldest first: one machine can report different ones per protocol.
        var hardware: [UUID: [MACAddress]] = [:]
        /// Networks rebuilt from their devices, whose real prefix is not known until they are opened again.
        var guessedPrefix: Set<UUID> = []
        /// Events that the next `finishScan` still has to report. Persisted so a cancelled scan loses nothing.
        var pending: [UUID: Set<NetworkEvent.Kind>] = [:]
    }

    /// How strongly an observation is tied to the device it was matched with.
    private enum Proof: Int, Comparable {
        case address, name, hardware, ownPhone
        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// What one address did during the running scan.
    private struct Claim {
        var observation: DeviceObservation
        var deviceID: UUID
        var proof: Proof
        /// The device as it was before this address touched it; nil when the address created it.
        var before: Device?
        var missedBefore: Int?
        var hardwareBefore: [MACAddress]?
        var pendingBefore: Set<NetworkEvent.Kind>?
        /// A further address of a device that another claim owns; it changed nothing.
        var isAlias = false
    }

    private let directory: URL
    private var networkList: [NetworkProfile] = []
    private var deviceList: [Device] = []
    private var eventList: [NetworkEvent] = []
    private var speedList: [SpeedTestResult] = []
    private var state = State()
    private var scanList: [SavedRemoteScan] = []
    private var claims: [UUID: [IPv4: Claim]] = [:]
    private var lastRecord: [UUID: Date] = [:]
    /// Normalised names per device; matching compares every device, far too often to derive them anew.
    private var nameCache: [UUID: (source: [String?], names: Set<String>)] = [:]
    /// Files that exist but cannot be read right now; writing would destroy them.
    private var unreadable: Set<File> = []

    /// Devices or bookkeeping changed in memory but not yet on disk.
    private var hasUnwrittenScan = false
    private var lastDeviceWrite: ContinuousClock.Instant?
    private var delayedWrite: Task<Void, Never>?

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var unreadable = Set<File>()
        var corrupt = Set<File>()
        func load<T: Decodable>(_ file: File, _ fallback: T) -> T {
            switch Self.read(file, in: directory, as: T.self) {
            case .value(let value): return value
            case .missing: break
            case .unreadable: unreadable.insert(file)
            case .corrupt: corrupt.insert(file)
            }
            return fallback
        }
        var networks: [NetworkProfile] = load(.networks, [])
        var devices: [Device] = load(.devices, [])
        let events: [NetworkEvent] = load(.events, [])
        var state = load(.state, State())
        speedList = load(.speedTests, [])
        scanList = load(.savedScans, [])
        let repaired = Self.repair(corrupt, networks: &networks, devices: &devices, state: &state)
        networkList = networks
        deviceList = devices
        eventList = events
        self.state = state
        self.unreadable = unreadable
        // Persist the consequences, so that they survive a restart before the next scan.
        let encoder = JSONEncoder()
        func save<T: Encodable>(_ value: T, _ file: File) {
            guard repaired.contains(file), !unreadable.contains(file) else { return }
            try? encoder.encode(value).write(to: directory.appendingPathComponent(file.name), options: .atomic)
        }
        save(networks, .networks)
        save(state, .state)
    }

    /// Makes the remaining files consistent after some were set aside. Never drops what the user entered.
    /// Returns the files that changed.
    private static func repair(_ corrupt: Set<File>, networks: inout [NetworkProfile], devices: inout [Device],
                               state: inout State) -> Set<File> {
        var changed: Set<File> = []
        if corrupt.contains(.networks) {
            let known = Set(networks.map(\.id))
            for (id, members) in Dictionary(grouping: devices, by: \.networkID) where !known.contains(id) {
                guard let first = members.min(by: { $0.ip < $1.ip }) else { continue }
                let gateway = members.first { $0.observation.isGateway }?.ip
                // The real prefix is lost; /24 is what home routers use.
                networks.append(NetworkProfile(
                    id: id, subnet: Subnet(containing: gateway ?? first.ip, prefix: 24), gateway: gateway,
                    firstSeen: members.map(\.firstSeen).min() ?? first.firstSeen,
                    lastScan: members.map(\.lastSeen).max()))
                state.guessedPrefix.insert(id)
                changed.formUnion([.networks, .state])
            }
        }
        if corrupt.contains(.devices) {
            // Without the inventory the next scan is a first scan again, not a flood of intruders.
            for index in networks.indices { networks[index].lastScan = nil }
            state = State()
            changed.formUnion([.networks, .state])
        }
        return changed
    }

    private enum ReadResult<T> {
        case value(T), missing, unreadable, corrupt
    }

    /// A file that does not decode is set aside so that nothing overwrites it.
    private static func read<T: Decodable>(_ file: File, in directory: URL, as type: T.Type) -> ReadResult<T> {
        let url = directory.appendingPathComponent(file.name)
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url) else { return .unreadable }
        if let value = try? JSONDecoder().decode(T.self, from: data) { return .value(value) }
        let aside = directory.appendingPathComponent("\(file.name).corrupt-\(UUID().uuidString.prefix(8))")
        return (try? FileManager.default.moveItem(at: url, to: aside)) == nil ? .unreadable : .corrupt
    }

    /// Protected files cannot be read before the first unlock; a background launch may hit that.
    private func retryUnreadable() {
        guard !unreadable.isEmpty else { return }
        var corrupt: Set<File> = []
        func retry<T: Decodable>(_ file: File, _ target: inout T, empty: T) {
            guard unreadable.contains(file) else { return }
            switch Self.read(file, in: directory, as: T.self) {
            case .value(let value): target = value
            case .unreadable: return
            case .missing: break
            case .corrupt:
                target = empty
                corrupt.insert(file)
            }
            unreadable.remove(file)
        }
        retry(.networks, &networkList, empty: [])
        retry(.devices, &deviceList, empty: [])
        retry(.events, &eventList, empty: [])
        retry(.speedTests, &speedList, empty: [])
        retry(.state, &state, empty: State())
        retry(.savedScans, &scanList, empty: [])
        let repaired = Self.repair(corrupt, networks: &networkList, devices: &deviceList, state: &state)
        if repaired.contains(.networks) { try? write(.networks, networkList) }
        if repaired.contains(.state) { try? write(.state, state) }
    }

    // MARK: Reading

    public func networks() -> [NetworkProfile] {
        retryUnreadable()
        return networkList.sorted { ($0.lastScan ?? $0.firstSeen) > ($1.lastScan ?? $1.firstSeen) }
    }

    public func devices(in network: UUID) -> [Device] {
        retryUnreadable()
        return deviceList.filter { $0.networkID == network }.sorted { $0.ip < $1.ip }
    }

    public func events(in network: UUID) -> [NetworkEvent] {
        retryUnreadable()
        return eventList.filter { $0.networkID == network }
    }

    public func speedTests() -> [SpeedTestResult] {
        retryUnreadable()
        return speedList
    }

    // MARK: Saved remote scans

    public func savedScans() -> [SavedRemoteScan] {
        retryUnreadable()
        return scanList.sorted { $0.updated > $1.updated }
    }

    /// Inserts the scan, or replaces the one with the same identifier.
    public func save(_ scan: SavedRemoteScan) throws {
        retryUnreadable()
        try replaceSavedScans(scanList.filter { $0.id != scan.id } + [scan])
    }

    /// Merges a finished or stopped run into the stored scan as it is now, which another run or the user may have
    /// changed meanwhile. A run older than the stored state only fills gaps. nil = the scan was deleted.
    public func mergeSavedScan(_ id: UUID, found: [Device], isComplete: Bool, at date: Date) throws -> SavedRemoteScan? {
        retryUnreadable()
        // Not being able to look is different from the scan being gone.
        guard !unreadable.contains(.savedScans) else { throw CocoaError(.fileReadNoPermission) }
        guard let stored = scanList.first(where: { $0.id == id }) else { return nil }
        var result = stored
        if date < stored.updated {
            result.devices = ScanMerge.addingOlder(to: stored, found: found, at: date)
        } else {
            result = stored.updated(with: found, isComplete: isComplete, at: date)
        }
        try replaceSavedScans(scanList.map { $0.id == id ? result : $0 })
        return result
    }

    public func renameSavedScan(_ id: UUID, to name: String?) throws {
        retryUnreadable()
        var scans = scanList
        guard let index = scans.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        scans[index].name = trimmed?.isEmpty == false ? trimmed : nil
        try replaceSavedScans(scans)
    }

    public func deleteSavedScan(_ id: UUID) throws {
        retryUnreadable()
        try replaceSavedScans(scanList.filter { $0.id != id })
    }

    /// Memory follows only once the file is written.
    private func replaceSavedScans(_ scans: [SavedRemoteScan]) throws {
        try write(.savedScans, scans)
        scanList = scans
    }

    // MARK: Scanning

    public func openNetwork(_ info: NetworkInfo, at date: Date) throws -> NetworkProfile {
        retryUnreadable()
        let sameSubnet = networkList.indices.filter { networkList[$0].subnet == info.subnet }
        var match = sameSubnet.first { networkList[$0].gateway == info.gateway }
        // A gateway that is momentarily unknown must not split one network in two.
        if match == nil {
            match = sameSubnet.filter { info.gateway == nil || networkList[$0].gateway == nil }
                .max { (networkList[$0].lastScan ?? networkList[$0].firstSeen) < (networkList[$1].lastScan ?? networkList[$1].firstSeen) }
        }
        if match == nil {
            match = networkList.indices.first { isRebuilt(networkList[$0], the: info) }
        }
        let profile: NetworkProfile
        if let match {
            let id = networkList[match].id
            if state.guessedPrefix.remove(id) != nil {
                networkList[match].subnet = info.subnet
                networkList[match].gateway = info.gateway ?? networkList[match].gateway
                try write(.networks, networkList)
                try write(.state, state)
            } else if networkList[match].gateway == nil, info.gateway != nil {
                networkList[match].gateway = info.gateway
                try write(.networks, networkList)
            }
            profile = networkList[match]
        } else {
            profile = NetworkProfile(subnet: info.subnet, gateway: info.gateway, firstSeen: date)
            networkList.append(profile)
            try write(.networks, networkList)
        }
        claims[profile.id] = nil
        return profile
    }

    private func isRebuilt(_ profile: NetworkProfile, the info: NetworkInfo) -> Bool {
        guard state.guessedPrefix.contains(profile.id) else { return false }
        if let known = profile.gateway, let current = info.gateway { return known == current }
        return deviceList.allSatisfy { $0.networkID != profile.id || info.subnet.contains($0.ip) }
    }

    public func record(_ o: DeviceObservation, in network: UUID, at date: Date) throws -> Device {
        retryUnreadable()
        // The network was deleted while its scan was still running: the scan is obsolete.
        guard networkList.contains(where: { $0.id == network }) else { throw CancellationError() }
        if let last = lastRecord[network], date.timeIntervalSince(last) > Self.scanTimeout { claims[network] = nil }
        lastRecord[network] = date

        // Each observation of an address replaces the earlier one, so undo that one before applying.
        let removed = rollBack(o.ip, in: network)
        var device = apply(o, in: network, at: date, reusing: removed)
        // The provisional entry turned out to be a known device; what the user typed there moves along.
        if let removed, removed.id != device.id, let index = deviceList.firstIndex(where: { $0.id == device.id }) {
            deviceList[index].adoptUserValues(from: removed)
            device = deviceList[index]
        }
        try writeDevicesSoon()
        return device
    }

    public func finishScan(in network: UUID, seen: Set<IPv4>, at date: Date) throws -> [NetworkEvent] {
        retryUnreadable()
        // Nothing seen means the scan failed, not that everyone left.
        guard !seen.isEmpty, let profile = networkList.firstIndex(where: { $0.id == network }) else {
            claims[network] = nil
            return []
        }
        expireServices(in: network)
        let claimed = Set((claims[network] ?? [:]).filter { seen.contains($0.key) }.map(\.value.deviceID))
        let isFirst = networkList[profile].lastScan == nil
        var events: [NetworkEvent] = []
        for index in deviceList.indices where deviceList[index].networkID == network {
            let id = deviceList[index].id
            var kinds = state.pending.removeValue(forKey: id) ?? []
            if claimed.contains(id) || seen.contains(deviceList[index].ip) && claims[network]?[deviceList[index].ip] == nil {
                if !deviceList[index].isOnline { kinds.insert(.cameOnline) }
                deviceList[index].isOnline = true
                deviceList[index].lastSeen = max(deviceList[index].lastSeen, date)
                state.missedScans[id] = nil
            } else if deviceList[index].isOnline {
                let missed = (state.missedScans[id] ?? 0) + 1
                state.missedScans[id] = missed
                if missed >= 2 {
                    deviceList[index].isOnline = false
                    kinds.insert(.wentOffline)
                }
            }
            guard !isFirst, !deviceList[index].observation.isSelf else { continue }
            for kind in NetworkEvent.Kind.allCases where kinds.contains(kind) {
                events.append(NetworkEvent(networkID: network, deviceID: id, deviceName: deviceList[index].displayName,
                                           kind: kind, date: date))
            }
        }
        claims[network] = nil
        networkList[profile].lastScan = date
        eventList = trimmed(events + eventList)
        try writeDevices()
        try write(.networks, networkList)
        try write(.events, eventList)
        return events
    }

    private static func key(_ service: DiscoveredService) -> String { service.type + "\n" + service.name }

    private func expireServices(in network: UUID) {
        for claim in (claims[network] ?? [:]).values where !claim.isAlias && !claim.observation.probedPorts.isEmpty {
            guard let index = deviceList.firstIndex(where: { $0.id == claim.deviceID }) else { continue }
            let present = Set(claim.observation.services.map(Self.key))
            var misses = state.serviceMisses[claim.deviceID] ?? [:]
            var expired: Set<String> = []
            var next: [String: Int] = [:]
            for key in deviceList[index].observation.services.map(Self.key) where !present.contains(key) {
                let count = (misses[key] ?? 0) + 1
                if count >= Self.serviceExpiry { expired.insert(key) } else { next[key] = count }
            }
            misses = next
            state.serviceMisses[claim.deviceID] = misses.isEmpty ? nil : misses
            if !expired.isEmpty {
                deviceList[index].observation.services.removeAll { expired.contains(Self.key($0)) }
                deviceList[index].identity = DeviceClassifier.identify(deviceList[index].observation)
            }
        }
    }

    /// Returns the device if the claim had created it and it is gone now.
    @discardableResult
    private func rollBack(_ ip: IPv4, in network: UUID) -> Device? {
        guard let claim = claims[network]?.removeValue(forKey: ip), !claim.isAlias,
              let index = deviceList.firstIndex(where: { $0.id == claim.deviceID }) else { return nil }
        var removed: Device?
        if var before = claim.before {
            // Whatever the user changed in the meantime stays.
            before.takeUserValues(from: deviceList[index])
            deviceList[index] = before
        } else {
            removed = deviceList.remove(at: index)
        }
        state.missedScans[claim.deviceID] = claim.missedBefore
        state.hardware[claim.deviceID] = claim.hardwareBefore
        state.pending[claim.deviceID] = claim.pendingBefore
        return removed
    }

    private func apply(_ o: DeviceObservation, in network: UUID, at date: Date, reusing: Device? = nil) -> Device {
        var excluded: Set<UUID> = []
        while let found = match(o, in: network, excluding: excluded) {
            let device = deviceList[found.index]
            guard let owner = claims[network]?.first(where: { $0.value.deviceID == device.id && !$0.value.isAlias }) else {
                return update(device.id, with: o, proof: found.proof, in: network, at: date)
            }
            // Another address holds the device in this scan. A stronger proof takes it over; with equal
            // proof it stays where it was before the scan.
            let claim = owner.value
            if claim.before != nil,
               found.proof > claim.proof || found.proof == claim.proof && claim.before?.ip == o.ip {
                rollBack(owner.key, in: network)
                let taken = update(device.id, with: o, proof: found.proof, in: network, at: date)
                _ = apply(claim.observation, in: network, at: date)
                return deviceList.first { $0.id == device.id } ?? taken
            }
            // Only the hardware address proves that two addresses are one machine; a shared name does not.
            if found.proof >= .hardware, claim.proof >= .hardware {
                deviceList[found.index].lastSeen = date
                claims[network, default: [:]][o.ip] = Claim(observation: o, deviceID: device.id, proof: found.proof,
                                                            isAlias: true)
                return deviceList[found.index]
            }
            excluded.insert(device.id)
        }

        let isFirst = networkList.first { $0.id == network }?.lastScan == nil
        // Keeping the identifier lets the UI replace the entry instead of listing the address twice.
        var device = Device(id: reusing?.id ?? UUID(), networkID: network, observation: o,
                            identity: DeviceClassifier.identify(o), isKnown: isFirst || o.isSelf,
                            firstSeen: reusing?.firstSeen ?? date, lastSeen: date)
        if let reusing {
            device.takeUserValues(from: reusing)
            // A port scan may have added to the entry that is being replaced.
            device.observation.openPorts = Self.mergedPorts(reusing.observation.openPorts, probed: o.probedPorts,
                                                            open: o.openPorts)
            device.identity = DeviceClassifier.identify(device.observation)
        }
        deviceList.append(device)
        remember(o.mac, for: device.id)
        if !isFirst, !o.isSelf { state.pending[device.id] = [.newDevice] }
        let proof: Proof = o.isSelf ? .ownPhone : o.mac != nil ? .hardware : Self.uniqueNames(o).isEmpty ? .address : .name
        claims[network, default: [:]][o.ip] = Claim(observation: o, deviceID: device.id, proof: proof)
        return device
    }

    private func update(_ id: UUID, with o: DeviceObservation, proof: Proof, in network: UUID, at date: Date) -> Device {
        guard let index = deviceList.firstIndex(where: { $0.id == id }) else {
            return apply(o, in: network, at: date)
        }
        let before = deviceList[index]
        claims[network, default: [:]][o.ip] = Claim(
            observation: o, deviceID: id, proof: proof, before: before, missedBefore: state.missedScans[id],
            hardwareBefore: state.hardware[id], pendingBefore: state.pending[id])
        var device = before
        // Also the earlier one, which the merge below replaces.
        remember(before.observation.mac, for: id)
        remember(o.mac, for: id)
        if device.ip != o.ip { state.pending[id, default: []].insert(.addressChanged) }
        if !device.isOnline { state.pending[id, default: []].insert(.cameOnline) }
        device.observation = Self.merged(before.observation, o)
        device.identity = DeviceClassifier.identify(device.observation)
        device.isOnline = true
        device.lastSeen = date
        state.missedScans[id] = nil
        deviceList[index] = device
        return device
    }

    private func remember(_ mac: MACAddress?, for id: UUID) {
        guard let mac else { return }
        var known = state.hardware[id] ?? []
        known.removeAll { $0 == mac }
        known.append(mac)
        state.hardware[id] = Array(known.suffix(Self.hardwareLimit))
    }

    /// A presence check carries little evidence and must not erase what an earlier full scan learned.
    static func merged(_ old: DeviceObservation, _ new: DeviceObservation) -> DeviceObservation {
        var result = new
        result.latency = new.latency ?? old.latency
        result.reverseDNSName = new.reverseDNSName ?? old.reverseDNSName
        result.mdnsName = new.mdnsName ?? old.mdnsName
        result.netbiosName = new.netbiosName ?? old.netbiosName
        result.mac = new.mac ?? old.mac
        let present = Set(new.services.map(key))
        let remembered = old.services.filter { service in
            !present.contains(key(service)) && !new.services.contains { renamed(service, to: $0) }
        }
        // Current services come first, so that they name the device.
        let sorted = { (services: [DiscoveredService]) in services.sorted { key($0) < key($1) } }
        result.services = Array((sorted(new.services) + sorted(remembered)).prefix(serviceLimit))
        result.openPorts = mergedPorts(old.openPorts, probed: new.probedPorts, open: new.openPorts)
        // A media server running on the device must not replace what the device says about itself.
        let addOnOnly = isAddOn(new.upnp) && old.upnp != nil && !isAddOn(old.upnp)
        result.upnp = addOnOnly ? old.upnp : new.upnp ?? old.upnp
        result.httpServer = new.httpServer ?? old.httpServer
        result.httpTitle = new.httpTitle ?? old.httpTitle
        return result
    }

    /// The same service announced under a new name, recognised by what identifies the hardware.
    private static func renamed(_ old: DiscoveredService, to new: DiscoveredService) -> Bool {
        guard old.type == new.type, old.name != new.name else { return false }
        return ["deviceid", "model", "md", "am"].contains { key in
            old.txt[key].map { $0 == new.txt[key] } ?? false
        }
    }

    private static func isAddOn(_ upnp: UPnPDescription?) -> Bool {
        let text = [upnp?.friendlyName, upnp?.manufacturer, upnp?.modelName].compactMap { $0 }
            .joined(separator: " ").lowercased()
        return ["plex", "minidlna", "justin maggard", "kodi", "windows media"].contains { text.contains($0) }
    }

    /// Only a probed port can be declared closed.
    private static func mergedPorts(_ old: Set<UInt16>, probed: Set<UInt16>, open: Set<UInt16>) -> Set<UInt16> {
        old.subtracting(probed).union(open)
    }

    // MARK: Recognition

    private func match(_ o: DeviceObservation, in network: UUID, excluding: Set<UUID>) -> (index: Int, proof: Proof)? {
        // The phone is only ever the phone, whatever addresses and names it shares over time.
        let all = deviceList.indices.filter {
            deviceList[$0].networkID == network && deviceList[$0].observation.isSelf == o.isSelf
        }
        let candidates = all.filter { !excluding.contains(deviceList[$0].id) }
        func latest(_ indices: [Int]) -> Int? {
            indices.max { (deviceList[$0].lastSeen, deviceList[$0].ip == o.ip ? 1 : 0) < (deviceList[$1].lastSeen, deviceList[$1].ip == o.ip ? 1 : 0) }
        }
        if o.isSelf { return latest(candidates).map { ($0, .ownPhone) } }
        /// What the device itself has reported; a typed address may well be wrong or another interface.
        func observed(_ index: Int) -> [MACAddress] {
            let device = deviceList[index]
            return (state.hardware[device.id] ?? []) + [device.observation.mac].compactMap { $0 }
        }
        if let mac = o.mac {
            let same = candidates.filter { observed($0).contains(mac) || deviceList[$0].customMAC == mac }
            if let index = same.first(where: { deviceList[$0].ip == o.ip }) ?? latest(same) { return (index, .hardware) }
        }
        let names = Self.uniqueNames(o)
        // Address and host name together outweigh a differing hardware address: protocols disagree about it.
        // UPnP names are model names ("Samsung TV"), too weak for that.
        let hostNames = names.filter { !$0.hasPrefix("upnp:") }
        let sameSpot = candidates.filter { deviceList[$0].ip == o.ip && !hostNames.isDisjoint(with: cachedNames($0)) }
        if let index = latest(sameSpot) { return (index, .name) }
        // Otherwise a different hardware address rules a candidate out, whatever else agrees.
        let possible = candidates.filter { o.mac == nil || observed($0).isEmpty }
        let here = possible.filter { deviceList[$0].ip == o.ip }
        if let index = latest(here.filter { !names.isDisjoint(with: cachedNames($0)) }) { return (index, .name) }
        for name in names.sorted() {
            // A name shared by several devices identifies none of them.
            let same = all.filter { cachedNames($0).contains(name) }
            if same.count == 1, possible.contains(same[0]) { return (same[0], .name) }
        }
        return latest(here.filter { !Self.contradicts(deviceList[$0].observation, o) }).map { ($0, .address) }
    }

    private static let genericNames: Set<String> = [
        "android", "computer", "desktop", "device", "esp", "iphone", "ipad", "laptop", "mac", "macbook",
        "macbook-air", "macbook-pro", "new-host", "printer", "raspberrypi", "speaker", "unknown", "watch",
    ]

    /// Without the number mDNS appends to settle a name conflict ("-2", " (2)").
    private static func baseName(_ name: String) -> String {
        // At most two digits: longer numbers are serial numbers that do identify.
        var text = Substring(name)
        let bracketed = text.hasSuffix(")")
        if bracketed { text = text.dropLast() }
        let digits = text.reversed().prefix { $0.isASCII && $0.isNumber }.count
        guard (1...2).contains(digits) else { return name }
        text = text.dropLast(digits)
        let opening = bracketed ? " (" : "-"
        return text.hasSuffix(opening) ? String(text.dropLast(opening.count)) : name
    }

    private func cachedNames(_ index: Int) -> Set<String> {
        let device = deviceList[index]
        let o = device.observation
        let source = [o.mdnsName, o.netbiosName, o.upnp?.friendlyName]
        if let cached = nameCache[device.id], cached.source == source { return cached.names }
        let names = Self.uniqueNames(o)
        nameCache[device.id] = (source, names)
        return names
    }

    private static func hostNames(_ o: DeviceObservation) -> [String?] {
        [DeviceClassifier.hostName(o.mdnsName), DeviceClassifier.hostName(o.netbiosName, unescaping: false)]
            .map { $0?.lowercased() }
    }

    static func isGeneric(_ name: String) -> Bool { genericNames.contains(baseName(name)) }

    static func uniqueNames(_ o: DeviceObservation) -> Set<String> {
        var names: Set<String> = []
        let upnp = DeviceClassifier.hostName(o.upnp?.friendlyName, unescaping: false)?.lowercased()
        for (prefix, name) in zip(["mdns", "netbios", "upnp"], hostNames(o) + [upnp]) {
            guard let name, !isGeneric(name) else { continue }
            names.insert("\(prefix):\(name)")
        }
        return names
    }

    /// Both sides describe themselves and disagree: the address was handed to another device.
    static func contradicts(_ old: DeviceObservation, _ new: DeviceObservation) -> Bool {
        func differ(_ a: String?, _ b: String?) -> Bool {
            guard let a = a?.lowercased().filter({ $0.isLetter || $0.isNumber }),
                  let b = b?.lowercased().filter({ $0.isLetter || $0.isNumber }), !a.isEmpty, !b.isEmpty else { return false }
            // "Sonos" and "Sonos, Inc." are the same maker.
            return !a.hasPrefix(b) && !b.hasPrefix(a)
        }
        func same(_ a: String?, _ b: String?) -> Bool {
            guard let a, let b else { return false }
            return a.lowercased() == b.lowercased()
        }
        // One host can run several UPnP servers, so their descriptions only count when nothing else agrees.
        let agrees = old.isGateway && new.isGateway
            || isAddOn(old.upnp) || isAddOn(new.upnp)
            || same(old.reverseDNSName, new.reverseDNSName) || same(old.mdnsName, new.mdnsName)
            || same(old.netbiosName, new.netbiosName) || same(old.upnp?.friendlyName, new.upnp?.friendlyName)
        if !agrees, differ(old.upnp?.manufacturer, new.upnp?.manufacturer)
            || differ(old.upnp?.modelName, new.upnp?.modelName) {
            return true
        }
        if let a = DeviceClassifier.appleKind(old), let b = DeviceClassifier.appleKind(new), a != b { return true }
        for (a, b) in zip(hostNames(old), hostNames(new)) {
            if let a, let b { return baseName(a) != baseName(b) }
        }
        return false
    }

    // MARK: Editing

    /// Stores the user's values. Evidence and presence are owned by the scans.
    /// Returns false for an unknown identifier and writes nothing, so that a late edit cannot bring a
    /// deleted device back.
    @discardableResult
    public func save(_ device: Device) throws -> Bool {
        retryUnreadable()
        guard let index = deviceList.firstIndex(where: { $0.id == device.id }) else { return false }
        deviceList[index].takeUserValues(from: device)
        try writeDevices()
        return true
    }

    /// Stores what a port scan found. Ports that were not probed keep their earlier state.
    public func recordPorts(open: Set<UInt16>, probed: Set<UInt16>, for deviceID: UUID) throws -> Device? {
        retryUnreadable()
        guard let index = deviceList.firstIndex(where: { $0.id == deviceID }) else { return nil }
        func applyResult(to device: inout Device) {
            device.observation.openPorts = Self.mergedPorts(device.observation.openPorts, probed: probed, open: open)
            device.identity = DeviceClassifier.identify(device.observation)
        }
        applyResult(to: &deviceList[index])
        // A running scan may still roll the device back; the result has to survive that.
        for (network, byAddress) in claims {
            for (ip, claim) in byAddress where claim.deviceID == deviceID {
                if var before = claim.before {
                    applyResult(to: &before)
                    claims[network]?[ip]?.before = before
                }
            }
        }
        try writeDevices()
        return deviceList[index]
    }

    public func deleteDevice(_ id: UUID) throws {
        retryUnreadable()
        deviceList.removeAll { $0.id == id }
        forget(id)
        for network in Array(claims.keys) { claims[network] = claims[network]?.filter { $0.value.deviceID != id } }
        try writeDevices()
    }

    public func renameNetwork(_ id: UUID, to name: String?) throws {
        retryUnreadable()
        guard let index = networkList.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        networkList[index].name = trimmed?.isEmpty == false ? trimmed : nil
        try write(.networks, networkList)
    }

    public func deleteNetwork(_ id: UUID) throws {
        retryUnreadable()
        for device in deviceList where device.networkID == id { forget(device.id) }
        networkList.removeAll { $0.id == id }
        deviceList.removeAll { $0.networkID == id }
        eventList.removeAll { $0.networkID == id }
        claims[id] = nil
        lastRecord[id] = nil
        state.guessedPrefix.remove(id)
        try write(.networks, networkList)
        try writeDevices()
        try write(.events, eventList)
    }

    public func add(_ r: SpeedTestResult) throws {
        guard [r.download, r.upload ?? 0, r.latency, r.jitter].allSatisfy(\.isFinite) else { throw NetworkToolError.invalidInput }
        retryUnreadable()
        let others = speedList.filter { $0.id != r.id }
        try replaceSpeedTests(Array((others + [r]).sorted { $0.date > $1.date }.prefix(Self.speedTestLimit)))
    }

    public func deleteSpeedTest(_ id: UUID) throws {
        retryUnreadable()
        try replaceSpeedTests(speedList.filter { $0.id != id })
    }

    private func replaceSpeedTests(_ tests: [SpeedTestResult]) throws {
        retryUnreadable()
        try write(.speedTests, tests)
        speedList = tests
    }

    public func eraseAll() throws {
        networkList = []
        deviceList = []
        eventList = []
        speedList = []
        scanList = []
        state = State()
        claims = [:]
        lastRecord = [:]
        nameCache = [:]
        unreadable = []
        hasUnwrittenScan = false
        delayedWrite?.cancel()
        delayedWrite = nil
        // Set-aside corrupt files hold user data too.
        let manager = FileManager.default
        for name in try manager.contentsOfDirectory(atPath: directory.path)
        where File.allCases.contains(where: { name == $0.name || name.hasPrefix($0.name + ".corrupt-") }) {
            try manager.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    // MARK: Helpers

    private func forget(_ id: UUID) {
        state.missedScans[id] = nil
        state.pending[id] = nil
        state.serviceMisses[id] = nil
        state.hardware[id] = nil
        nameCache[id] = nil
    }

    /// Keeps the newest events of each network; `events` is ordered newest first.
    private func trimmed(_ events: [NetworkEvent]) -> [NetworkEvent] {
        var counts: [UUID: Int] = [:]
        return events.sorted { $0.date > $1.date }.filter {
            counts[$0.networkID, default: 0] += 1
            return counts[$0.networkID, default: 0] <= Self.eventLimit
        }
    }

    /// Devices and their bookkeeping always go to disk together.
    private func writeDevices() throws {
        try write(.devices, deviceList)
        try write(.state, state)
        hasUnwrittenScan = false
        lastDeviceWrite = .now
    }

    /// A scan records hundreds of observations; rewriting the files for each would be wasteful.
    private func writeDevicesSoon() throws {
        hasUnwrittenScan = true
        if lastDeviceWrite.map({ .now - $0 >= Self.writeInterval }) ?? true {
            try writeDevices()
        } else if delayedWrite == nil {
            // Covers a scan that is cancelled and never reaches `finishScan`.
            delayedWrite = Task {
                try? await Task.sleep(for: Self.writeInterval)
                // Cancelled by `eraseAll`, which may already have a successor.
                if Task.isCancelled { return }
                delayedWrite = nil
                // A failure here resurfaces at the next direct write.
                if hasUnwrittenScan { try? writeDevices() }
            }
        }
    }

    private func write<T: Encodable>(_ file: File, _ value: T) throws {
        guard !unreadable.contains(file) else { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: directory.appendingPathComponent(file.name), options: .atomic)
    }
}

private extension Device {
    /// Takes over only what this device does not have yet.
    mutating func adoptUserValues(from other: Device) {
        customName = customName ?? other.customName
        customType = customType ?? other.customType
        customMAC = customMAC ?? other.customMAC
        if notes.isEmpty { notes = other.notes }
        isKnown = isKnown || other.isKnown
        isFavorite = isFavorite || other.isFavorite
        notifiesOnPresence = notifiesOnPresence || other.notifiesOnPresence
    }

    mutating func takeUserValues(from other: Device) {
        customName = other.customName
        customType = other.customType
        customMAC = other.customMAC
        notes = other.notes
        isKnown = other.isKnown
        isFavorite = other.isFavorite
        notifiesOnPresence = other.notifiesOnPresence
    }
}
