import AroundPingCore
import Foundation

#if canImport(Network)
import Network
#endif

public struct SystemNetworkInfo: NetworkInfoProviding {
    public init() {}

    /// What the path monitor knows beyond `getifaddrs`.
    struct PathHints: Sendable {
        /// Interface names in the system's order of preference.
        var preferred: [String] = []
        var kinds: [String: NetworkInfo.Kind] = [:]
        var gateways: [IPv4] = []
    }

    public func currentNetwork() async -> NetworkInfo? {
        #if canImport(Network)
        guard let path = await Self.currentPath() else { return nil }
        return await Self.network(for: path)
        #else
        return Self.build(interfaces: InterfaceAddress.all(), hints: Self.linuxHints(), dnsServers: Self.resolvConf())
        #endif
    }

    public func changes() -> AsyncStream<NetworkInfo?> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                #if canImport(Network)
                for await path in Self.paths() {
                    let info = await Self.network(for: path)
                    if Task.isCancelled { break }
                    continuation.yield(info)
                }
                #else
                var last: (info: NetworkInfo?, interfaces: [String])?
                while !Task.isCancelled {
                    let info = await currentNetwork()
                    // A VPN changes the interfaces only, and consumers must still hear of it.
                    let interfaces = await pathInterfaces()
                    if last.map({ $0.info != info || $0.interfaces != interfaces }) ?? true {
                        last = (info, interfaces)
                        continuation.yield(info)
                    }
                    try? await Task.sleep(for: .seconds(5))
                }
                #endif
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func currentTransport() async -> NetworkInfo.Kind? {
        #if canImport(Network)
        guard let path = await Self.currentPath(), path.status == .satisfied else { return nil }
        if path.usesInterfaceType(.wifi) { return .wifi }
        if path.usesInterfaceType(.wiredEthernet) { return .wired }
        if path.usesInterfaceType(.cellular) { return .cellular }
        return .other
        #else
        return await currentNetwork()?.kind
        #endif
    }

    public func pathInterfaces() async -> [String] {
        #if canImport(Network)
        // The path, not getifaddrs: iOS keeps utun interfaces of its own that exist without any VPN.
        guard let path = await Self.currentPath(), path.status == .satisfied else { return [] }
        // Behind the first one, only tunnels matter: mobile data on standby next to Wi-Fi is no change.
        return path.availableInterfaces.enumerated()
            .filter { $0.offset == 0 || $0.element.type == .other }
            .map(\.element.name)
        #else
        return Self.activeNames(InterfaceAddress.all(), preferred: Self.linuxHints().preferred)
        #endif
    }

    /// Stand-in for the path where there is no `Network` framework: the default route's interface first.
    static func activeNames(_ interfaces: [InterfaceAddress], preferred: [String]) -> [String] {
        guard LocalNetwork.hasConnection(interfaces) else { return [] }
        let up = Set(interfaces.filter { $0.isUp && !$0.isLoopback }.map(\.name))
        var seen: Set<String> = []
        let ordered = (preferred.filter(up.contains) + up.sorted()).filter { seen.insert($0).inserted }
        // As on iOS: the one in use, then tunnels only, so that a standby link coming or going changes nothing.
        let tunnels = Set(interfaces.filter { $0.isPointToPoint || $0.name.hasPrefix("tun") || $0.name.hasPrefix("wg") }
            .map(\.name))
        return ordered.enumerated().filter { $0.offset == 0 || tunnels.contains($0.element) }.map(\.element)
    }

