import AroundPingCore
import Foundation

/// The questions asked to one live host to find out what it is.
struct HostIdentifier: Sendable {
    let probes: ScanProbes
    let store: EvidenceStore
    let limiter: DiscoveryLimiter
    let deadline: ContinuousClock.Instant
    let naming: Naming
    let timing: ScanTiming

    enum Naming: Sendable {
        /// The router's DNS server knows the names it handed out by DHCP.
        case link(resolver: IPv4?)
        /// Across routers: names come from a DNS server, and multicast DNS responders ignore off-link queries.
        case routed(ReverseLookups)
    }

    /// The cheap questions: who are you?
    /// Routed scans ask for DNS names beforehand, see `reverseDNS`.
    func names(_ ip: IPv4) async {
        async let dns: Void = linkReverseDNS(ip)
        async let mdns: Void = multicastName(ip)
        async let netbios: Void = netBIOS(ip)
        async let upnp: Void = ssdp(ip)
        _ = await (dns, mdns, netbios, upnp)
    }

    private func bounded<T: Sendable>(_ body: @Sendable () async -> T?) async -> T? {
        let deadline = deadline
        return await limiter.run { ContinuousClock.now < deadline ? await body() : nil }
    }

    private func udp(_ ip: IPv4, _ port: UInt16, _ payload: [UInt8], timeout: TimeInterval) async -> [UInt8]? {
        let probes = probes
        return await bounded { await probes.udp(ip, port, payload, timeout) }
    }

    private func pointerName(of ip: IPv4, server: IPv4, port: UInt16, unicastResponse: Bool) async -> String? {
        let id = UInt16.random(in: 1...UInt16.max)
        guard let name = DNSMessage.reverseName(for: ip.description),
              let query = DNSMessage.query(id: id, name: name, type: .ptr, unicastResponse: unicastResponse),
              let bytes = await udp(server, port, query, timeout: 1),
              let message = DNSMessage(parsing: bytes), message.isResponse, message.id == id,
              let value = message.answers.first(where: { $0.type == .ptr })?.value
        else { return nil }
        return Self.hostName(fromPointer: value)
    }

    static func hostName(fromPointer value: String) -> String? {
        var value = value
        if value.hasSuffix(".") { value.removeLast() }
        return value.isEmpty || value.hasSuffix(".arpa") ? nil : String(value.prefix(255))
    }

    private func linkReverseDNS(_ ip: IPv4) async {
        if case .link = naming { await reverseDNS(ip) }
    }

    func reverseDNS(_ ip: IPv4) async {
        let found: String?
        switch naming {
        case .link(let resolver):
            guard let resolver else { return }
            found = await pointerName(of: ip, server: resolver, port: 53, unicastResponse: false)
        case .routed(let lookups):
            found = await bounded { await lookups.name(of: ip) }
        }
        guard let name = found else { return }
        await store.update(ip) { $0.reverseDNSName = name }
    }

    private func multicastName(_ ip: IPv4) async {
        guard case .link = naming,
              let name = await pointerName(of: ip, server: ip, port: 5353, unicastResponse: true) else { return }
        await store.update(ip) { $0.mdnsName = name }
    }

    private func netBIOS(_ ip: IPv4) async {
        let request = NetBIOS.statusRequest(id: .random(in: 1...UInt16.max))
        guard let bytes = await udp(ip, NetBIOS.port, request, timeout: timing.netbiosTimeout), let status = NetBIOS.parseStatus(bytes)
        else { return }
        await store.update(ip) {
            $0.netbiosName = status.name
            $0.mac = status.mac ?? $0.mac
        }
    }

    private func ssdp(_ ip: IPv4) async {
        guard let bytes = await udp(ip, SSDP.port, SSDP.searchRequest(host: ip), timeout: timing.ssdpTimeout),
              let location = SSDP.parse(bytes)?.location, SSDP.isTrusted(location, device: ip)
        else { return }
        let probes = probes
        let patience = timing.httpTimeout
        guard let response = await bounded({ await probes.get(location, ip, UPnPXML.maximumBytes, patience) }),
              response.status == 200,
              let description = UPnPXML.description(from: response.body, location: location)
        else { return }
        await store.update(ip) { $0.upnp = description }
    }

    /// What do you serve?
    func ports(_ ip: IPv4, _ ports: [UInt16]) async {
        let known = await store.observation(ip)?.openPorts ?? []
        typealias Probe = (port: UInt16, outcome: TCPProbe.Outcome)
        // Published in one go, so that a round does not mean an update per port.
        let results = await withTaskGroup(of: Probe?.self) { group in
            for port in ports where !known.contains(port) {
                group.addTask {
                    let probes = probes
                    let patience = timing.identifyTCPTimeout
                    guard let outcome = await bounded({ await probes.tcp(ip, port, patience) }), !Task.isCancelled
                    else { return nil }
                    return (port, outcome)
                }
            }
            return await group.reduce(into: [Probe]()) { results, result in
                if let result { results.append(result) }
            }
        }
        await store.probed(ip, results)
    }

    func web(_ ip: IPv4) async {
        let open = await store.observation(ip)?.openPorts ?? []
        // Only known web ports: sending a request to a raw printing port would print it.
        for port in LANScanner.webPorts.filter(open.contains).prefix(2) {
            let scheme = port == 443 || port == 8443 ? "https" : "http"
            guard let url = URL(string: "\(scheme)://\(ip):\(port)/") else { continue }
            let probes = probes
            let patience = timing.httpTimeout
            guard let response = await bounded({ await probes.get(url, ip, HTMLTitle.maximumBytes, patience) })
            else { continue }
            let server = response.server.map { String($0.prefix(128)) }
            // Error pages only say "404 Not Found", which is no name for a device.
            let title = response.status == 200 || response.status == 401
                ? HTMLTitle.extract(from: response.body, contentType: response.contentType) : nil
            await store.update(ip) {
                $0.httpServer = $0.httpServer ?? server
                $0.httpTitle = $0.httpTitle ?? title
            }
            if title != nil { return }
        }
    }
}

/// Reverse lookups of one remote scan. A server that never replies is soon left alone, so that it costs no time.
actor ReverseLookups {
    private static let patience = 8
    /// What the user entered could not be turned into an address.
    private let unusable: Bool
    private let ask: @Sendable (IPv4) async -> ReverseAnswer
    private var replied = false
    private var unanswered = 0
    private(set) var serverIsDenied = false

    init(unusable: Bool = false, ask: @escaping @Sendable (IPv4) async -> ReverseAnswer) {
        self.unusable = unusable
        self.ask = ask
    }

    func name(of ip: IPv4) async -> String? {
        guard !unusable, !serverIsDenied, replied || unanswered < Self.patience else { return nil }
        let answer = await ask(ip)
        // A cancelled lookup says nothing about the server.
        guard !Task.isCancelled else { return nil }
        switch answer {
        case .name(let name):
            replied = true
            return name
        case .noName:
            replied = true
        case .silent:
            unanswered += 1
        case .denied:
            serverIsDenied = true
        case .skipped:
            break
        }
        return nil
    }

    var serverIsSilent: Bool { unusable || (!replied && unanswered > 0) }
}
