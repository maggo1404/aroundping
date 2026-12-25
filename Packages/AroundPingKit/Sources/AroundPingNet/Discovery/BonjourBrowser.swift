import AroundPingCore
import Foundation
import Synchronization

enum LocalNetworkPermission: Sendable { case unknown, granted, denied }

/// A running Bonjour browse. Injected into the scanner so that it can be tested without Network.framework.
struct BonjourHandle: Sendable {
    var permission: @Sendable () -> LocalNetworkPermission
    var hits: AsyncStream<BonjourHit>
    /// Stops browsing; `hits` finishes once pending resolutions are done.
    var finish: @Sendable () async -> Void
    /// Stops everything at once.
    var cancel: @Sendable () -> Void

    static var unavailable: BonjourHandle {
        BonjourHandle(permission: { .granted }, hits: AsyncStream { $0.finish() }, finish: {}, cancel: {})
    }

    static func start() -> BonjourHandle {
        #if canImport(Network)
        let (stream, continuation) = AsyncStream.makeStream(of: BonjourHit.self)
        let states = BrowserStates()
        let engine = BonjourEngine(output: continuation, states: states)
        let startTask = Task { await engine.start() }
        return BonjourHandle(
            permission: { states.permission },
            hits: stream,
            finish: {
                await startTask.value
                await engine.finish()
            },
            cancel: { Task { await startTask.value; await engine.stop() } })
        #else
        return .unavailable
        #endif
    }
}

#if canImport(Network)
import Network

/// Updated synchronously from the browser queue so that quick state changes cannot be reordered.
private final class BrowserStates: Sendable {
    private let state = Mutex<(ready: Set<Int>, denied: Set<Int>)>(([], []))

    var permission: LocalNetworkPermission {
        state.withLock { !$0.denied.isEmpty ? .denied : $0.ready.isEmpty ? .unknown : .granted }
    }

    func update(_ index: Int, _ newState: NWBrowser.State) {
        state.withLock { state in
            switch newState {
            case .ready:
                state.ready.insert(index)
                state.denied.remove(index)
            case .waiting(let error), .failed(let error):
                // kDNSServiceErr_PolicyDenied
                if case .dns(let code) = error, code == -65570 { state.denied.insert(index) }
            default:
                break
            }
        }
    }
}

