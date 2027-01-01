import Foundation

/// Brings the devices of a saved remote scan up to date. The evidence rules are those of `DataStore`.
enum ScanMerge {
    /// For a run that ended before the stored state: it adds unknown devices and missing evidence, nothing else.
    static func addingOlder(to scan: SavedRemoteScan, found: [Device], at date: Date) -> [Device] {
        devices(scan.devices, with: found, isComplete: scan.isComplete, at: date, outdated: true)
    }

    /// `isComplete` describes the newer of the two sides.
    static func devices(_ old: [Device], with found: [Device], isComplete: Bool, at date: Date,
                        outdated: Bool = false) -> [Device] {
        // One entry per address; a later observation replaces an earlier one.
        let new = Dictionary(found.map { ($0.ip, $0) }, uniquingKeysWith: { _, last in last }).values.sorted { $0.ip < $1.ip }
        let oldNames = old.map { names($0.observation) }
        let newNames = new.map { names($0.observation) }
        // A name that several devices share identifies none of them.
        func counts(_ sets: [Set<String>]) -> [String: Int] {
            sets.reduce(into: [:]) { result, set in for name in set { result[name, default: 0] += 1 } }
        }
        let oldCounts = counts(oldNames), newCounts = counts(newNames)
        var match: [Int: Int] = [:]
        var taken: Set<Int> = []

        /// Pairs each new device with at most one old one, preferring the same address and what was seen last.
        func pass(_ fits: (_ old: Int, _ new: Int) -> Bool) {
            for n in new.indices where match[n] == nil {
                let candidates = old.indices.filter {
                    !taken.contains($0) && old[$0].observation.isSelf == new[n].observation.isSelf && fits($0, n)
                }
                let best = candidates.max {
                    (old[$0].ip == new[n].ip ? 1 : 0, old[$0].lastSeen) < (old[$1].ip == new[n].ip ? 1 : 0, old[$1].lastSeen)
                }
                if let best {
                    match[n] = best
                    taken.insert(best)
                }
            }
        }
        func compatible(_ o: Int, _ n: Int) -> Bool {
            let known = [old[o].observation.mac, old[o].customMAC].compactMap { $0 }
            guard let mac = new[n].observation.mac, !known.isEmpty else { return true }
            return known.contains(mac)
        }
        // The phone is only ever the phone.
        pass { o, _ in old[o].observation.isSelf }
        pass { o, n in
            guard let mac = new[n].observation.mac else { return false }
            return old[o].observation.mac == mac || old[o].customMAC == mac
        }
        pass { o, n in old[o].ip == new[n].ip && compatible(o, n) && !oldNames[o].isDisjoint(with: newNames[n]) }
        // Before the bare address: a device that moved must not lose its entry to whoever took its address.
        pass { o, n in
            compatible(o, n) && oldNames[o].contains { oldCounts[$0] == 1 && newCounts[$0] == 1 && newNames[n].contains($0) }
        }
        /// Whether both describe themselves as different machines; a shared address then means it was handed on.
        func differs(_ o: Int, _ n: Int) -> Bool {
            if DataStore.contradicts(old[o].observation, new[n].observation) { return true }
            // A renamed record is no new device if something else still identifies it.
            if let mac = new[n].observation.mac, old[o].observation.mac == mac || old[o].customMAC == mac { return false }
            guard oldNames[o].isDisjoint(with: newNames[n]) else { return false }
            func both(_ prefix: String, _ part: (String) -> Substring) -> Bool {
                let a = Set(oldNames[o].filter { $0.hasPrefix(prefix) }.map(part))
                let b = Set(newNames[n].filter { $0.hasPrefix(prefix) }.map(part))
                return !a.isEmpty && !b.isEmpty && a != b
            }
            // NetBIOS names count exactly (PC-01 is not PC-02); of DNS names only the host, as suffixes get changed.
            return both("netbios:") { $0[...] } || both("dns:") { $0.prefix { $0 != "." } }
        }
        pass { o, n in old[o].ip == new[n].ip && compatible(o, n) && !differs(o, n) }

        var result = new.indices.map { n in
            guard let o = match[n] else {
                var device = new[n]
                device.firstSeen = date
                device.lastSeen = date
                // The newer run did not find it: only a partial one leaves open that it is there.
                device.isOnline = !outdated || !isComplete && !old.contains { $0.ip == device.ip }
                return device
            }
            var device = old[o]
            if outdated {
                // The stored evidence is the newer one and wins; the run only fills its gaps.
                device.observation = DataStore.merged(new[n].observation, old[o].observation)
                device.identity = DeviceClassifier.identify(device.observation)
                device.lastSeen = max(device.lastSeen, date)
                return device
            }
            device.observation = DataStore.merged(old[o].observation, new[n].observation)
            device.identity = DeviceClassifier.identify(device.observation)
            device.isOnline = true
            device.lastSeen = date
            return device
        }
        let occupied = Set(new.map(\.ip))
        for o in old.indices where !taken.contains(o) {
            var device = old[o]
            // Even a partial scan shows that a device is gone when another one answered at its address.
            if !outdated, isComplete || occupied.contains(device.ip) { device.isOnline = false }
            result.append(device)
        }
        return result.sorted { ($0.ip, $0.firstSeen) < ($1.ip, $1.firstSeen) }
    }

    /// Names that belong to one machine. DNS names count here: across routers they are often the only ones.
    private static func names(_ o: DeviceObservation) -> Set<String> {
        var names = DataStore.uniqueNames(o).filter { !$0.hasPrefix("upnp:") }
        if var name = o.reverseDNSName?.lowercased(), !name.isEmpty {
            if name.hasSuffix(".") { name.removeLast() }
            let label = String(name.prefix { $0 != "." })
            if !DataStore.isGeneric(label) { names.insert("dns:" + name) }
        }
        return names
    }
}
