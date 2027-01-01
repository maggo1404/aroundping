import AroundPingCore
import Foundation
import Observation

/// A port scan over many addresses. Steps are collected and shown a few times a second.
@Observable final class RangePortScan {
    struct Host: Identifiable, Hashable {
        var ip: IPv4
        /// Open ports, ascending.
        var ports: [UInt16]
        var id: IPv4 { ip }
    }

    let run = ToolRun()
    private(set) var range: AddressRange?
    /// Only those with open ports, sorted by address.
    private(set) var hosts: [Host] = []
    private(set) var answered = 0
    private(set) var completed = 0
    private(set) var total = 0
    /// A run that was replaced must not publish into the new one.
    private var generation = 0

    var isComplete: Bool { total > 0 && completed >= total }

    // Covering the screen, for instance with the scan of one host, must not end this one; leaving it does.
    isolated deinit {
        run.stop()
    }

    /// With `records`, open ports are noted on the devices of the current network.
    func start(_ range: AddressRange, ports: [UInt16], records: Bool, model: AppModel) {
        generation += 1
        let generation = generation
        self.range = range
        hosts = []
        answered = 0
        completed = 0
        total = 0
        let scanner = model.services.portScanner
        // Without the current network a stored address may belong to a different device.
        let network = model.network
        var known: [IPv4: UUID] = [:]
        if records, network != nil {
            for device in model.devices where range.contains(device.ip) { known[device.ip] = device.id }
        }
        run.start { [weak self] in
            var open: [IPv4: Set<UInt16>] = [:]
            var present = Set<IPv4>()
            var probed: [IPv4: Set<UInt16>] = [:]
            var step: RangePortScanProgress?
            var published = ContinuousClock.now
            @MainActor func publish() {
                guard let self, self.generation == generation, let step else { return }
                self.completed = step.completed
                self.total = step.total
                self.answered = present.count
                let hosts = open.map { Host(ip: $0.key, ports: $0.value.sorted()) }.sorted { $0.ip < $1.ip }
                if hosts != self.hosts { self.hosts = hosts }
                published = .now
            }
            var failure: (any Error)?
            do {
                for try await next in scanner.scan(range: range, ports: ports, timeout: 1) {
                    if Task.isCancelled { break }
                    let isFirst = step == nil
                    step = next
                    if next.isOpen { open[next.ip, default: []].insert(next.port) }
                    if next.answered { present.insert(next.ip) }
                    if known[next.ip] != nil { probed[next.ip, default: []].insert(next.port) }
                    if isFirst || published.duration(to: .now) > .milliseconds(250) { publish() }
                }
            } catch {
                failure = error
            }
            // Also after stopping: what was found stays on screen.
            publish()
            // The same address on a network joined mid-scan is another device.
            if model.network?.subnet == network?.subnet, model.network?.gateway == network?.gateway {
                var recorded = false
                for (ip, id) in known where present.contains(ip) {
                    guard let tried = probed[ip] else { continue }
                    _ = try? await model.store.recordPorts(open: open[ip] ?? [], probed: tried, for: id)
                    recorded = true
                }
                if recorded { await model.reload() }
            }
            if let failure { throw failure }
        }
    }
}
