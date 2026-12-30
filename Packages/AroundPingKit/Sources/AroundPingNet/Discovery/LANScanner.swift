import AroundPingCore
import Foundation
import Synchronization

/// Finds the devices of the local network and collects evidence about them.
public struct LANScanner: NetworkScanning {
    private let makeProbes: @Sendable () -> ScanProbes
    private let timing: ScanTiming
    private let remoteTiming: ScanTiming
    private let memory = DenialMemory()
    /// Advances with every identification pass. Starts anywhere, as most app launches see only one scan.
    private let turns = Counter(startingAt: Int.random(in: 0..<4))

    /// Ports that tell whether a host that ignores ping is there, most common first.
    static let presencePorts: [UInt16] = [80, 443, 62078, 445, 22, 7000, 8080]
    /// For routed networks, where sleeping phones and speakers are rare but servers and Windows PCs are not.
    static let remotePresencePorts: [UInt16] = [80, 443, 445, 22, 3389, 8080]
    static let webPorts: [UInt16] = [80, 443, 8080, 8443, 5000, 8000]
    /// Together with Bonjour this stays well below the 256 descriptors of an iOS process.
    private static let concurrency = 64

    public init() {
        self.init(timing: ScanTiming()) { ScanProbes.live() }
    }

    init(timing: ScanTiming, remoteTiming: ScanTiming = .remote, makeProbes: @escaping @Sendable () -> ScanProbes) {
        self.timing = timing
        self.remoteTiming = remoteTiming
        self.makeProbes = makeProbes
    }

    public func scan(_ network: NetworkInfo, options: ScanOptions) -> AsyncThrowingStream<ScanEvent, any Error> {
        stream { try await run(network, options: options, emit: $0) }
    }

    public func scanRemote(_ subnet: Subnet, dnsServer: String?,
                           options: ScanOptions) -> AsyncThrowingStream<ScanEvent, any Error> {
        stream { try await runRemote(subnet, dnsServer: dnsServer, options: options, emit: $0) }
    }

