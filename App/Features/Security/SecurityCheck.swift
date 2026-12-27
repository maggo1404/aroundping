import AroundPingCore
import SwiftUI

/// Scans the online devices for risky ports and audits the router.
@Observable final class SecurityCheck {
    struct Report {
        var networkID: UUID?
        var date: Date
        var audit: RouterAudit?
        var routerError: NetworkToolError?
        var checkedDevices: Int
        var failedDevices: Int
        var findings: [SecurityFinding]
    }

    private nonisolated struct PortResult: Sendable {
        var open: Set<UInt16> = []
        /// Ports with a finished probe; only their stored state may be replaced.
        var probed: Set<UInt16> = []
        var responded = false
        var failed = false
    }

    let run = ToolRun()
    private(set) var completed = 0
    private(set) var total = 0
    private(set) var report: Report?
    private(set) var networkChanged = false

    func start(_ model: AppModel) {
        completed = 0
        total = 0
        report = nil
        networkChanged = false
        run.start {
            try await self.check(model)
        }
    }

    private func check(_ model: AppModel) async throws {
        // Stored addresses may belong to another network, so never probe them without this one.
        guard let network = model.network else { throw NetworkToolError.noLocalNetwork }
        let networkID = model.profile?.id
        let targets = model.devices.filter { $0.isOnline && !$0.observation.isSelf }
        let scanner = model.services.portScanner
        let store = model.store
        let ports = PortCatalog.security(including: model.scanPorts)
        total = targets.count
        var failed = 0
        var moved = false
        func hasMoved() -> Bool {
            model.network?.subnet != network.subnet || model.network?.gateway != network.gateway
        }

        await withTaskGroup(of: (UUID, PortResult).self) { group in
            var waiting = targets.makeIterator()
            for _ in 0..<4 {
                guard let device = waiting.next() else { break }
                group.addTask { [id = device.id, ip = device.ip] in (id, await Self.probe(ip, ports: ports, with: scanner)) }
            }
            for await (id, result) in group {
                // On another network the same addresses are other devices.
                if moved || hasMoved() {
                    moved = true
                    group.cancelAll()
                    continue
                }
                // Whatever was probed before a cancellation is still valid and gets stored.
                if result.responded && !result.probed.isEmpty {
                    _ = try? await store.recordPorts(open: result.open, probed: result.probed, for: id)
                }
                if Task.isCancelled { continue }
                completed += 1
                if result.failed || !result.responded { failed += 1 }
                if let device = waiting.next() {
                    group.addTask { [id = device.id, ip = device.ip] in (id, await Self.probe(ip, ports: ports, with: scanner)) }
                }
            }
        }
        await model.reload()
        try Task.checkCancellation()
        if moved || hasMoved() {
            networkChanged = true
            return
        }

        var audit: RouterAudit?
        var routerError: NetworkToolError?
        if let gateway = network.gateway {
            do {
                audit = try await model.services.routerAudit.audit(gateway: gateway)
            } catch {
                routerError = error as? NetworkToolError ?? .system(code: 0)
            }
        }
        try Task.checkCancellation()
        if hasMoved() {
            networkChanged = true
            return
        }
        report = Report(networkID: networkID, date: .now, audit: audit, routerError: routerError,
                        checkedDevices: targets.count - failed, failedDevices: failed,
                        findings: SecurityAssessor.assess(devices: model.devices, audit: audit))
    }

    private nonisolated static func probe(_ ip: IPv4, ports: [UInt16],
                                          with scanner: any PortScanning) async -> PortResult {
        var result = PortResult()
        var finished = false
        do {
            for try await step in scanner.scan(host: ip.description, ports: ports, timeout: 1) {
                if Task.isCancelled { break }
                if let port = step.openPort { result.open.insert(port) }
                finished = step.completed >= step.total
                result.responded = step.hostResponded
            }
        } catch {
            result.failed = true
        }
        // Progress does not name closed ports, so an unfinished scan only vouches for the open ones.
        result.probed = finished ? Set(ports) : result.open
        return result
    }
}
