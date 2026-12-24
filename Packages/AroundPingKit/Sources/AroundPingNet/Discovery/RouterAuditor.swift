import AroundPingCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Looks for risky ports on the router and reads its UPnP port forwardings.
public struct UPnPRouterAuditor: RouterAuditing {
    static let riskyPorts: [UInt16] = [
        21, 22, 23, 80, 139, 443, 445, 548, 1723, 2000, 3389, 5000, 5900, 7547, 8000, 8080, 8081, 8443, 8888, 9000, 32764,
    ]
    static let maximumMappings = 200

    typealias Attempt = (outcome: TCPProbe.Outcome, error: Int32)

    private let makeClient: @Sendable () -> IGDClient
    private let tcp: @Sendable (IPv4, UInt16, TimeInterval) async -> Attempt
    private let confirmAccess: @Sendable (IPv4) async throws -> LocalAccess.Verdict
    /// For reading the whole mapping list; what was read by then is kept.
    private let mappingBudget: TimeInterval

    public init() {
        self.init(
            tcp: { await TCPProbe.attempt(Endpoint(ip: $0, port: $1), timeout: $2) },
            confirmAccess: { try await ScanProbes.liveAccess(to: $0, gateway: $0, patience: 15) }
        ) { IGDClient.live() }
    }

    init(tcp: @escaping @Sendable (IPv4, UInt16, TimeInterval) async -> Attempt,
         confirmAccess: @escaping @Sendable (IPv4) async throws -> LocalAccess.Verdict,
         mappingBudget: TimeInterval = 20,
         makeClient: @escaping @Sendable () -> IGDClient) {
        self.tcp = tcp
        self.confirmAccess = confirmAccess
        self.mappingBudget = mappingBudget
        self.makeClient = makeClient
    }

    public func audit(gateway: IPv4) async throws -> RouterAudit {
        var result = await look(at: gateway)
        try Task.checkCancellation()
        if result.answered { return result.audit }
        // A router that says nothing at all must not pass as a safe one.
        var verdict = try await confirmAccess(gateway)
        if verdict == .granted {
            result = await look(at: gateway)
            try Task.checkCancellation()
            if result.answered { return result.audit }
            verdict = .reachable
        }
        throw verdict == .denied ? NetworkToolError.localNetworkDenied : NetworkToolError.timedOut
    }

    private func look(at gateway: IPv4) async -> (audit: RouterAudit, answered: Bool) {
        let tcp = tcp
        async let ports = withTaskGroup(of: (port: UInt16, outcome: TCPProbe.Outcome).self) { group in
            for port in Self.riskyPorts {
                group.addTask { (port, await tcp(gateway, port, 1).outcome) }
            }
            var open: Set<UInt16> = []
            var answered = false
            for await (port, outcome) in group {
                if case .open = outcome { open.insert(port) }
                if outcome != .noAnswer { answered = true }
            }
            return (open: open, answered: answered)
        }
        let client = makeClient()
        defer { client.close() }
        let mappings = await client.portMappings(gateway: gateway, deadline: .now + .seconds(mappingBudget))
        let found = await ports
        return (RouterAudit(openPorts: found.open, portMappings: mappings), found.answered || mappings != nil)
    }
}

/// UPnP Internet Gateway Device, only ever talking to the gateway itself.
struct IGDClient: Sendable {
    var udp: @Sendable (IPv4, UInt16, [UInt8], TimeInterval) async -> [UInt8]?
    var get: @Sendable (URL, IPv4, Int, TimeInterval) async -> LocalHTTPResponse?
    var send: @Sendable (URLRequest, Int, TimeInterval) async -> LocalHTTPResponse?
    var close: @Sendable () -> Void = {}

    static func live() -> IGDClient {
        let http = LocalHTTPClient()
        return IGDClient(
            udp: { await UDPProbe.exchange(ip: $0, port: $1, payload: $2, timeout: $3) },
            get: { await http.get($0, device: $1, maximumBytes: $2, timeout: $3) },
            send: { await http.send($0, maximumBytes: $1, timeout: $2) },
            close: { http.invalidate() })
    }

    private struct Control {
        var url: URL
        var serviceType: String
    }

    private static let connectionTypes = [
        "urn:schemas-upnp-org:service:WANIPConnection:2",
        "urn:schemas-upnp-org:service:WANIPConnection:1",
        "urn:schemas-upnp-org:service:WANPPPConnection:1",
    ]

    /// Merged from all WAN services; nil when none of them could be read.
    func portMappings(gateway: IPv4, deadline: ContinuousClock.Instant) async -> [PortMapping]? {
        var merged: [PortMapping]?
        var ids: Set<String> = []
        for control in await controls(gateway: gateway) {
            guard let mappings = await read(control, gateway: gateway, deadline: deadline) else { continue }
            var all = merged ?? []
            for mapping in mappings where all.count < UPnPRouterAuditor.maximumMappings && ids.insert(mapping.id).inserted {
                all.append(mapping)
            }
            merged = all
        }
        return merged
    }

