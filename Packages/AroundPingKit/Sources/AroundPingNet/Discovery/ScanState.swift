import AroundPingCore
import Foundation

/// Merges the evidence about each address and publishes every change, in order.
actor EvidenceStore {
    private let gateway: IPv4?
    /// The phone's own addresses inside the scanned range.
    private let own: Set<IPv4>
    /// Whether a silent pass may be followed by another one.
    private let mayRepeat: Bool
    private let emit: @Sendable (ScanEvent) -> Void
    private var observations: [IPv4: DeviceObservation] = [:]
    private var fraction = -1.0
    /// Where a repeated scan starts.
    private var base = 0.0
    private var alive: Set<IPv4> = []
    /// Timeouts say something about a port only once its host is known to be there.
    private var timedOut: [IPv4: Set<UInt16>] = [:]
    private(set) var remoteHostAnswered = false

    init(gateway: IPv4?, own: Set<IPv4>, mayRepeat: Bool = true, emit: @escaping @Sendable (ScanEvent) -> Void) {
        self.gateway = gateway
        self.own = own
        self.mayRepeat = mayRepeat
        self.emit = emit
    }

    func update(_ ip: IPv4, answered: Bool = true, _ change: @Sendable (inout DeviceObservation) -> Void = { _ in }) {
        if answered {
            alive.insert(ip)
            if !own.contains(ip) { remoteHostAnswered = true }
        }
        let old = observations[ip]
        var observation = old ?? DeviceObservation(ip: ip, isGateway: ip == gateway, isSelf: own.contains(ip))
        change(&observation)
        if alive.contains(ip) { observation.probedPorts.formUnion(timedOut[ip] ?? []) }
        guard observation != old else { return }
        observations[ip] = observation
        emit(.observed(observation))
    }

    /// Records finished TCP probes of one address. Probes that were skipped or cancelled must not be passed in.
    func probed(_ ip: IPv4, _ results: [(port: UInt16, outcome: TCPProbe.Outcome)]) {
        var open: Set<UInt16> = []
        var refused: Set<UInt16> = []
        var latency: TimeInterval?
        for (port, outcome) in results {
            switch outcome {
            case .open(let time):
                open.insert(port)
                latency = latency ?? time
            case .refused(let time):
                refused.insert(port)
                latency = latency ?? time
            case .noAnswer:
                timedOut[ip, default: []].insert(port)
            }
        }
        let answered = !open.isEmpty || !refused.isEmpty
        // Timeouts alone must not make an address appear.
        guard answered || alive.contains(ip) else { return }
        update(ip, answered: answered) { [open, refused, latency] in
            $0.latency = $0.latency ?? latency
            $0.openPorts.formUnion(open)
            $0.probedPorts.formUnion(open.union(refused))
        }
    }

    /// The next pass fills what is left of the bar.
    func repeatScan() { base = max(fraction, 0) }

    /// Never goes backwards.
    func progress(_ value: Double) {
        var value = min(max(value, 0), 1)
        if value < 1 {
            if base > 0 {
                value = base + (1 - base) * value
            } else if mayRepeat, !remoteHostAnswered {
                // Until someone answers, the scan may have to be repeated: leave room for that.
                value *= 0.5
            }
        }
        guard value > fraction, value - fraction >= 0.005 || value == 1 else { return }
        fraction = value
        emit(.progress(value))
    }

    func observation(_ ip: IPv4) -> DeviceObservation? { observations[ip] }

    /// Hosts that showed some sign of life, plus the phone itself.
    var addresses: [IPv4] { observations.keys.sorted() }
}
