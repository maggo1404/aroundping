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
    /// The run has results that are not in `saved` yet.
    private var isUnmerged = false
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
        guard run.isRunning else { return saved.devices }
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
        let existing = await model.store.savedScans().first { $0.subnet == subnet && $0.dnsServer == server }
        var record = existing?.updated(with: devices, isComplete: complete, at: date)
            ?? SavedRemoteScan(subnet: subnet, dnsServer: server, created: date, updated: date,
                               isComplete: complete, devices: devices)
        if !name.isEmpty { record.name = name }
        do {
            try await model.store.save(record)
        } catch {
            model.storageProblem = .change
            return
        }
        // A scan of something else may have started meanwhile.
        if self.subnet == subnet && dnsServer == server { saved = record }
        revision += 1
    }

    /// Follows renaming and deleting done in the list of saved scans.
    func refresh(from records: [SavedRemoteScan]) {
        guard !run.isRunning, let current = saved else { return }
        guard let record = records.first(where: { $0.id == current.id }) else {
            saved = nil
            return
        }
        if record.updated >= current.updated {
            saved = record
        } else {
            saved?.name = record.name
        }
    }

    /// A run ended: by itself, with an error or stopped.
    private func finish() {
        guard isUnmerged else { return }
        isUnmerged = false
        finished = .now
        guard let saved, let model else { return }
        // No answer at all says more about the connection than about the devices.
        if found.allSatisfy(\.observation.isSelf) {
            leftUnchanged = true
            return
        }
        let merged = saved.updated(with: found, isComplete: isComplete, at: finished)
        self.saved = merged
        Task {
            // Renamed or deleted meanwhile: keep the new name, and do not bring a deleted scan back.
            guard let current = await model.store.savedScans().first(where: { $0.id == merged.id }) else {
                if self.saved?.id == merged.id { self.saved = nil }
                return
            }
            var record = merged
            record.name = current.name
            if self.saved?.id == record.id { self.saved?.name = record.name }
            do {
                try await model.store.save(record)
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
