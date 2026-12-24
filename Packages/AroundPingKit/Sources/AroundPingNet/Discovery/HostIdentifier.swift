import AroundPingCore
import Foundation

/// The questions asked to one live host to find out what it is.
struct HostIdentifier: Sendable {
    let probes: ScanProbes
    let store: EvidenceStore
    let limiter: DiscoveryLimiter
    let deadline: ContinuousClock.Instant
    /// The router's DNS server knows the names it handed out by DHCP.
    let resolver: IPv4?

    /// The cheap questions: who are you?
    func names(_ ip: IPv4) async {
        async let dns: Void = reverseDNS(ip)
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
              var value = message.answers.first(where: { $0.type == .ptr })?.value
        else { return nil }
        if value.hasSuffix(".") { value.removeLast() }
        return value.isEmpty || value.hasSuffix(".arpa") ? nil : String(value.prefix(255))
    }

    private func reverseDNS(_ ip: IPv4) async {
        guard let resolver, let name = await pointerName(of: ip, server: resolver, port: 53, unicastResponse: false)
        else { return }
        await store.update(ip) { $0.reverseDNSName = name }
    }

    private func multicastName(_ ip: IPv4) async {
        guard let name = await pointerName(of: ip, server: ip, port: 5353, unicastResponse: true) else { return }
        await store.update(ip) { $0.mdnsName = name }
    }

    private func netBIOS(_ ip: IPv4) async {
        let request = NetBIOS.statusRequest(id: .random(in: 1...UInt16.max))
        guard let bytes = await udp(ip, NetBIOS.port, request, timeout: 0.8), let status = NetBIOS.parseStatus(bytes)
        else { return }
        await store.update(ip) {
            $0.netbiosName = status.name
            $0.mac = status.mac ?? $0.mac
        }
    }

    private func ssdp(_ ip: IPv4) async {
        guard let bytes = await udp(ip, SSDP.port, SSDP.searchRequest(host: ip), timeout: 1.2),
              let location = SSDP.parse(bytes)?.location, SSDP.isTrusted(location, device: ip)
        else { return }
        let probes = probes
        guard let response = await bounded({ await probes.get(location, ip, UPnPXML.maximumBytes, 2) }),
              response.status == 200,
              let description = UPnPXML.description(from: response.body, location: location)
        else { return }
        await store.update(ip) { $0.upnp = description }
    }

    /// What do you serve?
    func ports(_ ip: IPv4) async {
        let known = await store.observation(ip)?.openPorts ?? []
        typealias Probe = (port: UInt16, outcome: TCPProbe.Outcome)
        // Published in one go, so that 25 ports do not mean 25 updates.
        let results = await withTaskGroup(of: Probe?.self) { group in
            for port in PortCatalog.quick where !known.contains(port) {
                group.addTask {
                    let probes = probes
                    guard let outcome = await bounded({ await probes.tcp(ip, port, 0.6) }), !Task.isCancelled
                    else { return nil }
                    return (port, outcome)
                }
            }
            return await group.reduce(into: [Probe]()) { results, result in
                if let result { results.append(result) }
            }
        }
        await store.probed(ip, results)
        await web(ip)
    }

    private func web(_ ip: IPv4) async {
        let open = await store.observation(ip)?.openPorts ?? []
        // Only known web ports: sending a request to a raw printing port would print it.
        for port in LANScanner.webPorts.filter(open.contains).prefix(2) {
            let scheme = port == 443 || port == 8443 ? "https" : "http"
            guard let url = URL(string: "\(scheme)://\(ip):\(port)/") else { continue }
            let probes = probes
            guard let response = await bounded({ await probes.get(url, ip, HTMLTitle.maximumBytes, 2) })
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
