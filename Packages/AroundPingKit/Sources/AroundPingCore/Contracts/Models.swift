import Foundation

// MARK: Network

public struct NetworkInfo: Hashable, Sendable, Codable {
    public enum Kind: String, Sendable, Codable { case wifi, wired, cellular, other }
    public var interface: String
    public var kind: Kind
    public var localIP: IPv4
    public var subnet: Subnet
    public var gateway: IPv4?
    public var dnsServers: [String]
    public var ipv6Addresses: [String]

    public init(interface: String, kind: Kind, localIP: IPv4, subnet: Subnet, gateway: IPv4? = nil,
                dnsServers: [String] = [], ipv6Addresses: [String] = []) {
        self.interface = interface; self.kind = kind; self.localIP = localIP; self.subnet = subnet
        self.gateway = gateway; self.dnsServers = dnsServers; self.ipv6Addresses = ipv6Addresses
    }
}

/// A remembered network. The SSID is not readable without an entitlement, so the user names it.
public struct NetworkProfile: Identifiable, Hashable, Sendable, Codable {
    public var id: UUID
    /// nil until the user names the network.
    public var name: String?
    public var subnet: Subnet
    public var gateway: IPv4?
    public var firstSeen: Date
    public var lastScan: Date?

    public init(id: UUID = UUID(), name: String? = nil, subnet: Subnet, gateway: IPv4?, firstSeen: Date, lastScan: Date? = nil) {
        self.id = id; self.name = name; self.subnet = subnet; self.gateway = gateway
        self.firstSeen = firstSeen; self.lastScan = lastScan
    }
}

// MARK: Devices

public enum DeviceType: String, Sendable, Codable, CaseIterable {
    case router, accessPoint, networkSwitch, phone, tablet, computer, laptop, server, nas, printer
    case tv, streamingBox, speaker, gameConsole, camera, doorbell, light, plug, thermostat, hub
    case watch, appliance, vehicle, microcontroller, generic
}

public struct DiscoveredService: Hashable, Sendable, Codable {
    /// For example "_airplay._tcp".
    public var type: String
    public var name: String
    public var port: UInt16?
    public var txt: [String: String]
    public init(type: String, name: String, port: UInt16? = nil, txt: [String: String] = [:]) {
        self.type = type; self.name = name; self.port = port; self.txt = txt
    }
}

/// Raw evidence collected about one address during one scan. Produced by AroundPingNet, consumed by Core.
public struct DeviceObservation: Hashable, Sendable, Codable {
    public var ip: IPv4
    public var latency: TimeInterval?
    public var reverseDNSName: String?
    public var mdnsName: String?
    public var netbiosName: String?
    public var mac: MACAddress?
    public var services: [DiscoveredService]
    public var upnp: UPnPDescription?
    public var httpServer: String?
    public var httpTitle: String?
    public var openPorts: Set<UInt16>
    /// Ports whose probe finished in this scan. Only these may turn a remembered open port into a closed one.
    public var probedPorts: Set<UInt16>
    public var isGateway: Bool
    public var isSelf: Bool

    public init(ip: IPv4, latency: TimeInterval? = nil, reverseDNSName: String? = nil, mdnsName: String? = nil,
                netbiosName: String? = nil, mac: MACAddress? = nil, services: [DiscoveredService] = [],
                upnp: UPnPDescription? = nil, httpServer: String? = nil, httpTitle: String? = nil,
                openPorts: Set<UInt16> = [], probedPorts: Set<UInt16> = [],
                isGateway: Bool = false, isSelf: Bool = false) {
        self.ip = ip; self.latency = latency; self.reverseDNSName = reverseDNSName; self.mdnsName = mdnsName
        self.netbiosName = netbiosName; self.mac = mac; self.services = services; self.upnp = upnp
        self.httpServer = httpServer; self.httpTitle = httpTitle; self.openPorts = openPorts
        self.probedPorts = probedPorts; self.isGateway = isGateway; self.isSelf = isSelf
    }
}

