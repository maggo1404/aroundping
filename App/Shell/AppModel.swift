import AroundPingCore
import Foundation
import Observation

enum AppTab: Hashable {
    case devices, internet, security, tools
}

@Observable
final class AppModel {
    enum ScanState: Equatable {
        case idle
        case scanning(Double)
        /// Finished without a single answer, so nothing was concluded from it.
        case unanswered
        case failed(NetworkToolError)
    }

    enum StorageProblem {
        case change, scan, deviceGone
    }

    /// A network scanned more recently than this is not rescanned just because it reappears.
    private static let recentScan: TimeInterval = 5 * 60

    let services: NetworkServices
    let store: DataStore
    /// The real user defaults, or a throwaway suite in demo mode.
    let defaults: UserDefaults
    let isDemo: Bool

    private(set) var network: NetworkInfo?
    /// The current network, or the most recently scanned one while there is no connection.
    private(set) var profile: NetworkProfile?
    private(set) var devices: [Device] = []
    private(set) var events: [NetworkEvent] = []
    private(set) var scanState: ScanState = .idle
    private(set) var lastScan: Date?
    /// false until the first answer about the network, so the UI does not flash "no Wi-Fi".
    private(set) var hasCheckedNetwork = false
    var storageProblem: StorageProblem?
    /// Sheets showing their own storage alert; the root one stays quiet meanwhile.
    var openSheets = 0
    var selectedTab: AppTab = .devices

    var scanPorts: [UInt16] {
        AppSettings.ports(fromStored: defaults.string(forKey: AppSettings.scanPorts) ?? AppSettings.defaultScanPorts)
    }

    var isScanning: Bool {
        if case .scanning = scanState { true } else { false }
    }

    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var repeatTask: Task<Void, Never>?
    /// Outdated scans compare this and leave the state alone.
    @ObservationIgnored private var scanGeneration = 0
    /// When a scan last started per network, so a manual stop is not undone right away.
    @ObservationIgnored private var attempts: [String: Date] = [:]
    /// A scan asked for while a background refresh held the store.
    @ObservationIgnored private var scanRequested = false
    @ObservationIgnored private var reportedScanProblem = false
    /// The running scan's entry in `attempts`; the current network may already be another one.
    @ObservationIgnored private var scanKey: String?
    /// Devices remembered before the running scan. Live updates never hide these.
    @ObservationIgnored private var rememberedIDs: Set<UUID> = []
    /// The store keeps bookkeeping per running scan, so a foreground scan must not overlap a background one.
    @ObservationIgnored private var isRefreshing = false

    init(services: NetworkServices, store: DataStore, defaults: UserDefaults, isDemo: Bool) {
        self.services = services
        self.store = store
        self.defaults = defaults
        self.isDemo = isDemo
    }

    // MARK: Lifecycle