    /// The local network among all interface addresses; nil when there is none.
    static func build(
        interfaces: [InterfaceAddress], hints: PathHints, dnsServers: [String], isDarwin: Bool = Sys.isDarwin
    ) -> NetworkInfo? {
        func rank(_ item: InterfaceAddress) -> (Int, Int, String) {
            // Self-assigned addresses (e.g. a USB link to a computer) only count if there is nothing else.
            let selfAssigned = item.ipv4.map { $0.rawValue >> 16 == 0xA9FE } ?? true
            return (selfAssigned ? 1 : 0, hints.preferred.firstIndex(of: item.name) ?? Int.max, item.name)
        }
        let candidates = interfaces.filter { $0.isLANCandidate && $0.subnet != nil }
        guard let chosen = candidates.min(by: { rank($0) < rank($1) }),
              let localIP = chosen.ipv4, let subnet = chosen.subnet else { return nil }
        let fallbackKind: NetworkInfo.Kind = if isDarwin {
            chosen.name == "en0" ? .wifi : .other
        } else {
            chosen.name.hasPrefix("wl") ? .wifi : .wired
        }
        let gateway = hints.gateways.first { subnet.contains($0) && $0 != localIP }
        return NetworkInfo(
            interface: chosen.name,
            kind: hints.kinds[chosen.name] ?? fallbackKind,
            localIP: localIP,
            subnet: subnet,
            gateway: gateway,
            // iOS offers no public API for the configured resolvers; the router forwards DNS in home networks.
            dnsServers: dnsServers.isEmpty ? gateway.map { [$0.description] } ?? [] : dnsServers,
            ipv6Addresses: interfaces.filter { $0.name == chosen.name }.compactMap(\.ipv6))
    }

    #if canImport(Network)
    /// Every path update until the consumer stops iterating, which cancels the monitor.
    private static func paths(requiring type: NWInterface.InterfaceType? = nil) -> AsyncStream<NWPath> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let monitor: NWPathMonitor
            if let type {
                monitor = NWPathMonitor(requiredInterfaceType: type)
            } else {
                monitor = NWPathMonitor()
            }
            monitor.pathUpdateHandler = { continuation.yield($0) }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "AroundPing.path"))
        }
    }

    private static func currentPath(requiring type: NWInterface.InterfaceType? = nil) async -> NWPath? {
        for await path in paths(requiring: type) { return path }
        return nil
    }

    private static func network(for path: NWPath) async -> NetworkInfo? {
        let interfaces = InterfaceAddress.all()
        var hints = PathHints()
        add(path, to: &hints)
        let first = build(interfaces: interfaces, hints: hints, dnsServers: [])
        guard first?.gateway == nil, first != nil else { return first }
        // With a VPN or with cellular as the default route, only a Wi-Fi specific path names the router.
        if let wifi = await currentPath(requiring: .wifi) { add(wifi, to: &hints) }
        return build(interfaces: interfaces, hints: hints, dnsServers: [])
    }

    private static func add(_ path: NWPath, to hints: inout PathHints) {
        for interface in path.availableInterfaces {
            let kind: NetworkInfo.Kind? = switch interface.type {
            case .wifi: .wifi
            case .wiredEthernet: .wired
            default: nil
            }
            guard let kind else { continue }
            hints.preferred.append(interface.name)
            hints.kinds[interface.name] = kind
        }
        for gateway in path.gateways {
            guard case .hostPort(let host, _) = gateway, case .ipv4(let address) = host else { continue }
            hints.gateways.append(IPv4(rawValue: address.rawValue.reduce(0) { $0 << 8 | UInt32($1) }))
        }
    }
    #else
    /// Default gateways from the kernel routing table, which lists addresses in host (little endian) order.
    private static func linuxHints() -> PathHints {
        var hints = PathHints()
        let table = (try? String(contentsOfFile: "/proc/net/route", encoding: .utf8)) ?? ""
        for line in table.split(separator: "\n").dropFirst() {
            let fields = line.split(separator: "\t")
            guard fields.count > 2, fields[1] == "00000000", let raw = UInt32(fields[2], radix: 16), raw != 0 else {
                continue
            }
            hints.preferred.append(String(fields[0]))
            hints.gateways.append(IPv4(rawValue: raw.byteSwapped))
        }
        return hints
    }

    private static func resolvConf() -> [String] {
        let text = (try? String(contentsOfFile: "/etc/resolv.conf", encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            return fields.count > 1 && fields[0] == "nameserver" ? String(fields[1]) : nil
        }
    }
    #endif
}
