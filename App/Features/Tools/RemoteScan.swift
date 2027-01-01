import AroundPingCore
import Foundation
import Observation

/// One scan of a network the iPhone is not part of. Its results never reach the device list, the history or
/// notifications, and they are stored only once the user saves them.
@Observable final class RemoteScan {
    let run = ToolRun()
    /// What the current or last run found, sorted by address.
    private(set) var found: [Device] = []
    /// The saved scan these results belong to.
    private(set) var saved: SavedRemoteScan?
    private(set) var subnet: Subnet?
    private(set) var dnsServer: String?
    private(set) var progress = 0.0
    private(set) var dnsServerSilent = false
    private(set) var dnsServerDenied = false
    private(set) var isComplete = false
    private(set) var stoppedInBackground = false
    /// A scan was started here; a reopened saved scan has none yet.
    private(set) var hasRun = false
    /// The last run of a saved scan found nothing to go by, so the stored results are as before.
    private(set) var leftUnchanged = false
    /// Counts writes to the store, for lists that show them.
    private(set) var revision = 0
    /// The run has results that were not handed to the store yet.
    private var isUnmerged = false
    /// Merges the store has not answered yet.
    private var pendingMerges = 0
    private var finished = Date.now
    private var model: AppModel?
    /// `Device` wants a network; this one is never a stored network.
    private var networkID = UUID()

    init(saved: SavedRemoteScan? = nil) {
        self.saved = saved
        subnet = saved?.subnet
        dnsServer = saved?.dnsServer
    }

    // The screen owns the scan in @State, so popping it releases the object and ends the scan here.
    // Not in onDisappear: that also runs when a result or another tab only covers the screen.
    isolated deinit {
        run.stop()
    }

    /// The stored results once there are any. While they are being updated, additions show up at once.
    var devices: [Device] {
        guard let saved else { return found }
        guard run.isRunning || pendingMerges > 0 else { return saved.devices }
        let known = Set(saved.devices.map(\.ip))
        return (saved.devices + found.filter { !known.contains($0.ip) }).sorted { $0.ip < $1.ip }
    }

    /// The iPhone is listed when its own address lies in the range, which says nothing about the network.
    var nobodyElseAnswered: Bool {
        hasRun && isComplete && !run.isRunning && found.allSatisfy(\.observation.isSelf)
    }

    func start(_ subnet: Subnet, dnsServer: String?, model: AppModel) {
        // Another range or server is another scan; the same one updates the saved results.
        if let saved, saved.subnet != subnet || saved.dnsServer != dnsServer { self.saved = nil }
        self.model = model
        self.subnet = subnet
        self.dnsServer = dnsServer
        networkID = UUID()
        found = []
        progress = 0
        dnsServerSilent = false
        dnsServerDenied = false
        isComplete = false
        stoppedInBackground = false
        leftUnchanged = false
        hasRun = true
        isUnmerged = true
        let scanner = model.services.scanner
        let options = ScanOptions(ports: model.scanPorts)
        // Weak, and held strongly only while one event is handled, so that nothing but the screen keeps the scan alive.
        run.start { [weak self] in
            do {
                for try await event in scanner.scanRemote(subnet, dnsServer: dnsServer, options: options) {
                    guard let self, !Task.isCancelled else { return }
                    switch event {
                    case .progress(let value): self.progress = min(max(value, 0), 1)
                    case .observed(let observation): self.add(observation)
                    case .dnsServerSilent: self.dnsServerSilent = true
                    case .dnsServerDenied: self.dnsServerDenied = true
                    }
                }
            } catch {
                if !Task.isCancelled { self?.finish() }
                throw error
            }
            if !Task.isCancelled {
                self?.isComplete = true
                self?.finish()
            }
        }
    }

    func stop() {
        guard run.isRunning else { return }
        run.stop()
        finish()
    }

    func stopForBackground() {
        guard run.isRunning else { return }
        stoppedInBackground = true
        stop()
    }

    /// Why an ended scan is not complete.
    var interruption: LocalizedStringResource {
        stoppedInBackground
            ? LocalizedStringResource("Stopped because the app went to the background. The results are incomplete.")
            : LocalizedStringResource("Stopped before the scan was complete.")
    }

    /// Keeps the results, as a new saved scan or as an update of the one with the same range and DNS server.
    func save(name: String) async {
        guard let subnet, let model else { return }
        let server = dnsServer, devices = found, complete = isComplete, date = finished
        let store = model.store
        var record: SavedRemoteScan
        do {
            let existing = await store.savedScans().first { $0.subnet == subnet && $0.dnsServer == server }
            if let existing,
               let merged = try await store.mergeSavedScan(existing.id, found: devices, isComplete: complete, at: date) {
                record = merged
                if !name.isEmpty {
                    try await store.renameSavedScan(merged.id, to: name)
                    record.name = name
                }
            } else {
                record = SavedRemoteScan(name: name.isEmpty ? nil : name, subnet: subnet, dnsServer: server,
                                         created: date, updated: date, isComplete: complete, devices: devices)
                try await store.save(record)
            }
        } catch {
            model.storageProblem = .change
            return
        }
        // A scan of something else may have started meanwhile.
        if self.subnet == subnet && dnsServer == server {
            saved = record
            // The stored scan was updated after this run.
            if record.updated > date { forgetRun() }
        }
        revision += 1
    }

    /// Follows renaming, deleting and updating done elsewhere.
    func refresh(from records: [SavedRemoteScan]) {
        // While a merge is on its way, its result is what counts.
        guard !run.isRunning, pendingMerges == 0, let current = saved else { return }
        guard let record = records.first(where: { $0.id == current.id }) else {
            saved = nil
            return
        }
        if record.updated >= current.updated {
            saved = record
            if record.updated > current.updated { forgetRun() }
        } else {
            saved?.name = record.name
        }
    }

    /// What the last run here had to say is outdated once the saved scan was updated elsewhere.
    private func forgetRun() {
        guard !run.isRunning else { return }
        hasRun = false
        leftUnchanged = false
        dnsServerSilent = false
        dnsServerDenied = false
        run.clearError()
    }

    /// A run ended: by itself, with an error or stopped.
    private func finish() {
        guard isUnmerged else { return }
        isUnmerged = false
        finished = .now
        guard let id = saved?.id, let model else { return }
        // No answer at all says more about the connection than about the devices.
        if found.allSatisfy(\.observation.isSelf) {
            leftUnchanged = true
            // The stored scan may have been updated or deleted elsewhere during the run.
            revision += 1
            return
        }
        let devices = found, complete = isComplete, date = finished
        pendingMerges += 1
        // The store merges into what it holds, which may be newer than what is shown here.
        Task {
            defer { pendingMerges -= 1 }
            do {
                let record = try await model.store.mergeSavedScan(id, found: devices, isComplete: complete, at: date)
                // nil: deleted meanwhile, and it stays deleted.
                if saved?.id == id { saved = record }
                revision += 1
            } catch {
                model.storageProblem = .change
            }
        }
    }

    /// Each observation of an address replaces the previous one.
    private func add(_ observation: DeviceObservation) {
        var device = Device(networkID: networkID, observation: observation,
                            identity: DeviceClassifier.identify(observation), firstSeen: .now, lastSeen: .now)
        if let index = found.firstIndex(where: { $0.ip == observation.ip }) {
            device.id = found[index].id
            found[index] = device
        } else {
            found.insert(device, at: found.firstIndex { $0.ip > observation.ip } ?? found.endIndex)
        }
    }
}