public struct UPnPDescription: Hashable, Sendable, Codable {
    public var friendlyName: String?
    public var manufacturer: String?
    public var modelName: String?
    public var modelNumber: String?
    public var deviceType: String?
    public var location: URL?
    public init(friendlyName: String? = nil, manufacturer: String? = nil, modelName: String? = nil,
                modelNumber: String? = nil, deviceType: String? = nil, location: URL? = nil) {
        self.friendlyName = friendlyName; self.manufacturer = manufacturer; self.modelName = modelName
        self.modelNumber = modelNumber; self.deviceType = deviceType; self.location = location
    }
}

/// What the classifier concluded from an observation.
public struct DeviceIdentity: Hashable, Sendable, Codable {
    public var name: String?
    public var type: DeviceType
    public var vendor: String?
    public var model: String?
    public init(name: String? = nil, type: DeviceType = .generic, vendor: String? = nil, model: String? = nil) {
        self.name = name; self.type = type; self.vendor = vendor; self.model = model
    }
}

/// A remembered device: merged evidence plus what the user set. User values always win.
public struct Device: Identifiable, Hashable, Sendable, Codable {
    public var id: UUID
    public var networkID: UUID
    public var observation: DeviceObservation
    public var identity: DeviceIdentity
    public var customName: String?
    public var customType: DeviceType?
    /// Entered by the user, used for Wake-on-LAN when iOS cannot reveal the address.
    public var customMAC: MACAddress?
    public var notes: String
    /// false = the user has not acknowledged this device yet.
    public var isKnown: Bool
    public var isFavorite: Bool
    public var notifiesOnPresence: Bool
    public var isOnline: Bool
    public var firstSeen: Date
    public var lastSeen: Date

    public init(id: UUID = UUID(), networkID: UUID, observation: DeviceObservation, identity: DeviceIdentity,
                customName: String? = nil, customType: DeviceType? = nil, customMAC: MACAddress? = nil, notes: String = "",
                isKnown: Bool = false, isFavorite: Bool = false, notifiesOnPresence: Bool = false, isOnline: Bool = true,
                firstSeen: Date, lastSeen: Date) {
        self.id = id; self.networkID = networkID; self.observation = observation; self.identity = identity
        self.customName = customName; self.customType = customType; self.customMAC = customMAC; self.notes = notes
        self.isKnown = isKnown; self.isFavorite = isFavorite; self.notifiesOnPresence = notifiesOnPresence
        self.isOnline = isOnline; self.firstSeen = firstSeen; self.lastSeen = lastSeen
    }

    public var ip: IPv4 { observation.ip }
    public var mac: MACAddress? { customMAC ?? observation.mac }
    public var type: DeviceType { customType ?? identity.type }
    /// Never empty: falls back to the vendor, then the address.
    public var displayName: String {
        [customName, identity.name, identity.vendor].lazy.compactMap { $0 }.first { !$0.isEmpty } ?? ip.description
    }
}

public struct NetworkEvent: Identifiable, Hashable, Sendable, Codable {
    public enum Kind: String, Sendable, Codable, CaseIterable { case newDevice, cameOnline, wentOffline, addressChanged }
    public var id: UUID
    public var networkID: UUID
    public var deviceID: UUID
    /// Name at the time of the event, so history stays readable after a device is deleted.
    public var deviceName: String
    public var kind: Kind
    public var date: Date
    public init(id: UUID = UUID(), networkID: UUID, deviceID: UUID, deviceName: String, kind: Kind, date: Date) {
        self.id = id; self.networkID = networkID; self.deviceID = deviceID
        self.deviceName = deviceName; self.kind = kind; self.date = date
    }
}

// MARK: Tools

public struct PingReply: Hashable, Sendable, Identifiable {
    public enum Outcome: Hashable, Sendable { case reply(latency: TimeInterval), timeout, unreachable }
    public var sequence: Int
    public var address: String
    public var outcome: Outcome
    public var id: Int { sequence }
    public var latency: TimeInterval? { if case .reply(let value) = outcome { value } else { nil } }
    public init(sequence: Int, address: String, outcome: Outcome) {
        self.sequence = sequence; self.address = address; self.outcome = outcome
    }
}