    private func stream(
        _ work: @escaping @Sendable (@escaping @Sendable (ScanEvent) -> Void) async throws -> Void
    ) -> AsyncThrowingStream<ScanEvent, any Error> {
        DescriptorLimit.raise
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await work { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// What one scan looks at, and how.
    private struct Area: Sendable {
        var subnet: Subnet
        var own: Set<IPv4>
        /// Nil for remote networks.
        var router: IPv4?
        var targets: [IPv4]
        var presencePorts: [UInt16]
        var timing: ScanTiming
        var naming: HostIdentifier.Naming
    }

    private func run(_ network: NetworkInfo, options: ScanOptions,
                     emit: @escaping @Sendable (ScanEvent) -> Void) async throws {
        guard network.kind != .cellular else { throw NetworkToolError.noLocalNetwork }
        let probes = makeProbes()
        defer { probes.close() }
        let store = EvidenceStore(gateway: network.gateway, own: [network.localIP], emit: emit)
        let limiter = DiscoveryLimiter(Self.concurrency)
        let hosts = HostPlan.hosts(in: network.subnet, around: network.localIP, maximumHosts: options.maximumHosts)

        await store.progress(0)
        await store.update(network.localIP, answered: false)

        // The router is probed even when a large subnet was cut and left it out.
        var targets = hosts.filter { $0 != network.localIP }
        let router = network.gateway.flatMap { $0 != network.localIP && network.subnet.contains($0) ? $0 : nil }
        if let router, !targets.contains(router) { targets.append(router) }

        let area = Area(
            subnet: network.subnet, own: [network.localIP],
            router: network.gateway.flatMap { $0 != network.localIP ? $0 : nil }, targets: targets,
            presencePorts: Self.presencePorts, timing: timing,
            naming: .link(resolver: network.gateway ?? network.dnsServers.lazy.compactMap { IPv4($0) }
                .first { $0.isLocalNetworkAddress }))

        var bonjour = probes.bonjour()
        defer { bonjour.cancel() }
        var verdict = try await access(probes, to: router ?? targets.first, gateway: router)
        // Browsers that were refused stay silent, so they are replaced once access exists.
        if verdict == .granted || bonjour.permission() == .denied {
            bonjour.cancel()
            bonjour = probes.bonjour()
        }

        var passes = 0
        while true {
            passes += 1
            try await pass(area, options: options, bonjour: bonjour, probes: probes, store: store, limiter: limiter)
            if await store.remoteHostAnswered { break }
            // The prompt may only have appeared during the scan, whatever the browsers reported.
            verdict = try await access(probes, to: router ?? targets.first, gateway: router)
            guard verdict == .granted, passes == 1 else { break }
            bonjour.cancel()
            bonjour = probes.bonjour()
            await store.repeatScan()
        }
        // The browsers were renewed when access seemed to exist; still refused and nobody there means refused.
        if bonjour.permission() == .denied, await !store.remoteHostAnswered {
            memory.set(true)
            throw NetworkToolError.localNetworkDenied
        }
        memory.set(false)
        await store.progress(1)
    }

    private func runRemote(_ subnet: Subnet, dnsServer: String?, options: ScanOptions,
                           emit: @escaping @Sendable (ScanEvent) -> Void) async throws {
        guard case .success = RemoteRange.parse(subnet.description) else { throw NetworkToolError.invalidInput }
        let probes = makeProbes()
        defer { probes.close() }
        let interfaces = probes.interfaces()
        let attached = interfaces.filter(\.isLANCandidate).compactMap(\.subnet)
        guard !attached.isEmpty || LocalNetwork.hasConnection(interfaces) else { throw NetworkToolError.offline }
        // A carrier's address on the cellular interface may look like one of the range without belonging to it.
        let own = Set(interfaces.filter { $0.isUp && !$0.isLoopback && !$0.name.hasPrefix("pdp_ip") }
            .compactMap(\.ipv4).filter(subnet.contains))
        let targets = HostPlan.hosts(in: subnet, around: own.min() ?? subnet.network, maximumHosts: options.maximumHosts)
            .filter { !own.contains($0) }
        // Only a directly connected network needs the local network permission. Elsewhere silence is just silence.
        let witness = targets.first { ip in attached.contains { $0.contains(ip) } }

        let store = EvidenceStore(gateway: nil, own: own, mayRepeat: witness != nil, emit: emit)
        let limiter = DiscoveryLimiter(Self.concurrency)
        await store.progress(0)
        for ip in own.sorted() { await store.update(ip, answered: false) }

        let entered = dnsServer.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        var server: String?
        if let entered, options.identifiesDevices { server = await probes.resolveServer(entered) }
        try Task.checkCancellation()
        let timing = remoteTiming
        let lookups = ReverseLookups(unusable: entered != nil && server == nil) { [server] ip in
            await probes.reverse(ip, server, timing.dnsTimeout)
        }
        let area = Area(subnet: subnet, own: own, router: nil, targets: targets,
                        presencePorts: Self.remotePresencePorts, timing: timing, naming: .routed(lookups))

        _ = try await access(probes, to: witness, gateway: nil)
        var passes = 0
        while true {
            passes += 1
            try await pass(area, options: options, bonjour: nil, probes: probes, store: store, limiter: limiter)
            if witness == nil { break }
            if await store.remoteHostAnswered { break }
            // The prompt may only have appeared during the scan.
            guard try await access(probes, to: witness, gateway: nil) == .granted, passes == 1 else { break }
            await store.repeatScan()
        }
        if witness != nil { memory.set(false) }
        if entered != nil, options.identifiesDevices, await store.addresses.contains(where: { !own.contains($0) }) {
            if await lookups.serverIsDenied {
                emit(.dnsServerDenied)
            } else if await lookups.serverIsSilent {
                emit(.dnsServerSilent)
            }
        }
        await store.progress(1)
    }

    /// Throws when iOS refuses the local network.
    private func access(_ probes: ScanProbes, to destination: IPv4?, gateway: IPv4?) async throws -> LocalAccess.Verdict {
        guard let destination else { return .reachable }
        let patience = memory.denied ? timing.deniedPatience : timing.promptPatience
        let verdict = try await probes.confirmAccess(destination, gateway, patience)
        try Task.checkCancellation()
        guard verdict != .denied else {
            memory.set(true)
            throw NetworkToolError.localNetworkDenied
        }
        return verdict
    }

    private func pass(_ area: Area, options: ScanOptions, bonjour: BonjourHandle?, probes: ScanProbes,
                      store: EvidenceStore, limiter: DiscoveryLimiter) async throws {
        let timing = area.timing
        let blocks = Double(max(1, (area.targets.count + 255) / 256))
        let start = ContinuousClock.now
        let presenceEnd = start + .seconds(min(timing.presenceBudget * blocks, timing.presenceCap))
        let presenceShare = options.identifiesDevices ? 0.5 : 0.95

        async let browsing: Void = collect(bonjour?.hits, into: store, subnet: area.subnet)

        await sweep(area, probes: probes, store: store, share: presenceShare)
        try Task.checkCancellation()
        await probePresence(area, probes: probes, store: store, limiter: limiter, deadline: presenceEnd,
                            from: presenceShare * 0.3, to: presenceShare * 0.95)
        try Task.checkCancellation()

        if let bonjour {
            let browseEnd = start + .seconds(timing.browseDuration)
            if ContinuousClock.now < browseEnd { try await Task.sleep(until: browseEnd, clock: .continuous) }
            await bonjour.finish()
        }
        await browsing
        await store.progress(presenceShare)

        if options.identifiesDevices {
            await identify(area, options: options, probes: probes, store: store, limiter: limiter, from: presenceShare)
        }
        try Task.checkCancellation()
    }

    private func collect(_ hits: AsyncStream<BonjourHit>?, into store: EvidenceStore, subnet: Subnet) async {
        guard let hits else { return }
        for await hit in hits where subnet.contains(hit.ip) {
            await store.update(hit.ip) { observation in
                let service = hit.service
                guard observation.services.count < 64,
                      !observation.services.contains(where: { $0.type == service.type && $0.name == service.name })
                else { return }
                observation.services.append(service)
                if let mac = BonjourEvidence.mac(from: observation.services), observation.netbiosName == nil {
                    observation.mac = mac
                }
            }
        }
    }

    private func sweep(_ area: Area, probes: ScanProbes, store: EvidenceStore, share: Double) async {
        let targets = area.targets
        let wanted = Set(targets)
        var answered = 0
        for await (ip, latency) in probes.sweep(targets, area.timing.pingTimeout) where wanted.contains(ip) {
            await store.update(ip) { $0.latency = $0.latency ?? latency }
            answered += 1
            await store.progress(share * 0.3 * Double(answered) / Double(max(targets.count, 1)))
        }
        await store.progress(share * 0.3)
    }

    private func probePresence(_ area: Area, probes: ScanProbes, store: EvidenceStore,
                               limiter: DiscoveryLimiter, deadline: ContinuousClock.Instant,
                               from: Double, to: Double) async {
        let targets = area.targets
        let router = area.router
        var silent: [IPv4] = []
        for ip in targets {
            if await store.observation(ip)?.latency == nil { silent.append(ip) }
        }
        // Port by port, so that the common ports reach every host even when time runs out.
        var jobs = area.presencePorts.flatMap { port in silent.map { (ip: $0, port: port) } }
        // A router that filters everything else usually still serves DNS.
        if let router, silent.contains(router) { jobs.insert((ip: router, port: 53), at: 0) }
        let total = jobs.count
        let alive = AliveSet()
        let done = Counter()
        let timeout = area.timing.tcpTimeout
        await discoveryForEach(jobs, width: Self.concurrency) { job in
            if ContinuousClock.now < deadline, !alive.contains(job.ip) {
                let outcome = await limiter.run { await probes.tcp(job.ip, job.port, timeout) }
                // A cancelled probe also reports no answer.
                if let outcome, !Task.isCancelled {
                    if outcome != .noAnswer { alive.insert(job.ip) }
                    await store.probed(job.ip, [(job.port, outcome)])
                }
            }
            await store.progress(from + (to - from) * Double(done.next()) / Double(max(total, 1)))
        }
    }

    /// Names first for every host, then the slower port probes, so that a short budget still names devices.
    private func identify(_ area: Area, options: ScanOptions, probes: ScanProbes, store: EvidenceStore,
                          limiter: DiscoveryLimiter, from: Double) async {
        let timing = area.timing
        // A silent router is still asked: it may answer UDP only.
        var found = await store.addresses.filter { !area.own.contains($0) }
        if let router = area.router, !found.contains(router) { found.insert(router, at: 0) }
        let hosts = Self.turned(found, router: area.router, turn: turns.next())
        let rounds = Self.rounds(for: options.ports)
        // A long port list earns more time per host, within the same cap. Devices that answer are done far sooner.
        let listed = Set(rounds.joined())
        // Ports remembered as open at one address, so that a closed service is noticed after it left the list.
        let rechecks = Dictionary(uniqueKeysWithValues: hosts.map { ip in
            let extra = (options.recheckedPorts[ip] ?? []).subtracting(listed).subtracting([0])
            return (ip, Array(extra.sorted().prefix(Self.maximumRecheckedPorts)))
        })
        let size = Double(Self.roundSize)
        let shares = Double(hosts.count) * max(1, Double(listed.count) / size)
            + Double(rechecks.values.reduce(0) { $0 + $1.count }) / size
        let budget = min(timing.identificationBudget + timing.identificationPerHost * shares,
                         max(timing.identificationCap, timing.identificationBudget))
        let routed = if case .routed = area.naming { true } else { false }
        let total = max(hosts.count * ((routed ? 2 : 1) + rounds.count), 1)
        let done = Counter()
        let step: @Sendable () async -> Void = {
            await store.progress(from + (0.98 - from) * Double(done.next()) / Double(total))
        }
        func makeIdentifier(for seconds: TimeInterval) -> HostIdentifier {
            HostIdentifier(probes: probes, store: store, limiter: limiter, deadline: ContinuousClock.now + .seconds(seconds),
                           naming: area.naming, timing: timing)
        }
        // With a time limit of its own: the first lookup may sit behind the local network prompt, and that wait
        // must not be taken from the time for everything else.
        if routed {
            let lookups = makeIdentifier(for: timing.dnsPassBudget)
            await discoveryForEach(hosts, width: 24) { ip in
                await lookups.reverseDNS(ip)
                await step()
            }
        }
        let identifier = makeIdentifier(for: budget)
        let askNames: @Sendable (IPv4) async -> Void = { ip in
            await identifier.names(ip)
            await step()
        }
        let probePorts: @Sendable (Int, [UInt16]) async -> Void = { index, round in
            await discoveryForEach(hosts, width: 24) { ip in
                // Rechecks go with the first round: they are the ones most likely to matter.
                await identifier.ports(ip, index == 0 ? round + (rechecks[ip] ?? []) : round)
                if index == 0 { await identifier.web(ip) }
                await step()
            }
        }
        // One round after the other across all hosts: when time runs out, later ports are dropped before earlier ones.
        // On a large network even the first round can be cut short, so the starting host changes from scan to scan.
        var later = Array(rounds.enumerated())
        // Across routers most UDP questions run into their timeout. On a large range that would use up all the time,
        // so the quick DNS names and the first ports of every host come before them.
        if routed {
            let first = later.removeFirst()
            await probePorts(first.offset, first.element)
        }
        await discoveryForEach(hosts, width: 24, askNames)
        for (index, round) in later {
            await probePorts(index, round)
        }
    }

    /// The router stays first; the others start a quarter further on with every scan.
    static func turned(_ hosts: [IPv4], router: IPv4?, turn: Int) -> [IPv4] {
        var others = hosts.filter { $0 != router }
        if !others.isEmpty {
            let start = turn % 4 * ((others.count + 3) / 4) % others.count
            others = Array(others[start...] + others[..<start])
        }
        return hosts.filter { $0 == router } + others
    }

    private static let roundSize = 25
    static let maximumRecheckedPorts = 100

    /// The user's list in portions, web ports first so that the first round can already read page titles.
    /// Never empty: web pages found while looking for the host are read even without any listed port.
    static func rounds(for ports: [UInt16]) -> [[UInt16]] {
        var seen: Set<UInt16> = [0]
        let unique = Array(ports.filter { seen.insert($0).inserted }.prefix(PortCatalog.maximumScanPorts))
        let ordered = unique.filter(webPorts.contains) + unique.filter(PortCatalog.quick.contains).filter { !webPorts.contains($0) }
            + unique.filter { !webPorts.contains($0) && !PortCatalog.quick.contains($0) }
        guard !ordered.isEmpty else { return [[]] }
        return stride(from: 0, to: ordered.count, by: roundSize).map {
            Array(ordered[$0..<min($0 + roundSize, ordered.count)])
        }
    }
}

private final class DenialMemory: Sendable {
    private let value = Mutex(false)
    var denied: Bool { value.withLock { $0 } }
    func set(_ denied: Bool) { value.withLock { $0 = denied } }
}

private final class AliveSet: Sendable {
    private let value = Mutex<Set<IPv4>>([])
    func contains(_ ip: IPv4) -> Bool { value.withLock { $0.contains(ip) } }
    func insert(_ ip: IPv4) { value.withLock { _ = $0.insert(ip) } }
}

private final class Counter: Sendable {
    private let value: Mutex<Int>
    init(startingAt start: Int = 0) { value = Mutex(start) }
    func next() -> Int {
        value.withLock {
            $0 += 1
            return $0
        }
    }
}