    /// Call when the app comes to the foreground. Safe to call repeatedly.
    func activate() {
        if monitorTask == nil {
            let changes = services.networkInfo.changes()
            monitorTask = Task { [weak self] in
                await self?.reload()
                for await info in changes {
                    guard !Task.isCancelled else { break }
                    await self?.apply(info)
                }
            }
        }
        if repeatTask == nil {
            repeatTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(10))
                    guard !Task.isCancelled else { break }
                    self?.repeatScanIfDue()
                }
            }
        }
        // The user may just have allowed local network access in Settings or in the system alert.
        if scanState == .failed(.localNetworkDenied) { startScan() }
    }

    /// Call when the app goes to the background.
    func deactivate() {
        monitorTask?.cancel()
        monitorTask = nil
        repeatTask?.cancel()
        repeatTask = nil
        interruptScan()
    }

    func scheduleBackgroundRefresh() {
        guard !isDemo else { return }
        BackgroundRefresh.schedule(enabled: defaults.bool(forKey: AppSettings.backgroundRefresh))
    }

    private func apply(_ info: NetworkInfo?) async {
        let usable = Self.scannable(info)
        let changed = usable?.subnet != network?.subnet || usable?.gateway != network?.gateway
        network = usable
        hasCheckedNetwork = true
        if changed { interruptScan() }
        guard let usable else {
            scanState = .idle
            return
        }
        if changed {
            scanState = .idle
            do {
                let opened = try await store.openNetwork(usable, at: .now)
                guard network?.subnet == usable.subnet, network?.gateway == usable.gateway else { return }
                profile = opened
                await reload()
            } catch {
                reportScanProblem()
                return
            }
        }
        guard !Task.isCancelled else { return }
        if isDue(after: Self.recentScan) { startScan() }
    }

    private static func scannable(_ info: NetworkInfo?) -> NetworkInfo? {
        guard let info, info.kind == .wifi || info.kind == .wired else { return nil }
        return info
    }

    private func repeatScanIfDue() {
        let minutes = defaults.integer(forKey: AppSettings.autoScanMinutes)
        guard minutes > 0, isDue(after: Double(minutes) * 60) else { return }
        startScan()
    }

    private static func key(_ network: NetworkInfo) -> String {
        "\(network.subnet) \(network.gateway?.description ?? "-")"
    }

    /// Counts both finished scans and attempts that were stopped or failed.
    private func isDue(after interval: TimeInterval) -> Bool {
        guard let network else { return false }
        let last = max(attempts[Self.key(network)] ?? .distantPast, lastScan ?? .distantPast)
        return Date.now.timeIntervalSince(last) >= interval
    }

    // MARK: Scanning

    func startScan() {
        guard scanTask == nil, let network else { return }
        if isRefreshing {
            scanRequested = true
            scanState = .scanning(0)
            return
        }
        scanGeneration += 1
        let generation = scanGeneration
        scanKey = Self.key(network)
        attempts[Self.key(network)] = .now
        scanState = .scanning(0)
        scanTask = Task { [weak self] in
            await self?.runScan(network, generation: generation)
        }
    }

    /// Stopped by the user.
    func stopScan() {
        if scanRequested {
            scanRequested = false
            scanState = .idle
        }
        guard let task = scanTask else { return }
        task.cancel()
        scanTask = nil
        scanGeneration += 1
        scanState = .idle
        // The list holds live updates; show what the store kept of them.
        Task { await reload() }
    }

    /// Stopped by the app itself, so the scan is still owed.
    private func interruptScan() {
        if scanTask != nil, let scanKey { attempts[scanKey] = nil }
        stopScan()
    }

    private func runScan(_ network: NetworkInfo, generation: Int) async {
        defer {
            if generation == scanGeneration { scanTask = nil }
        }
        do {
            let opened = try await store.openNetwork(network, at: .now)
            guard generation == scanGeneration else { return }
            if profile?.id != opened.id {
                profile = opened
                await reload()
            }
            guard generation == scanGeneration else { return }
            rememberedIDs = Set(devices.map(\.id))
            var seen: Set<IPv4> = []
            var answered = false
            // Also retries what was open before, so a closed service disappears after its port left the list.
            let recorded = Dictionary(devices.map { ($0.ip, $0.observation.openPorts) }) { $0.union($1) }
            let options = ScanOptions(ports: scanPorts, recheckedPorts: recorded.filter { !$0.value.isEmpty })
            for try await event in services.scanner.scan(network, options: options) {
                guard generation == scanGeneration else { return }
                switch event {
                case .progress(let value):
                    scanState = .scanning(min(max(value, 0), 1))
                case .observed(let observation):
                    seen.insert(observation.ip)
                    answered = answered || Self.isEvidence(observation, localIP: network.localIP)
                    let device = try await store.record(observation, in: opened.id, at: .now)
                    guard generation == scanGeneration else { return }
                    showScanned(device)
                case .dnsServerSilent, .dnsServerDenied:
                    // Only remote scans send it.
                    break
                }
            }
            // A cancelled stream ends without an error; finishing it would mark unseen devices offline.
            guard generation == scanGeneration, !Task.isCancelled else { return }
            // Without any answer the scan was probably blocked; finishing would mark everyone offline.
            var changes: [NetworkEvent] = []
            if answered { changes = try await store.finishScan(in: opened.id, seen: seen, at: .now) }
            await reload()
            if generation == scanGeneration { scanState = answered ? .idle : .unanswered }
            await notify(changes, in: opened.id)
        } catch is CancellationError {
            if generation == scanGeneration { scanState = .idle }
        } catch let error as NetworkToolError {
            guard generation == scanGeneration else { return }
            scanState = .failed(error)
            await reload()
        } catch {
            // The scanner only throws NetworkToolError, so anything else came from the store.
            guard generation == scanGeneration else { return }
            scanState = .idle
            reportScanProblem()
        }
    }

    /// A provisional entry at this address may turn out to be a known device that moved.
    private func showScanned(_ device: Device) {
        devices.removeAll { $0.id != device.id && $0.ip == device.ip && !rememberedIDs.contains($0.id) }
        upsert(device)
    }

    /// The gateway is listed even when nothing answered, so presence alone proves nothing.
    private static func isEvidence(_ observation: DeviceObservation, localIP: IPv4) -> Bool {
        !observation.isSelf && observation.ip != localIP
            && (observation.latency != nil || !observation.services.isEmpty || !observation.openPorts.isEmpty)
    }

    private func notify(_ changes: [NetworkEvent], in networkID: UUID) async {
        guard !changes.isEmpty else { return }
        let known = await store.devices(in: networkID)
        await Notifier.post(changes, devices: known,
                            newDevices: defaults.bool(forKey: AppSettings.notifyNewDevices),
                            presence: defaults.bool(forKey: AppSettings.notifyPresence))
    }

    private func reportScanProblem() {
        guard !reportedScanProblem else { return }
        reportedScanProblem = true
        storageProblem = .scan
    }

    private func upsert(_ device: Device) {
        if let index = devices.firstIndex(where: { $0.id == device.id }) {
            devices[index] = device
        } else {
            devices.append(device)
        }
    }

    // MARK: Background

    /// Short presence scan run by the system; returns quietly whenever there is nothing safe to record.
    func backgroundRefresh() async {
        guard !isDemo else { return }
        scheduleBackgroundRefresh()
        guard defaults.bool(forKey: AppSettings.onboardingDone), defaults.bool(forKey: AppSettings.backgroundRefresh),
              scanTask == nil, !isRefreshing else { return }
        isRefreshing = true
        defer { finishRefresh() }
        guard let info = Self.scannable(await services.networkInfo.currentNetwork()) else { return }
        do {
            let opened = try await store.openNetwork(info, at: .now)
            var seen: Set<IPv4> = []
            var answered = false
            for try await event in services.scanner.scan(info, options: .presenceOnly) {
                if case .observed(let observation) = event {
                    seen.insert(observation.ip)
                    answered = answered || Self.isEvidence(observation, localIP: info.localIP)
                    _ = try await store.record(observation, in: opened.id, at: .now)
                }
            }
            guard !Task.isCancelled, answered else { return }
            let changes = try await store.finishScan(in: opened.id, seen: seen, at: .now)
            await notify(changes, in: opened.id)
            if profile?.id == opened.id {
                await reload()
                // An older "no answer" or error no longer describes the network.
                if !scanRequested { scanState = .idle }
            }
        } catch {
            // Nothing to show in the background; the next foreground scan reports problems.
        }
    }

    private func finishRefresh() {
        isRefreshing = false
        let requested = scanRequested
        scanRequested = false
        if requested { scanState = .idle }
        // The app may have come to the foreground meanwhile.
        if monitorTask != nil, requested || isDue(after: Self.recentScan) { startScan() }
    }

    // MARK: Stored data

    func reload() async {
        let startID = profile?.id
        let networks = await store.networks()
        let current: NetworkProfile?
        if let id = profile?.id, let match = networks.first(where: { $0.id == id }) {
            current = match
        } else if network == nil {
            current = networks.max { ($0.lastScan ?? $0.firstSeen) < ($1.lastScan ?? $1.firstSeen) }
        } else {
            current = nil
        }
        guard profile?.id == startID else { return }
        guard let current else {
            profile = nil
            devices = []
            events = []
            lastScan = nil
            return
        }
        let storedDevices = await store.devices(in: current.id)
        let storedEvents = await store.events(in: current.id)
        // Another network may have taken over while the store was answering.
        guard profile?.id == startID else { return }
        profile = current
        devices = storedDevices
        events = storedEvents
        lastScan = current.lastScan
    }

    /// false when the change could not be stored.
    @discardableResult
    func save(_ d: Device) async -> Bool {
        do {
            guard try await store.save(d) else {
                storageProblem = .deviceGone
                await reload()
                return false
            }
            if d.networkID == profile?.id { upsert(d) }
            return true
        } catch {
            storageProblem = .change
            return false
        }
    }

    func delete(_ d: Device) async {
        do {
            try await store.deleteDevice(d.id)
            devices.removeAll { $0.id == d.id }
        } catch {
            storageProblem = .change
        }
    }

    /// Devices of a first scan are never "new": there is nothing to compare them with.
    func isNew(_ d: Device) -> Bool {
        !d.isKnown && profile?.lastScan != nil
    }

    func markAllKnown() async {
        for device in devices where !device.isKnown {
            var known = device
            known.isKnown = true
            guard await save(known) else { break }
        }
    }

    func renameNetwork(_ id: UUID, to name: String?) async {
        do {
            try await store.renameNetwork(id, to: name)
            await reload()
        } catch {
            storageProblem = .change
        }
    }

    func deleteNetwork(_ id: UUID) async {
        if profile?.id == id { interruptScan() }
        do {
            try await store.deleteNetwork(id)
            await reload()
        } catch {
            storageProblem = .change
        }
    }

    func eraseAll() async {
        interruptScan()
        do {
            try await store.eraseAll()
            attempts = [:]
            scanState = .idle
            await reload()
        } catch {
            storageProblem = .change
        }
    }
}