public struct TracerouteHop: Hashable, Sendable, Identifiable {
    public var ttl: Int
    /// nil when no router answered at this distance.
    public var address: String?
    public var hostname: String?
    public var latencies: [TimeInterval]
    public var isDestination: Bool
    public var id: Int { ttl }
    public init(ttl: Int, address: String?, hostname: String? = nil, latencies: [TimeInterval] = [], isDestination: Bool = false) {
        self.ttl = ttl; self.address = address; self.hostname = hostname
        self.latencies = latencies; self.isDestination = isDestination
    }
}

public struct PortScanProgress: Hashable, Sendable {
    public var completed: Int
    public var total: Int
    /// Set when this step found an open port.
    public var openPort: UInt16?
    /// true once any port was open or refused. Still false at the end: the host was silent, so nothing is known about its ports.
    public var hostResponded: Bool
    public init(completed: Int, total: Int, openPort: UInt16? = nil, hostResponded: Bool) {
        self.completed = completed; self.total = total; self.openPort = openPort; self.hostResponded = hostResponded
    }
}

/// One step of a port scan over many addresses.
public struct RangePortScanProgress: Hashable, Sendable {
    public var completed: Int
    public var total: Int
    /// The address this step is about.
    public var ip: IPv4
    public var port: UInt16
    public var isOpen: Bool
    /// The port was open or refused, so the host is there.
    public var answered: Bool
    public init(completed: Int, total: Int, ip: IPv4, port: UInt16, isOpen: Bool, answered: Bool) {
        self.completed = completed; self.total = total; self.ip = ip; self.port = port
        self.isOpen = isOpen; self.answered = answered
    }
}

public enum DNSRecordType: UInt16, Sendable, CaseIterable, Codable {
    case a = 1, ns = 2, cname = 5, soa = 6, ptr = 12, mx = 15, txt = 16, aaaa = 28, srv = 33, caa = 257
    public var label: String {
        switch self {
        case .a: "A"; case .ns: "NS"; case .cname: "CNAME"; case .soa: "SOA"; case .ptr: "PTR"
        case .mx: "MX"; case .txt: "TXT"; case .aaaa: "AAAA"; case .srv: "SRV"; case .caa: "CAA"
        }
    }
}

public struct DNSRecord: Hashable, Sendable, Codable {
    public var name: String
    public var type: DNSRecordType
    public var ttl: UInt32
    /// Presentation format, e.g. "10 mail.example.com" for MX.
    public var value: String
    public init(name: String, type: DNSRecordType, ttl: UInt32, value: String) {
        self.name = name; self.type = type; self.ttl = ttl; self.value = value
    }
}

public struct DNSAnswer: Hashable, Sendable {
    public var server: String
    public var duration: TimeInterval
    public var records: [DNSRecord]
    public init(server: String, duration: TimeInterval, records: [DNSRecord]) {
        self.server = server; self.duration = duration; self.records = records
    }
}

public enum WakeOnLANResult: Hashable, Sendable {
    /// Broadcast went out: works for sleeping devices.
    case broadcast
    /// iOS refused the broadcast (needs a paid-account entitlement); the packet went to the last known address only.
    case unicastOnly
}

// MARK: Internet

public struct SpeedTestResult: Identifiable, Hashable, Sendable, Codable {
    public var id: UUID
    public var date: Date
    /// Bits per second.
    public var download: Double
    /// nil when the upload could not be measured; the download is still valid.
    public var upload: Double?
    /// Seconds.
    public var latency: TimeInterval
    public var jitter: TimeInterval
    public var kind: NetworkInfo.Kind
    public var provider: String?
    public var serverLocation: String?
    public init(id: UUID = UUID(), date: Date, download: Double, upload: Double?, latency: TimeInterval, jitter: TimeInterval,
                kind: NetworkInfo.Kind, provider: String? = nil, serverLocation: String? = nil) {
        self.id = id; self.date = date; self.download = download; self.upload = upload; self.latency = latency
        self.jitter = jitter; self.kind = kind; self.provider = provider; self.serverLocation = serverLocation
    }
}