    private func locations(gateway: IPv4) async -> [URL] {
        var locations: [URL] = []
        let search = SSDP.searchRequest(host: gateway, target: "urn:schemas-upnp-org:device:InternetGatewayDevice:1")
        if let bytes = await udp(gateway, SSDP.port, search, 2), let location = SSDP.parse(bytes)?.location,
           SSDP.isTrusted(location, device: gateway) {
            locations.append(location)
        }
        // Many routers ignore unicast searches; these are the usual places of FRITZ!Box and miniupnpd.
        let usual = ["http://\(gateway):49000/igddesc.xml", "http://\(gateway):5000/rootDesc.xml"].compactMap(URL.init)
        return locations + usual.filter { !locations.contains($0) }
    }

    private func controls(gateway: IPv4) async -> [Control] {
        for location in await locations(gateway: gateway) {
            if Task.isCancelled { break }
            guard let response = await get(location, gateway, UPnPXML.maximumBytes, 3), response.status == 200,
                  let document = UPnPXML.parse(response.body) else { continue }
            var base = location
            if let declared = document.urlBase.flatMap(URL.init), SSDP.isTrusted(declared, device: gateway) {
                base = declared
            }
            let found = Self.connectionTypes.flatMap { type in
                document.services.filter { $0.type == type }.compactMap { service -> Control? in
                    guard let url = URL(string: service.controlURL, relativeTo: base)?.absoluteURL,
                          SSDP.isTrusted(url, device: gateway) else { return nil }
                    return Control(url: url, serviceType: type)
                }
            }
            if !found.isEmpty { return Array(found.prefix(4)) }
        }
        return []
    }

    private func entry(_ control: Control, index: Int) async -> (status: Int, values: [String: String])? {
        var request = URLRequest(url: control.url)
        request.httpMethod = "POST"
        request.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        request.setValue("\"\(control.serviceType)#GetGenericPortMappingEntry\"", forHTTPHeaderField: "SOAPAction")
        request.httpBody = Data(Self.envelope(serviceType: control.serviceType, index: index).utf8)
        guard let response = await send(request, UPnPXML.maximumBytes, 3),
              let document = UPnPXML.parse(response.body) else { return nil }
        return (response.status, document.values)
    }

    /// nil when the service refuses or does not answer.
    private func read(_ control: Control, gateway: IPv4, deadline: ContinuousClock.Instant) async -> [PortMapping]? {
        var mappings: [PortMapping] = []
        var seen: Set<[String]> = []
        for index in 0..<UPnPRouterAuditor.maximumMappings {
            if Task.isCancelled { return nil }
            if ContinuousClock.now >= deadline { return index == 0 ? nil : mappings }
            var answer = await entry(control, index: index)
            if answer == nil { answer = await entry(control, index: index) }
            // A list that breaks off is still worth showing: the forwardings read so far do exist.
            guard let answer else { return index == 0 ? nil : mappings }
            guard answer.status == 200 else {
                // 713 and 714 mean there is no such entry. Anything else at the start means we may not look.
                let isEnd = ["713", "714"].contains(answer.values["errorCode"])
                return index == 0 && !isEnd ? nil : mappings
            }
            guard let mapping = Self.mapping(from: answer.values) else {
                if index == 0 { return nil }
                continue
            }
            // Some routers ignore the index and repeat one entry for ever.
            let identity = ["NewRemoteHost", "NewExternalPort", "NewProtocol", "NewInternalPort", "NewInternalClient"]
                .map { answer.values[$0] ?? "" }
            guard seen.insert(identity).inserted else { break }
            // Disabled entries forward nothing.
            if answer.values["NewEnabled"] != "0" { mappings.append(mapping) }
        }
        return mappings
    }

    static func envelope(serviceType: String, index: Int) -> String {
        """
        <?xml version="1.0"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" \
        s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>\
        <u:GetGenericPortMappingEntry xmlns:u="\(serviceType)"><NewPortMappingIndex>\(index)</NewPortMappingIndex>\
        </u:GetGenericPortMappingEntry></s:Body></s:Envelope>
        """
    }

    static func mapping(from values: [String: String]) -> PortMapping? {
        guard let external = values["NewExternalPort"].flatMap({ UInt16($0) }),
              let internalPort = values["NewInternalPort"].flatMap({ UInt16($0) }),
              let client = values["NewInternalClient"] else { return nil }
        return PortMapping(externalPort: external, internalPort: internalPort, internalClient: String(client.prefix(64)),
                           transport: String((values["NewProtocol"] ?? "TCP").uppercased().prefix(8)),
                           label: String((values["NewPortMappingDescription"] ?? "").prefix(128)))
    }
}
