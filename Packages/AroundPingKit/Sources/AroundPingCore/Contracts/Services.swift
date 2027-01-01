import Foundation

/// Errors the UI explains to the user. Implementations throw nothing else on purpose.
public enum NetworkToolError: Error, Hashable, Sendable {
    case noLocalNetwork
    /// No usable connection at all, neither local nor internet.
    case offline
    /// The user denied the iOS local network permission.
    case localNetworkDenied
    case hostNotFound(String)
    case invalidInput
    case timedOut
    /// iOS refused a broadcast (needs a paid-account entitlement) and no address is known to send to instead.
    case broadcastNotAllowed
    case serverRejected(Int)
    case system(code: Int32)
}

public enum ScanEvent: Sendable, Hashable {
    /// 0...1
    case progress(Double)
    /// Sent repeatedly for one address as evidence grows; each observation replaces the previous one.
    case observed(DeviceObservation)
    /// Remote scans only, at most once: the DNS server the user entered gave no answer at all, so names are missing.
    case dnsServerSilent
    /// Remote scans only, at most once and instead of `dnsServerSilent`: the entered DNS server is in the local network
    /// and iOS refuses access to it. The scan itself goes on.
    case dnsServerDenied
}

public struct ScanOptions: Sendable, Hashable {
    /// Also probe `ports` and web pages to identify devices better.
    public var identifiesDevices: Bool
    /// TCP ports probed on every device that answers; the user can edit this list.
    public var ports: [UInt16]
    /// Ports recorded as open earlier, probed again at that address so that a closed service disappears
    /// even after its port left `ports`.
    public var recheckedPorts: [IPv4: Set<UInt16>]
    /// Larger subnets are cut to this many addresses around the phone's own address.
    public var maximumHosts: Int
    public init(identifiesDevices: Bool = true, ports: [UInt16] = PortCatalog.quick,
                recheckedPorts: [IPv4: Set<UInt16>] = [:], maximumHosts: Int = 1024) {
        self.identifiesDevices = identifiesDevices; self.ports = ports; self.recheckedPorts = recheckedPorts; self.maximumHosts = maximumHosts
    }
    /// Short background scan: presence only.
    public static let presenceOnly = ScanOptions(identifiesDevices: false, maximumHosts: 512)
}

// Streams stop all work when the consuming task is cancelled or the stream is dropped.

public protocol NetworkInfoProviding: Sendable {
    /// The Wi-Fi or wired network the phone is on; nil when there is none.
    func currentNetwork() async -> NetworkInfo?
    /// Emits now and on every change of path.
    func changes() -> AsyncStream<NetworkInfo?>
    /// Transport carrying internet traffic, also when it is cellular; nil when offline.
    func currentTransport() async -> NetworkInfo.Kind?
    /// The path's preferred interface, followed by its tunnel interfaces. Changes when a VPN is switched on or off,
    /// which neither the transport nor the local network shows, but not when a standby link such as mobile data
    /// next to Wi-Fi comes or goes. Empty when offline.
    func pathInterfaces() async -> [String]
}

public protocol NetworkScanning: Sendable {
    /// Finishes when the scan is complete. The observed devices are the ones online.
    func scan(_ network: NetworkInfo, options: ScanOptions) -> AsyncThrowingStream<ScanEvent, any Error>
    /// Scans a network the phone is not part of but can reach, for example through a VPN or another router.
    /// Nothing that needs the same link (Bonjour, multicast) is used. `dnsServer` is an address or host name asked for
    /// the names; nil uses the system's DNS server. Throws `.invalidInput` for ranges `RemoteRange` does not accept.
    func scanRemote(_ subnet: Subnet, dnsServer: String?, options: ScanOptions) -> AsyncThrowingStream<ScanEvent, any Error>
}

public protocol Pinging: Sendable {
    /// `count == nil` pings until cancelled.
    func ping(host: String, count: Int?, interval: TimeInterval, timeout: TimeInterval) -> AsyncThrowingStream<PingReply, any Error>
}

public protocol Tracerouting: Sendable {
    /// Emits hops in order, ending with the destination or after `maximumHops`.
    func trace(host: String, maximumHops: Int) -> AsyncThrowingStream<TracerouteHop, any Error>
}

public protocol PortScanning: Sendable {
    /// TCP connect scan.
    func scan(host: String, ports: [UInt16], timeout: TimeInterval) -> AsyncThrowingStream<PortScanProgress, any Error>
    /// The same for many addresses: port by port across all of them, so that every host is tried early.
    /// Throws `.invalidInput` above `AddressRange.maximumProbes`.
    func scan(range: AddressRange, ports: [UInt16], timeout: TimeInterval) -> AsyncThrowingStream<RangePortScanProgress, any Error>
}

public protocol DNSResolving: Sendable {
    /// `server == nil` uses the system's DNS server. `.ptr` accepts a plain IP address.
    func query(_ name: String, type: DNSRecordType, server: String?) async throws -> DNSAnswer
}

public protocol WakeOnLANSending: Sendable {
    func wake(_ mac: MACAddress, subnet: Subnet, lastKnownIP: IPv4?) async throws -> WakeOnLANResult
}

public protocol SpeedTesting: Sendable {
    func run(kind: NetworkInfo.Kind) -> AsyncThrowingStream<SpeedTestEvent, any Error>
}

public protocol InternetChecking: Sendable {
    /// Throws only when neither version yields an address.
    func publicAddresses() async throws -> PublicAddresses
    /// One result per target, in any order.
    func checkConnectivity(gateway: IPv4?) -> AsyncStream<ConnectivityCheck>
}

public protocol RouterAuditing: Sendable {
    func audit(gateway: IPv4) async throws -> RouterAudit
}

/// Everything the UI needs. `live` is in AroundPingNet, `demo` in AroundPingCore.
public struct NetworkServices: Sendable {
    public var networkInfo: any NetworkInfoProviding
    public var scanner: any NetworkScanning
    public var pinger: any Pinging
    public var tracer: any Tracerouting
    public var portScanner: any PortScanning
    public var dns: any DNSResolving
    public var wakeOnLAN: any WakeOnLANSending
    public var speedTest: any SpeedTesting
    public var internet: any InternetChecking
    public var routerAudit: any RouterAuditing

    public init(networkInfo: any NetworkInfoProviding, scanner: any NetworkScanning, pinger: any Pinging,
                tracer: any Tracerouting, portScanner: any PortScanning, dns: any DNSResolving,
                wakeOnLAN: any WakeOnLANSending, speedTest: any SpeedTesting, internet: any InternetChecking,
                routerAudit: any RouterAuditing) {
        self.networkInfo = networkInfo; self.scanner = scanner; self.pinger = pinger; self.tracer = tracer
        self.portScanner = portScanner; self.dns = dns; self.wakeOnLAN = wakeOnLAN; self.speedTest = speedTest
        self.internet = internet; self.routerAudit = routerAudit
    }
}