public enum SpeedTestEvent: Hashable, Sendable {
    case latency(TimeInterval, jitter: TimeInterval)
    /// Current bits per second and 0...1 progress of the phase.
    case downloading(bitsPerSecond: Double, progress: Double)
    case uploading(bitsPerSecond: Double, progress: Double)
    case finished(SpeedTestResult)
}

public struct PublicIPInfo: Hashable, Sendable, Codable {
    public var ip: String
    public var provider: String?
    public var asn: Int?
    public var city: String?
    public var countryCode: String?
    public init(ip: String, provider: String? = nil, asn: Int? = nil, city: String? = nil, countryCode: String? = nil) {
        self.ip = ip; self.provider = provider; self.asn = asn; self.city = city; self.countryCode = countryCode
    }
}

/// What servers see of this connection, looked up separately for both versions of the internet protocol.
public struct PublicAddresses: Hashable, Sendable {
    public enum Version: String, Sendable, CaseIterable { case v4, v6 }
    /// nil = no server could be reached over this version.
    public var v4: PublicIPInfo?
    public var v6: PublicIPInfo?
    /// The version iOS really used for a server that offers both; nil when that lookup failed.
    public var primary: Version?
    public init(v4: PublicIPInfo? = nil, v6: PublicIPInfo? = nil, primary: Version? = nil) {
        self.v4 = v4; self.v6 = v6; self.primary = primary
    }
    public subscript(version: Version) -> PublicIPInfo? { version == .v4 ? v4 : v6 }
}

/// Reachability of one step between the phone and the internet, used to locate an outage.
public struct ConnectivityCheck: Hashable, Sendable, Identifiable {
    public enum Target: String, Sendable, CaseIterable { case gateway, dns, internet, cloudflare, google, apple, github }
    public var target: Target
    public var latency: TimeInterval?
    public var isReachable: Bool
    public var id: Target { target }
    public init(target: Target, latency: TimeInterval?, isReachable: Bool) {
        self.target = target; self.latency = latency; self.isReachable = isReachable
    }
}

// MARK: Security

public struct PortMapping: Hashable, Sendable, Codable, Identifiable {
    public var externalPort: UInt16
    public var internalPort: UInt16
    public var internalClient: String
    public var transport: String
    public var label: String
    public var id: String { "\(transport)-\(externalPort)" }
    public init(externalPort: UInt16, internalPort: UInt16, internalClient: String, transport: String, label: String) {
        self.externalPort = externalPort; self.internalPort = internalPort
        self.internalClient = internalClient; self.transport = transport; self.label = label
    }
}

public struct RouterAudit: Hashable, Sendable {
    public var openPorts: Set<UInt16>
    /// nil: UPnP port control did not answer, i.e. it is off or cannot be checked.
    public var portMappings: [PortMapping]?
    public init(openPorts: Set<UInt16>, portMappings: [PortMapping]?) {
        self.openPorts = openPorts; self.portMappings = portMappings
    }
}

/// UI maps `kind` to localised title, explanation and advice.
public struct SecurityFinding: Hashable, Sendable, Identifiable {
    public enum Severity: Int, Sendable, Comparable, CaseIterable {
        case info, low, medium, high
        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }
    public enum Kind: String, Sendable, CaseIterable {
        case telnetOpen, ftpOpen, smbExposed, remoteDesktopOpen, vncOpen, adbOpen, databaseOpen
        case routerAdminUnencrypted, upnpEnabled, portForwarded, unknownDevice, possibleCamera
    }
    public var kind: Kind
    public var severity: Severity
    public var deviceID: UUID?
    public var deviceName: String?
    public var port: UInt16?
    public var id: String { "\(kind.rawValue)-\(deviceID?.uuidString ?? "-")-\(port ?? 0)" }
    public init(kind: Kind, severity: Severity, deviceID: UUID? = nil, deviceName: String? = nil, port: UInt16? = nil) {
        self.kind = kind; self.severity = severity; self.deviceID = deviceID; self.deviceName = deviceName; self.port = port
    }
}