private actor BonjourEngine {
    private struct Candidate: Sendable {
        var endpoint: NWEndpoint
        var type: String
        var name: String
        var txt: [String: String]
    }

    private static let width = 8
    private static let maximumServices = 512

    private let output: AsyncStream<BonjourHit>.Continuation
    private let states: BrowserStates
    private let queue = DispatchQueue(label: "aroundping.bonjour")
    private var browsers: [NWBrowser] = []
    private var seen: Set<String> = []
    private var waiting: [Candidate] = []
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var nextTask = 0
    private var correlator = BonjourCorrelator()
    private var finishing = false

    init(output: AsyncStream<BonjourHit>.Continuation, states: BrowserStates) {
        self.output = output
        self.states = states
    }

    func start() {
        guard !finishing else { return }
        for (index, type) in BonjourCatalog.types.enumerated() {
            let parameters = NWParameters()
            parameters.prohibitedInterfaceTypes = [.cellular]
            let browser = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: nil), using: parameters)
            let states = states
            browser.stateUpdateHandler = { states.update(index, $0) }
            browser.browseResultsChangedHandler = { [weak self] results, _ in
                guard let self else { return }
                Task { await self.found(results, type: type) }
            }
            browser.start(queue: queue)
            browsers.append(browser)
        }
    }

    private func found(_ results: Set<NWBrowser.Result>, type: String) {
        guard !finishing else { return }
        for result in results {
            guard case .service(let name, _, _, _) = result.endpoint, seen.count < Self.maximumServices,
                  seen.insert("\(type)|\(name)").inserted else { continue }
            var txt: [String: String] = [:]
            if case .bonjour(let record) = result.metadata { txt = BonjourEvidence.bounded(record.dictionary) }
            let candidate = Candidate(endpoint: result.endpoint, type: type, name: String(name.prefix(128)), txt: txt)
            if type == BonjourCatalog.deviceInfo {
                let service = DiscoveredService(type: type, name: candidate.name, txt: txt)
                for hit in correlator.deviceInfo(service) { output.yield(hit) }
            } else {
                waiting.append(candidate)
            }
        }
        pump()
    }

    private func pump() {
        while tasks.count < Self.width, !waiting.isEmpty {
            let candidate = waiting.removeFirst()
            let id = nextTask
            nextTask += 1
            tasks[id] = Task {
                let address = await Self.resolve(candidate.endpoint, isUDP: candidate.type.hasSuffix("._udp"))
                self.resolved(id, candidate, address)
            }
        }
    }

    private func resolved(_ id: Int, _ candidate: Candidate, _ address: (ip: IPv4, port: UInt16)?) {
        tasks[id] = nil
        if let address {
            let service = DiscoveredService(type: candidate.type, name: candidate.name, port: address.port, txt: candidate.txt)
            for hit in correlator.resolved(BonjourHit(ip: address.ip, service: service)) { output.yield(hit) }
        }
        pump()
    }

    func finish() async {
        finishing = true
        cancelBrowsers()
        // Bounded drain: a long queue must not stall the scan.
        let limit = ContinuousClock.now + .seconds(2)
        while !tasks.isEmpty, ContinuousClock.now < limit, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(50))
        }
        stop()
    }

    func stop() {
        finishing = true
        cancelBrowsers()
        waiting.removeAll()
        for task in tasks.values { task.cancel() }
        output.finish()
    }

    private func cancelBrowsers() {
        for browser in browsers { browser.cancel() }
        browsers.removeAll()
    }

    /// Network.framework resolves a service endpoint only as part of connecting, so connect and read the peer.
    private static func resolve(_ endpoint: NWEndpoint, isUDP: Bool) async -> (ip: IPv4, port: UInt16)? {
        let parameters: NWParameters = isUDP ? .udp : .tcp
        parameters.prohibitedInterfaceTypes = [.cellular]
        if let options = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            options.version = .v4
        }
        let connection = NWConnection(to: endpoint, using: parameters)
        let queue = DispatchQueue(label: "aroundping.bonjour.resolve")
        let once = ResolveOnce()
        let result = await discoveryDeadline(1.5) { () -> Resolved? in
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    once.store(continuation)
                    connection.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            once.resume(Self.peer(of: connection))
                        case .waiting:
                            // A refused port still tells the address.
                            if let address = Self.peer(of: connection) { once.resume(address) }
                        case .failed, .cancelled:
                            once.resume(nil)
                        default:
                            break
                        }
                    }
                    connection.start(queue: queue)
                    if Task.isCancelled { once.resume(nil) }
                }
            } onCancel: {
                once.resume(nil)
                connection.cancel()
            }
        }
        connection.stateUpdateHandler = nil
        connection.cancel()
        return result.map { ($0.ip, $0.port) }
    }

    private struct Resolved: Sendable {
        var ip: IPv4
        var port: UInt16
    }

    private static func peer(of connection: NWConnection) -> Resolved? {
        guard case .hostPort(let host, let port)? = connection.currentPath?.remoteEndpoint,
              case .ipv4(let address) = host, address.rawValue.count == 4 else { return nil }
        let value = address.rawValue.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return Resolved(ip: IPv4(rawValue: value), port: port.rawValue)
    }

    private final class ResolveOnce: Sendable {
        private let state = Mutex<(done: Bool, continuation: CheckedContinuation<Resolved?, Never>?)>((false, nil))

        func store(_ continuation: CheckedContinuation<Resolved?, Never>) {
            let resumeNow = state.withLock { state -> Bool in
                if state.done { return true }
                state.continuation = continuation
                return false
            }
            if resumeNow { continuation.resume(returning: nil) }
        }

        func resume(_ value: Resolved?) {
            let continuation = state.withLock { state -> CheckedContinuation<Resolved?, Never>? in
                defer { state = (true, nil) }
                return state.continuation
            }
            continuation?.resume(returning: value)
        }
    }
}
#endif
