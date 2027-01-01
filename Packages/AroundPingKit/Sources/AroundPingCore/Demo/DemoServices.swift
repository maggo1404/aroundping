import Foundation

extension NetworkServices {
    /// A believable home network without any traffic. Each access returns fresh services.
    public static var demo: NetworkServices {
        NetworkServices(
            networkInfo: DemoNetworkInfo(), scanner: DemoScanner(), pinger: DemoPinger(), tracer: DemoTracer(),
            portScanner: DemoPortScanner(), dns: DemoResolver(), wakeOnLAN: DemoWaker(), speedTest: DemoSpeedTest(),
            internet: DemoInternet(), routerAudit: DemoRouterAudit())
    }
}

private func demoStream<Element: Sendable>(
    _ work: @escaping @Sendable (AsyncThrowingStream<Element, any Error>.Continuation) async throws -> Void
) -> AsyncThrowingStream<Element, any Error> {
    AsyncThrowingStream { continuation in
        let task = Task {
            do {
                try await work(continuation)
                continuation.finish()
            } catch is CancellationError {
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
    }
}

private func pause(_ seconds: TimeInterval) async throws {
    try await Task.sleep(for: .seconds(seconds))
}

private func checkedHost(_ host: String) throws -> String {
    let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { throw NetworkToolError.invalidInput }
    if trimmed.lowercased().hasSuffix(".invalid") { throw NetworkToolError.hostNotFound(trimmed) }
    return trimmed
}

private struct DemoNetworkInfo: NetworkInfoProviding {
    func currentNetwork() async -> NetworkInfo? { DemoHome.network }
    func changes() -> AsyncStream<NetworkInfo?> {
        // Stays open: the path never changes, but the stream must not look finished.
        AsyncStream { $0.yield(DemoHome.network) }
    }
    func currentTransport() async -> NetworkInfo.Kind? { .wifi }
    func pathInterfaces() async -> [String] { [DemoHome.network.interface] }
}

private actor DemoScanCounter {
    private var scans = 0
    func next() -> Int {
        scans += 1
        return scans
    }

    private var scanned: Set<Subnet> = []
    /// Whether the range was scanned before.
    func repeats(_ subnet: Subnet) -> Bool { !scanned.insert(subnet).inserted }
}

private struct DemoScanner: NetworkScanning {
    private let counter = DemoScanCounter()

    func scan(_ network: NetworkInfo, options: ScanOptions) -> AsyncThrowingStream<ScanEvent, any Error> {
        demoStream { continuation in
            let number = await counter.next()
            let devices = number > 1 ? DemoHome.devices + [DemoHome.stranger] : DemoHome.devices
            try await publish(devices, options: options, to: continuation)
        }
    }

    func scanRemote(_ subnet: Subnet, dnsServer: String?,
                    options: ScanOptions) -> AsyncThrowingStream<ScanEvent, any Error> {
        demoStream { continuation in
            guard case .success = RemoteRange.parse(subnet.description) else { throw NetworkToolError.invalidInput }
            let silent = dnsServer?.trimmingCharacters(in: .whitespacesAndNewlines) == "192.0.2.1"
            var devices = await counter.repeats(subnet)
                ? DemoRemote.changedDevices(in: subnet) : DemoRemote.devices(in: subnet)
            if silent {
                for index in devices.indices {
                    devices[index].reverseDNSName = nil
                    devices[index].netbiosName = nil
                }
            }
            // One range is slow, so that a UI test can leave the screen while the scan runs.
            let duration = subnet == DemoRemote.slowRange ? DemoRemote.slowDuration : nil
            try await publish(devices, options: options, over: duration, to: continuation)
            if silent, options.identifiesDevices { continuation.yield(.dnsServerSilent) }
        }
    }

    /// Presence first, details afterwards. With a `duration`, the same is spread evenly over that time.
    private func publish(_ devices: [DeviceObservation], options: ScanOptions, over duration: TimeInterval? = nil,
                         to continuation: AsyncThrowingStream<ScanEvent, any Error>.Continuation) async throws {
        let found = devices.map { device in
            DeviceObservation(ip: device.ip, latency: device.latency, isGateway: device.isGateway, isSelf: device.isSelf)
        }
        let detailed = devices.map { device in
            var full = device
            if !options.identifiesDevices {
                full.openPorts = []
                full.httpServer = nil
                full.httpTitle = nil
                full.upnp = nil
            } else {
                // Like a real scan: only the listed ports are tried.
                let listed = Set(options.ports.prefix(PortCatalog.maximumScanPorts))
                    .union((options.recheckedPorts[device.ip] ?? []).sorted().prefix(100))
                full.openPorts = device.openPorts.intersection(listed)
                full.probedPorts = listed
            }
            return full
        }
        let observations = found + detailed
        guard let duration else {
            for (index, observation) in observations.enumerated() {
                try await pause(0.1)
                continuation.yield(.observed(observation))
                continuation.yield(.progress(Double(index + 1) / Double(observations.count)))
            }
            return
        }
        let ticks = 90
        var next = 0
        for tick in 0...ticks {
            while next < observations.count, next * ticks / observations.count <= tick {
                continuation.yield(.observed(observations[next]))
                next += 1
            }
            continuation.yield(.progress(Double(tick) / Double(ticks)))
            if tick < ticks { try await pause(duration / Double(ticks)) }
        }
    }
}

private struct DemoPinger: Pinging {
    func ping(host: String, count: Int?, interval: TimeInterval, timeout: TimeInterval) -> AsyncThrowingStream<PingReply, any Error> {
        demoStream { continuation in
            let host = try checkedHost(host)
            let device = DemoHome.device(at: host)
            let address = device?.ip.description ?? (IPv4(host) != nil ? host : "93.184.215.14")
            let base = device?.latency ?? 0.018
            var sequence = 0
            while count.map({ sequence < $0 }) ?? true {
                if sequence > 0 { try await pause(min(max(interval, 0.05), 60)) }
                try Task.checkCancellation()
                let wobble = Double((sequence * 7) % 5) * 0.0006
                let outcome: PingReply.Outcome = sequence % 17 == 11 ? .timeout : .reply(latency: base + wobble)
                continuation.yield(PingReply(sequence: sequence, address: address, outcome: outcome))
                sequence += 1
            }
        }
    }
}

private struct DemoTracer: Tracerouting {
    func trace(host: String, maximumHops: Int) -> AsyncThrowingStream<TracerouteHop, any Error> {
        demoStream { continuation in
            let host = try checkedHost(host)
            let destination = DemoHome.device(at: host)?.ip.description ?? (IPv4(host) != nil ? host : "93.184.215.14")
            var path: [(String?, String?, TimeInterval)] = []
            if let local = IPv4(destination), DemoHome.network.subnet.contains(local) {
                path = [(destination, DemoHome.device(at: destination)?.mdnsName, 0.006)]
            } else {
                path = [("192.168.178.1", "fritz.box", 0.002), ("198.51.100.1", "bras.example.net", 0.009),
                        ("198.51.100.65", "core1.example.net", 0.012), (nil, nil, 0),
                        ("203.0.113.9", "peering.example.net", 0.016), (destination, host == destination ? nil : host, 0.019)]
            }
            for (index, hop) in path.prefix(max(maximumHops, 0)).enumerated() {
                try await pause(0.25)
                continuation.yield(TracerouteHop(
                    ttl: index + 1, address: hop.0, hostname: hop.1,
                    latencies: hop.0 == nil ? [] : [hop.2, hop.2 * 1.1, hop.2 * 0.95],
                    isDestination: index == path.count - 1))
            }
        }
    }
}

private struct DemoPortScanner: PortScanning {
    func scan(host: String, ports: [UInt16], timeout: TimeInterval) -> AsyncThrowingStream<PortScanProgress, any Error> {
        demoStream { continuation in
            let open = DemoHome.device(at: try checkedHost(host))?.openPorts ?? [80, 443]
            let batch = max(ports.count / 100, 1)
            for (index, port) in ports.enumerated() {
                if index % batch == 0 { try await pause(0.01) }
                // Every demo host answers: a closed port refuses the connection.
                continuation.yield(PortScanProgress(completed: index + 1, total: ports.count,
                                                    openPort: open.contains(port) ? port : nil, hostResponded: true))
            }
        }
    }

    func scan(range: AddressRange, ports: [UInt16],
              timeout: TimeInterval) -> AsyncThrowingStream<RangePortScanProgress, any Error> {
        demoStream { continuation in
            let total = range.count * ports.count
            guard total <= AddressRange.maximumProbes, !ports.contains(0) else { throw NetworkToolError.invalidInput }
            let hosts = range.addresses.map { ($0, Self.device(at: $0)) }
            let batch = max(total / 100, 1)
            var completed = 0
            for port in ports {
                for (ip, device) in hosts {
                    if completed % batch == 0 { try await pause(0.01) }
                    completed += 1
                    continuation.yield(RangePortScanProgress(
                        completed: completed, total: total, ip: ip, port: port,
                        isOpen: device?.openPorts.contains(port) == true, answered: device != nil))
                }
            }
        }
    }

    /// The home network, and elsewhere what a remote scan of the surrounding /24 shows.
    private static func device(at ip: IPv4) -> DeviceObservation? {
        if DemoHome.network.subnet.contains(ip) { return DemoHome.devices.first { $0.ip == ip } }
        return DemoRemote.devices(in: Subnet(containing: ip, prefix: 24)).first { $0.ip == ip }
    }
}

private struct DemoResolver: DNSResolving {
    func query(_ name: String, type: DNSRecordType, server: String?) async throws -> DNSAnswer {
        let name = try checkedHost(name)
        try await pause(0.15)
        let values: [String]
        switch type {
        case .a: values = [DemoHome.device(at: name)?.ip.description ?? "93.184.215.14"]
        case .aaaa: values = ["2001:db8::15"]
        case .ns: values = ["ns1.example.net", "ns2.example.net"]
        case .cname: values = ["edge.example.net"]
        case .soa: values = ["ns1.example.net hostmaster.example.net 2026122401 7200 3600 1209600 300"]
        case .ptr:
            let device = DemoHome.device(at: name)
            values = [device?.mdnsName ?? device?.reverseDNSName ?? "host.example.net"]
        case .mx: values = ["10 mail.example.net"]
        case .txt: values = ["v=spf1 -all"]
        case .srv: values = ["0 5 443 service.example.net"]
        case .caa: values = ["0 issue \"ca.example.net\""]
        }
        let owner = type == .ptr ? DNSMessage.reverseName(for: name) ?? name : name
        return DNSAnswer(server: server ?? "192.168.178.1", duration: 0.012,
                         records: values.map { DNSRecord(name: owner, type: type, ttl: 300, value: $0) })
    }
}

private struct DemoWaker: WakeOnLANSending {
    func wake(_ mac: MACAddress, subnet: Subnet, lastKnownIP: IPv4?) async throws -> WakeOnLANResult {
        try await pause(0.2)
        // What an iPhone without the multicast entitlement gets.
        return .unicastOnly
    }
}

private struct DemoSpeedTest: SpeedTesting {
    func run(kind: NetworkInfo.Kind) -> AsyncThrowingStream<SpeedTestEvent, any Error> {
        demoStream { continuation in
            try await pause(0.3)
            continuation.yield(.latency(0.014, jitter: 0.002))
            let shape = [0.35, 0.62, 0.8, 0.93, 1.04, 0.98, 1.02, 0.99, 1.01, 1.0]
            for (step, factor) in shape.enumerated() {
                try await pause(0.2)
                continuation.yield(.downloading(bitsPerSecond: 232e6 * factor, progress: Double(step + 1) / 10))
            }
            for (step, factor) in shape.enumerated() {
                try await pause(0.2)
                continuation.yield(.uploading(bitsPerSecond: 41e6 * factor, progress: Double(step + 1) / 10))
            }
            continuation.yield(.finished(SpeedTestResult(
                date: Date(), download: 232e6, upload: 41e6, latency: 0.014, jitter: 0.002, kind: kind,
                provider: "Beispielnetz", serverLocation: "FRA")))
        }
    }
}

private struct DemoInternet: InternetChecking {
    func publicAddresses() async throws -> PublicAddresses {
        try await pause(0.3)
        // As with real lookups: only the preferred, dual-stack one comes with provider details.
        return PublicAddresses(
            v4: PublicIPInfo(ip: "203.0.113.42", countryCode: "DE"),
            v6: PublicIPInfo(ip: "2001:db8:4f2a:1c00::42", provider: "Beispielnetz", asn: 64500,
                             city: "Frankfurt am Main", countryCode: "DE"),
            primary: .v6)
    }

    func checkConnectivity(gateway: IPv4?) -> AsyncStream<ConnectivityCheck> {
        AsyncStream { continuation in
            let task = Task {
                for (index, target) in ConnectivityCheck.Target.allCases.enumerated() {
                    do { try await pause(0.15) } catch { break }
                    continuation.yield(ConnectivityCheck(target: target, latency: 0.002 + Double(index) * 0.004, isReachable: true))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

private struct DemoRouterAudit: RouterAuditing {
    func audit(gateway: IPv4) async throws -> RouterAudit {
        try await pause(0.5)
        return RouterAudit(openPorts: [53, 80, 443], portMappings: [
            PortMapping(externalPort: 8443, internalPort: 5001, internalClient: DemoHome.ip(40).description,
                        transport: "TCP", label: "DiskStation"),
            PortMapping(externalPort: 51413, internalPort: 51413, internalClient: DemoHome.ip(21).description,
                        transport: "UDP", label: "Transmission"),
        ])
    }
}
