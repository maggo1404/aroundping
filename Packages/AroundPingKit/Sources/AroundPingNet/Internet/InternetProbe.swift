import AroundPingCore
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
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

    private struct Source: Sendable {
        var url: String
        var parse: @Sendable (Data) -> CloudflareMeta.Info?
        /// Names the provider, which is worth a short wait when another source answers first.
        var hasDetails = false

        static func trace(_ url: String) -> Source { Source(url: url) { CloudflareMeta.parse(trace: $0) } }
        static func json(_ url: String) -> Source { Source(url: url) { CloudflareMeta.parse(json: $0) } }
    }

    private struct Lookup: Sendable {
        var version: PublicAddresses.Version?
        var info: PublicIPInfo?
        /// A status other than 200 that one of the servers sent.
        var rejected: Int?
    }

    // Literal addresses and single-stack names can only be reached over one version.
    private static let v4Sources: [Source] = [
        .trace("https://1.1.1.1/cdn-cgi/trace"), .json("https://api.ipify.org?format=json"),
    ]
    private static let v6Sources: [Source] = [
        .trace("https://[2606:4700:4700::1111]/cdn-cgi/trace"), .json("https://api6.ipify.org?format=json"),
    ]
    /// Reachable both ways, so the address the server sees shows which version iOS prefers.
    private static let dualSources: [Source] = [
        Source(url: "https://speed.cloudflare.com/meta", parse: { CloudflareMeta.parse(json: $0) }, hasDetails: true),
        .trace("https://www.cloudflare.com/cdn-cgi/trace"),
        .json("https://api64.ipify.org?format=json"),
    ]

    public func publicAddresses() async throws -> PublicAddresses {
        async let first = lookUp(Self.v4Sources, only: .v4)
        async let second = lookUp(Self.v6Sources, only: .v6)
        async let third = lookUp(Self.dualSources, only: nil)
        let (v4, v6, dual) = await (first, second, third)
        try Task.checkCancellation()

        var result = PublicAddresses(v4: v4.info, v6: v6.info)
        if let version = dual.version, var info = dual.info {
            result.primary = version
            // The two lookups can differ: IPv6 privacy addresses or a carrier NAT with several exits. The address a
            // normal dual-stack server saw wins. Details are only carried over when they describe the same address.
            if let single = result[version], Self.sameAddress(single.ip, info.ip) {
                info.provider = info.provider ?? single.provider
                info.asn = info.asn ?? single.asn
                info.city = info.city ?? single.city
                info.countryCode = info.countryCode ?? single.countryCode
            }
            if version == .v4 { result.v4 = info } else { result.v6 = info }
        }
        if result.v4 != nil || result.v6 != nil { return result }

        if !dependencies.isConnected() { throw NetworkToolError.offline }
        if let status = dual.rejected ?? v4.rejected ?? v6.rejected { throw NetworkToolError.serverRejected(status) }
        throw NetworkToolError.timedOut
    }

    private enum Step: Sendable {
        case answer(Lookup, hasDetails: Bool)
        /// The last server is taking long: ask the next one as well.
        case hedge
        /// Time is up, for everything or for waiting on the details.
        case expired
    }

    /// Asks the sources in order, all within `timeout`. The next one starts as soon as one fails, or alongside a slow
    /// one, so that a silent server neither uses up the whole time nor gets cut off early. Each request uses a session
    /// of its own (see `live`), so a kept-alive connection cannot make a later lookup report the version of an earlier one.
    private func lookUp(_ sources: [Source], only wanted: PublicAddresses.Version?) async -> Lookup {
        await withTaskGroup(of: Step.self) { group in
            var waiting = sources[...]
            var running = 0
            var detailsPending = false
            var rejected: Int?
            var found = Lookup()
            func expire(after seconds: TimeInterval) {
                group.addTask {
                    try? await Task.sleep(for: .seconds(seconds))
                    return .expired
                }
            }
            func askNext() {
                guard found.info == nil, let source = waiting.popFirst() else { return }
                running += 1
                detailsPending = detailsPending || source.hasDetails
                group.addTask { .answer(await ask(source, only: wanted), hasDetails: source.hasDetails) }
                guard !waiting.isEmpty else { return }
                group.addTask {
                    try? await Task.sleep(for: .seconds(timeout * 0.3))
                    return .hedge
                }
            }
            expire(after: timeout)
            askNext()
            steps: while let step = await group.next() {
                switch step {
                case .expired:
                    break steps
                case .hedge:
                    askNext()
                case .answer(let lookup, let hasDetails):
                    running -= 1
                    if hasDetails { detailsPending = false }
                    rejected = rejected ?? lookup.rejected
                    if let first = found.info {
                        // Only the details of the very same address may be taken over.
                        if hasDetails, var details = lookup.info, Self.sameAddress(details.ip, first.ip) {
                            details.ip = first.ip
                            details.countryCode = details.countryCode ?? first.countryCode
                            found.info = details
                        }
                    } else if lookup.info != nil {
                        found = lookup
                        if !hasDetails, detailsPending { expire(after: timeout * 0.25) }
                    } else {
                        askNext()
                        if running == 0 { break steps }
                    }
                    if found.info != nil, !detailsPending { break steps }
                }
            }
            group.cancelAll()
            found.rejected = rejected
            return found
        }
    }

    private func ask(_ source: Source, only wanted: PublicAddresses.Version?) async -> Lookup {
        var result = Lookup()
        guard !Task.isCancelled, let url = URL(string: source.url),
              let response = await dependencies.fetch(url, "GET") else { return result }
        guard response.status == 200 else {
            result.rejected = response.status
            return result
        }
        guard let meta = source.parse(response.body), let address = meta.ip.flatMap(Self.classify),
              wanted == nil || address.version == wanted else { return result }
        result.version = address.version
        result.info = PublicIPInfo(ip: address.text, provider: meta.provider, asn: meta.asn, city: meta.city,
                                   countryCode: meta.countryCode)
        return result
    }

    /// The protocol version of an address as text, nil if it is none. IPv4-mapped IPv6 counts as IPv4.
    static func classify(_ text: String) -> (version: PublicAddresses.Version, text: String)? {
        if let v4 = IPv4(text) { return (.v4, v4.description) }
        guard let bytes = ipv6Bytes(text) else { return nil }
        if bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
            return (.v4, bytes[12...].map(String.init).joined(separator: "."))
        }
        return (.v6, text)
    }

    private static func ipv6Bytes(_ text: String) -> [UInt8]? {
        var address = in6_addr()
        guard !text.contains("%"), inet_pton(AF_INET6, text, &address) == 1 else { return nil }
        return withUnsafeBytes(of: &address) { Array($0) }
    }

    private static func sameAddress(_ first: String, _ second: String) -> Bool {
        first == second || ipv6Bytes(first).map { $0 == ipv6Bytes(second) } == true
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
