import AroundPingCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Public address and a step by step reachability check that shows where an outage sits.
public struct InternetProbe: InternetChecking {
    struct Dependencies: Sendable {
        /// Status and body; nil when the request failed.
        var fetch: @Sendable (URL, String) async -> (status: Int, body: Data)?
        var ping: @Sendable (IPv4) async -> Bool
        var tcp: @Sendable (IPv4, UInt16, TimeInterval) async -> TCPProbe.Outcome
        /// Name and DNS server; nil asks the system resolver.
        var resolve: @Sendable (String, String?) async -> Bool
        /// Whether any interface has a usable address.
        var isConnected: @Sendable () -> Bool
    }

    static let services: [(ConnectivityCheck.Target, String)] = [
        (.cloudflare, "https://www.cloudflare.com/"), (.google, "https://www.google.com/"),
        (.apple, "https://www.apple.com/"), (.github, "https://github.com/"),
    ]

    private let dependencies: Dependencies
    private let timeout: TimeInterval

    public init() {
        self.init(dependencies: .live, timeout: 5)
    }

    init(dependencies: Dependencies, timeout: TimeInterval) {
        self.dependencies = dependencies
        self.timeout = timeout
    }

    public func publicIP() async throws -> PublicIPInfo {
        let sources: [(String, @Sendable (Data) -> CloudflareMeta.Info?)] = [
            ("https://speed.cloudflare.com/meta", { CloudflareMeta.parse(json: $0) }),
            ("https://www.cloudflare.com/cdn-cgi/trace", { CloudflareMeta.parse(trace: $0) }),
            ("https://api.ipify.org?format=json", { CloudflareMeta.parse(json: $0) }),
        ]
        var rejected: Int?
        for (address, parse) in sources {
            try Task.checkCancellation()
            guard let url = URL(string: address), let response = await dependencies.fetch(url, "GET") else { continue }
            guard response.status == 200 else {
                rejected = response.status
                continue
            }
            if let info = parse(response.body), let ip = info.ip {
                return PublicIPInfo(ip: ip, provider: info.provider, asn: info.asn, city: info.city,
                                    countryCode: info.countryCode)
            }
        }
        try Task.checkCancellation()
        if !dependencies.isConnected() { throw NetworkToolError.offline }
        if let rejected { throw NetworkToolError.serverRejected(rejected) }
        throw NetworkToolError.timedOut
    }

    public func checkConnectivity(gateway: IPv4?) -> AsyncStream<ConnectivityCheck> {
        AsyncStream { continuation in
            let task = Task {
                await withTaskGroup(of: Void.self) { group in
                    func check(_ target: ConnectivityCheck.Target, _ body: @escaping @Sendable () async -> TimeInterval?) {
                        group.addTask {
                            let latency = await discoveryDeadline(timeout, body)
                            guard !Task.isCancelled else { return }
                            continuation.yield(ConnectivityCheck(target: target, latency: latency,
                                                                 isReachable: latency != nil))
                        }
                    }
                    if let gateway { check(.gateway) { await reach(gateway) } }
                    // Ask the router itself: the default lookup falls back to a public server and would hide its failure.
                    check(.dns) { await timed { await dependencies.resolve("apple.com", gateway?.description) } }
                    // A certificate-checked answer from 1.1.1.1 itself: captive portals accept TCP but cannot fake it.
                    check(.internet) {
                        await timed {
                            guard let url = URL(string: "https://1.1.1.1/cdn-cgi/trace"),
                                  let response = await dependencies.fetch(url, "GET"), response.status == 200
                            else { return false }
                            return CloudflareMeta.parse(trace: response.body) != nil
                        }
                    }
                    for (target, address) in Self.services {
                        guard let url = URL(string: address) else { continue }
                        // Any answer, even an error status, proves the service is reachable.
                        check(target) { await timed { await dependencies.fetch(url, "HEAD") != nil } }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func timed(_ body: @Sendable () async -> Bool) async -> TimeInterval? {
        let start = ContinuousClock.now
        guard await body() else { return nil }
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }

    /// Routers differ in what they answer, so ping and the usual ports are tried together.
    private func reach(_ gateway: IPv4) async -> TimeInterval? {
        await withTaskGroup(of: TimeInterval?.self) { group in
            group.addTask { await timed { await dependencies.ping(gateway) } }
            for port: UInt16 in [80, 443, 53] {
                group.addTask {
                    switch await dependencies.tcp(gateway, port, min(timeout, 2)) {
                    case .open(let latency), .refused(let latency): latency
                    case .noAnswer: nil
                    }
                }
            }
            for await latency in group where latency != nil {
                group.cancelAll()
                return latency
            }
            return nil
        }
    }
}

extension InternetProbe.Dependencies {
    static let live = InternetProbe.Dependencies(
        fetch: { url, method in
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.timeoutInterval = 5
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let session = URLSession(configuration: .ephemeral)
            defer { session.finishTasksAndInvalidate() }
            guard let (body, response) = try? await session.data(for: request),
                  let http = response as? HTTPURLResponse else { return nil }
            return (http.statusCode, body)
        },
        ping: { ip in
            for await _ in ICMPPinger().sweep([ip], timeout: 2) { return true }
            return false
        },
        tcp: { await TCPProbe.connect(ip: $0, port: $1, timeout: $2) },
        resolve: { name, server in
            let answer = try? await DNSClient().query(name, type: .a, server: server)
            return answer?.records.isEmpty == false
        },
        isConnected: { LocalNetwork.hasConnection(InterfaceAddress.all()) })
}
