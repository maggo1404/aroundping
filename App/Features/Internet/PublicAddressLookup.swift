import AroundPingCore
import Foundation
import Observation

/// The looked up public addresses. They are dropped as soon as the connection they belong to changes.
@Observable final class PublicAddressLookup {
    private struct Connection: Equatable {
        var transport: NetworkInfo.Kind?
        var network: NetworkInfo?
        /// Changes when a VPN goes on or off, which the two above do not show.
        var interfaces: [String]
    }

    let run = ToolRun()
    private(set) var addresses: PublicAddresses?
    private(set) var date: Date?
    private(set) var connectionChanged = false
    @ObservationIgnored private var watcher: Task<Void, Never>?

    func load(_ services: NetworkServices) {
        watcher?.cancel()
        addresses = nil
        date = nil
        connectionChanged = false
        let info = services.networkInfo
        let internet = services.internet
        run.start {
            let start = await Self.connection(info)
            if Task.isCancelled { return }
            self.watch(info, since: start)
            let result = try await internet.publicAddresses()
            let now = await Self.connection(info)
            if Task.isCancelled { return }
            guard now == start else { return self.discard() }
            self.addresses = result
            self.date = .now
        }
    }

    private static func connection(_ info: any NetworkInfoProviding) async -> Connection {
        Connection(transport: await info.currentTransport(), network: await info.currentNetwork(),
                   interfaces: await info.pathInterfaces())
    }

    private func watch(_ info: any NetworkInfoProviding, since start: Connection) {
        watcher = Task {
            // Every path update, also between Wi-Fi and mobile data, where there is no local network to compare.
            for await _ in info.changes() {
                let now = await Self.connection(info)
                if Task.isCancelled { return }
                if now != start { return discard() }
            }
        }
    }

    private func discard() {
        connectionChanged = addresses != nil || run.isRunning
        watcher?.cancel()
        run.stop()
        addresses = nil
        date = nil
    }
}
