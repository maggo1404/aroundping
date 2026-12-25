import AroundPingCore
import Foundation
import Synchronization
import Testing
@testable import AroundPingNet
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A minimal HTTP/1.1 server on the loopback interface, one thread per connection.
private final class TestServer: Sendable {
    struct Request: Sendable {
        var method: String
        var path: String
        var head: String
        var body: [UInt8]
    }

    struct Reply: Sendable {
        var status = 200
        var headers: [String] = []
        var body: [UInt8] = []
        /// Close the connection without answering.
        var drop = false
    }

    let port: UInt16
    private let listener: Int32
    var url: URL { URL(string: "http://127.0.0.1:\(port)")! }

    init(_ handler: @escaping @Sendable (Request) -> Reply) throws {
        #if canImport(Glibc)
        let stream = Int32(SOCK_STREAM.rawValue)
        signal(SIGPIPE, SIG_IGN)
        #else
        let stream = SOCK_STREAM
        signal(SIGPIPE, SIG_IGN)
        #endif
        let fd = socket(AF_INET, stream, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, length) == 0 && listen(fd, 64) == 0 && getsockname(fd, $0, &length) == 0
            }
        }
        guard bound else { throw NetworkToolError.system(code: errno) }
        listener = fd
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return }
                Thread.detachNewThread { Self.serve(client, handler) }
            }
        }
    }

    func stop() {
        shutdown(listener, 2)
        close(listener)
    }

    private static func serve(_ fd: Int32, _ handler: @Sendable (Request) -> Reply) {
        defer { close(fd) }
        var buffer: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 65536)
        func receive() -> Bool {
            let count = recv(fd, &chunk, chunk.count, 0)
            guard count > 0 else { return false }
            buffer += chunk[..<count]
            return true
        }
        while true {
            var headerEnd: Int?
            while headerEnd == nil {
                headerEnd = buffer.indices.dropLast(3).first { Array(buffer[$0..<$0 + 4]) == [13, 10, 13, 10] }
                if headerEnd == nil, !receive() { return }
            }
            guard let end = headerEnd else { return }
            let head = String(decoding: buffer[..<end], as: UTF8.self)
            buffer.removeFirst(end + 4)
            let lines = head.split(whereSeparator: \.isNewline)
            let first = lines.first?.split(separator: " ") ?? []
            guard first.count >= 2 else { return }
            let length = lines.first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
            if head.lowercased().contains("expect: 100-continue") {
                let go = Array("HTTP/1.1 100 Continue\r\n\r\n".utf8)
                _ = send(fd, go, go.count, 0)
            }
            while buffer.count < length { if !receive() { return } }
            let body = Array(buffer[..<length])
            buffer.removeFirst(length)
            let reply = handler(Request(method: String(first[0]), path: String(first[1]), head: head, body: body))
            if reply.drop { return }
            var out = "HTTP/1.1 \(reply.status) X\r\nContent-Length: \(reply.body.count)\r\n"
            for header in reply.headers { out += header + "\r\n" }
            var bytes = Array((out + "\r\n").utf8)
            if first[0] != "HEAD" { bytes += reply.body }
            var sent = 0
            while sent < bytes.count {
                let count = bytes.withUnsafeBytes { send(fd, $0.baseAddress! + sent, bytes.count - sent, 0) }
                if count <= 0 { return }
                sent += count
            }
        }
    }
}

private let loopback = IPv4("127.0.0.1")!

@Suite(.serialized) struct DiscoveryHTTPTests {
    @Test func capsBodiesAndReadsHeaders() async throws {
        let server = try TestServer { _ in
            .init(headers: ["Server: test/1"], body: [UInt8](repeating: 65, count: 500_000))
        }
        defer { server.stop() }
        let client = LocalHTTPClient()
        defer { client.invalidate() }
        let response = await client.get(server.url, device: loopback, maximumBytes: 1000, timeout: 30)
        #expect(response?.status == 200)
        #expect(response?.server == "test/1")
        #expect(response?.body.count == 1000)
    }

    @Test func followsRedirectsOnlyToTheSameHost() async throws {
        let server = try TestServer { request in
            switch request.path {
            case "/here": .init(status: 302, headers: ["Location: /there"])
            case "/away": .init(status: 302, headers: ["Location: http://192.0.2.1/x"])
            case "/loop": .init(status: 302, headers: ["Location: /loop"])
            default: .init(body: Array("ok".utf8))
            }
        }
        defer { server.stop() }
        let client = LocalHTTPClient()
        defer { client.invalidate() }
        func get(_ path: String) async -> LocalHTTPResponse? {
            await client.get(server.url.appendingPathComponent(path), device: loopback, maximumBytes: 100, timeout: 30)
        }
        #expect(await get("here")?.body == Data("ok".utf8))
        #expect(await get("away")?.status == 302)
        #expect(await get("loop") == nil)
    }

    @Test func timesOutAndCancels() async throws {
        let server = try TestServer { _ in
            usleep(20_000_000)
            return .init()
        }
        defer { server.stop() }
        let client = LocalHTTPClient()
        defer { client.invalidate() }
        let start = ContinuousClock.now
        #expect(await client.get(server.url, device: loopback, maximumBytes: 10, timeout: 0.3) == nil)
        let task = Task { await client.get(server.url, device: loopback, maximumBytes: 10, timeout: 60) }
        task.cancel()
        #expect(await task.value == nil)
        #expect(start.duration(to: .now) < .seconds(15))
    }
}

@Suite(.serialized) struct DiscoveryRouterTests {
    private final class Count: Sendable {
        let value = Mutex(0)
    }

    private func router(mappings: Int, refuse: Bool = false, endCode: Int = 713, dropFrom: Int = .max,
                        drops: Count? = nil, delay: useconds_t = 0,
                        entry: @escaping @Sendable (Int) -> (port: Int, enabled: String) = { ($0, "1") }
    ) throws -> TestServer {
        try TestServer { request in
            if request.method == "GET" {
                let xml = """
                <root><device><serviceList><service>
                <serviceType>urn:schemas-upnp-org:service:WANIPConnection:1</serviceType>
                <controlURL>/control</controlURL></service></serviceList></device></root>
                """
                return .init(body: Array(xml.utf8))
            }
            usleep(delay)
            let soap = String(decoding: request.body, as: UTF8.self)
            let index = soap.components(separatedBy: "<NewPortMappingIndex>").last?.prefix { $0.isNumber }
            guard !refuse, let index = index.flatMap({ Int($0) }), index < mappings else {
                let code = refuse ? 606 : endCode
                return .init(status: 500, body: Array("<e><errorCode>\(code)</errorCode></e>".utf8))
            }
            if index >= dropFrom {
                drops?.value.withLock { $0 += 1 }
                return .init(drop: true)
            }
            let (port, enabled) = entry(index)
            return .init(body: Array("""
            <e><NewExternalPort>\(8000 + port)</NewExternalPort><NewProtocol>tcp</NewProtocol>
            <NewInternalPort>80</NewInternalPort><NewInternalClient>192.168.1.9</NewInternalClient>
            <NewEnabled>\(enabled)</NewEnabled><NewPortMappingDescription>Cam</NewPortMappingDescription></e>
            """.utf8))
        }
    }

    private func audit(_ server: TestServer, budget: TimeInterval = 20) async throws -> RouterAudit {
        let location = server.url.appendingPathComponent("desc.xml").absoluteString
        let auditor = UPnPRouterAuditor(
            tcp: { _, port, _ in (port == 23 ? .open(latency: 0.001) : .noAnswer, 0) },
            confirmAccess: { _ in .reachable }, mappingBudget: budget
        ) {
            var client = IGDClient.live()
            client.udp = { _, _, _, _ in Array("HTTP/1.1 200 OK\r\nLOCATION: \(location)\r\n\r\n".utf8) }
            return client
        }
        return try await auditor.audit(gateway: loopback)
    }

    @Test func readsMappingsUntilTheEnd() async throws {
        let server = try router(mappings: 2)
        defer { server.stop() }
        let result = try await audit(server)
        #expect(result.openPorts == [23])
        #expect(result.portMappings?.map(\.externalPort) == [8000, 8001])
        #expect(result.portMappings?.first == PortMapping(externalPort: 8000, internalPort: 80,
                                                          internalClient: "192.168.1.9", transport: "TCP", label: "Cam"))
    }

    @Test func emptyRefusedAndCapped() async throws {
        let empty = try router(mappings: 0)
        let noSuchEntry = try router(mappings: 0, endCode: 714)
        let refused = try router(mappings: 5, refuse: true)
        let endless = try router(mappings: 100_000)
        defer {
            empty.stop()
            noSuchEntry.stop()
            refused.stop()
            endless.stop()
        }
        #expect(try await audit(empty).portMappings == [])
        #expect(try await audit(noSuchEntry).portMappings == [])
        #expect(try await audit(refused).portMappings == nil)
        #expect(try await audit(endless).portMappings?.count == 200)
    }

    @Test func skipsDisabledAndStopsAtRepeats() async throws {
        // Entry 0 is disabled; from index 2 on the router repeats entry 1.
        let server = try router(mappings: 1000) { index in (min(index, 1), index == 0 ? "0" : "1") }
        defer { server.stop() }
        #expect(try await audit(server).portMappings?.map(\.externalPort) == [8001])
    }

    @Test func keepsWhatWasReadWhenTheListBreaksOff() async throws {
        let attempts = Count()
        let server = try router(mappings: 10, dropFrom: 2, drops: attempts)
        defer { server.stop() }
        #expect(try await audit(server).portMappings?.count == 2)
        // Retried once (URLSession may repeat a dropped request on its own).
        #expect(attempts.value.withLock { $0 } >= 2)
    }

    @Test func keepsWhatWasReadAtTheDeadline() async throws {
        let server = try router(mappings: 100_000, delay: 100_000)
        defer { server.stop() }
        let count = try await audit(server, budget: 3).portMappings?.count ?? 0
        #expect(count >= 1 && count < 200)
    }

    @Test func mergesAllServicesAndIgnoresForeignBase() async throws {
        let server = try TestServer { request in
            if request.method == "GET" {
                if request.path != "/desc.xml" { return .init(status: 404) }
                let xml = """
                <root><URLBase>http://192.0.2.7/</URLBase><device><serviceList>
                <service><serviceType>urn:schemas-upnp-org:service:WANIPConnection:1</serviceType>
                <controlURL>/ip</controlURL></service>
                <service><serviceType>urn:schemas-upnp-org:service:WANPPPConnection:1</serviceType>
                <controlURL>/ppp</controlURL></service>
                </serviceList></device></root>
                """
                return .init(body: Array(xml.utf8))
            }
            let soap = String(decoding: request.body, as: UTF8.self)
            let port = request.path == "/ip" ? 1000 : 2000
            guard soap.contains("<NewPortMappingIndex>0<") else {
                return .init(status: 500, body: Array("<e><errorCode>713</errorCode></e>".utf8))
            }
            return .init(body: Array("""
            <e><NewExternalPort>\(port)</NewExternalPort><NewInternalPort>1</NewInternalPort>
            <NewInternalClient>192.168.1.2</NewInternalClient></e>
            """.utf8))
        }
        defer { server.stop() }
        #expect(try await audit(server).portMappings?.map(\.externalPort) == [1000, 2000])
    }

    @Test func triesUsualPlacesAfterABrokenLocation() async throws {
        let fetched = Mutex<[String]>([])
        var client = IGDClient(udp: { _, _, _, _ in
            Array("HTTP/1.1 200 OK\r\nLOCATION: http://127.0.0.1:1/broken\r\n\r\n".utf8)
        }, get: { url, _, _, _ in
            fetched.withLock { $0.append(url.path) }
            return nil
        }, send: { _, _, _ in nil })
        client.close = {}
        #expect(await client.portMappings(gateway: loopback, deadline: .now + .seconds(5)) == nil)
        #expect(fetched.withLock { $0 } == ["/broken", "/igddesc.xml", "/rootDesc.xml"])
    }

    private func silent(_ verdict: @escaping @Sendable () -> LocalAccess.Verdict,
                        tcp: @escaping @Sendable () -> TCPProbe.Outcome = { .noAnswer }) -> UPnPRouterAuditor {
        UPnPRouterAuditor(tcp: { _, _, _ in (tcp(), 0) }, confirmAccess: { _ in verdict() }) {
            IGDClient(udp: { _, _, _, _ in nil }, get: { _, _, _, _ in nil }, send: { _, _, _ in nil })
        }
    }

    @Test func aSilentRouterIsNoAllClear() async {
        await #expect(throws: NetworkToolError.timedOut) {
            try await silent({ .reachable }).audit(gateway: loopback)
        }
        await #expect(throws: NetworkToolError.localNetworkDenied) {
            try await silent({ .denied }).audit(gateway: loopback)
        }
    }

    @Test func refusedPortsOrAGrantedPromptGiveAResult() async throws {
        let refused = try await silent({ .denied }, tcp: { .refused(latency: 0) }).audit(gateway: loopback)
        #expect(refused.openPorts.isEmpty && refused.portMappings == nil)
        let answered = Mutex(false)
        let granted = try await silent({ answered.withLock { $0 = true }; return .granted },
                                       tcp: { answered.withLock { $0 } ? .open(latency: 0) : .noAnswer })
            .audit(gateway: loopback)
        #expect(!granted.openPorts.isEmpty)
    }
}

@Suite(.serialized) struct DiscoverySpeedTestTests {
    private func speedTest(_ server: TestServer, duration: TimeInterval = 1, cap: Int = .max,
                           connected: Bool = true, patient: Bool = false) -> CloudflareSpeedTest {
        CloudflareSpeedTest(configuration: .init(base: server.url, phaseDuration: duration, streams: 3,
                                                 latencySamples: 4,
                                                 latencyTimeout: patient ? 60 : 5,
                                                 stallTimeout: patient ? 60 : nil, cellularByteCap: cap,
                                                 isConnected: { connected }))
    }

    private func cloudflare(delay: useconds_t = 2000) throws -> TestServer {
        try TestServer { request in
            usleep(delay)
            if request.path.hasPrefix("/__down") {
                let bytes = Int(request.path.split(separator: "=").last ?? "") ?? 0
                return .init(body: [UInt8](repeating: 0, count: min(bytes, 1_000_000)))
            }
            if request.path == "/__up" {
                return .init()
            }
            if request.path == "/meta" {
                return .init(body: Array(#"{"asOrganization":"Test ISP","colo":"FRA"}"#.utf8))
            }
            return .init(status: 404)
        }
    }

    @Test func measuresBothDirections() async throws {
        let server = try cloudflare()
        defer { server.stop() }
        // A loaded machine can pause the loopback server for seconds; that is not what this test is about.
        var events: [SpeedTestEvent] = []
        for try await event in speedTest(server, duration: 5, patient: true).run(kind: .wifi) { events.append(event) }

        guard case .latency = events.first, case .finished(let result) = events.last else {
            Issue.record("unexpected order: \(events)")
            return
        }
        #expect(result.download > 1_000_000)
        #expect((result.upload ?? 0) > 100_000)
        #expect(result.latency > 0 && result.latency < 10)
        #expect(result.provider == "Test ISP")
        #expect(result.serverLocation == "FRA")
        #expect(events.contains { if case .downloading = $0 { true } else { false } })
        let uploads = events.compactMap { if case .uploading(_, let progress) = $0 { progress } else { nil } }
        #expect(!uploads.isEmpty)
        #expect(uploads == uploads.sorted())
    }

    @Test func reportsRejection() async throws {
        let server = try TestServer { request in
            request.path.hasSuffix("bytes=0") ? .init() : .init(status: 429, body: [1, 2, 3])
        }
        defer { server.stop() }
        await #expect(throws: NetworkToolError.serverRejected(429)) {
            for try await _ in speedTest(server).run(kind: .wifi) {}
        }
    }

    private func result(of test: CloudflareSpeedTest, kind: NetworkInfo.Kind = .wifi) async throws -> SpeedTestResult? {
        var result: SpeedTestResult?
        for try await case .finished(let value) in test.run(kind: kind) { result = value }
        return result
    }

    @Test func keepsTheDownloadWhenTheUploadFails() async throws {
        let server = try TestServer { request in
            usleep(2000)
            if request.path == "/__up" { return .init(status: 500) }
            return .init(body: [UInt8](repeating: 0, count: request.path.hasSuffix("bytes=0") ? 0 : 100_000))
        }
        defer { server.stop() }
        let result = try await result(of: speedTest(server))
        #expect((result?.download ?? 0) > 1_000_000)
        #expect(result != nil && result?.upload == nil)
    }

    @Test func throwsWhenTheConnectionIsLost() async throws {
        let count = Mutex(0)
        let server = try TestServer { request in
            usleep(20_000)
            if request.path.hasSuffix("bytes=0") { return .init() }
            if request.path.hasPrefix("/__down") {
                let served = count.withLock { $0 += 1; return $0 }
                return served > 6 ? .init(drop: true) : .init(body: [UInt8](repeating: 0, count: 100_000))
            }
            return .init(status: 404)
        }
        defer { server.stop() }
        await #expect(throws: NetworkToolError.self) { try await result(of: speedTest(server, duration: 10)) }
    }

    @Test func capsMobileData() async throws {
        let server = try cloudflare()
        defer { server.stop() }
        let start = ContinuousClock.now
        let result = try await result(of: speedTest(server, duration: 60, cap: 2_000_000), kind: .cellular)
        #expect(start.duration(to: .now) < .seconds(40))
        #expect((result?.download ?? 0) > 1_000_000)
        #expect((result?.upload ?? 0) > 100_000)
    }

    @Test func reportsOffline() async throws {
        let server = try cloudflare()
        server.stop()
        await #expect(throws: NetworkToolError.offline) {
            try await result(of: speedTest(server, connected: false))
        }
    }

    @Test func failsWithoutServer() async throws {
        let server = try cloudflare()
        server.stop()
        await #expect(throws: NetworkToolError.self) {
            for try await _ in speedTest(server).run(kind: .wifi) {}
        }
    }

    @Test func cancelsPromptly() async throws {
        let server = try cloudflare()
        defer { server.stop() }
        let test = speedTest(server, duration: 30)
        let task = Task {
            for try await _ in test.run(kind: .wifi) {}
        }
        try await Task.sleep(for: .milliseconds(400))
        let start = ContinuousClock.now
        task.cancel()
        _ = try? await task.value
        #expect(start.duration(to: .now) < .seconds(15))
    }
}

@Suite struct DiscoveryInternetTests {
    private func probe(fetch: @escaping @Sendable (URL, String) async -> (status: Int, body: Data)?,
                       reachable: Bool = true, connected: Bool = true,
                       timeout: TimeInterval = 0.3) -> InternetProbe {
        InternetProbe(dependencies: .init(
            fetch: fetch,
            ping: { _ in false },
            tcp: { _, port, _ in reachable && (port == 443) ? .open(latency: 0.01) : .noAnswer },
            resolve: { _, _ in
                if !reachable { try? await Task.sleep(for: .seconds(30)) }
                return reachable
            },
            isConnected: { connected }), timeout: timeout)
    }

    /// Answers by host name, like the real services would.
    private func addresses(_ answers: [String: (Int, String)], hanging: Set<String> = [], connected: Bool = true,
                           asked: Asked = Asked(), timeout: TimeInterval = 30) -> InternetProbe {
        probe(fetch: { url, _ in
            let host = url.host ?? ""
            asked.add(host)
            if hanging.contains(host) { try? await Task.sleep(for: .seconds(600)) }
            return answers[host].map { (status: $0.0, body: Data($0.1.utf8)) }
        }, connected: connected, timeout: timeout)
    }

    private final class Asked: Sendable {
        let hosts = Mutex<[String]>([])
        func add(_ host: String) { hosts.withLock { $0.append(host) } }
    }

    private static let v4Trace = (200, "ip=203.0.113.7\nloc=DE\ncolo=FRA\n")
    private static let v6Trace = (200, "ip=2001:db8::7\nloc=DE\ncolo=FRA\n")
    private static func meta(_ ip: String) -> (Int, String) {
        (200, #"{"clientIp":""# + ip + #"","asOrganization":"ISP","asn":64500,"city":"Berlin"}"#)
    }
    private static let everything: [String: (Int, String)] = [
        "1.1.1.1": v4Trace, "2606:4700:4700::1111": v6Trace, "speed.cloudflare.com": meta("2001:0db8:0::7"),
    ]

    @Test func findsBothVersionsAndThePreferredOne() async throws {
        let result = try await addresses(Self.everything).publicAddresses()
        #expect(result.primary == .v6)
        #expect(result.v4 == PublicIPInfo(ip: "203.0.113.7", countryCode: "DE"))
        // Same address written differently: the details are combined.
        #expect(result.v6 == PublicIPInfo(ip: "2001:0db8:0::7", provider: "ISP", asn: 64500, city: "Berlin",
                                          countryCode: "DE"))
    }

    @Test func thePreferredAddressWinsWhenTheLookupsDiffer() async throws {
        var answers = Self.everything
        answers["speed.cloudflare.com"] = Self.meta("203.0.113.99")
        let result = try await addresses(answers).publicAddresses()
        #expect(result.primary == .v4)
        #expect(result.v4 == PublicIPInfo(ip: "203.0.113.99", provider: "ISP", asn: 64500, city: "Berlin"))
        #expect(result.v6?.ip == "2001:db8::7")
    }

    @Test(arguments: [false, true])
    func aMissingVersionIsNoError(silent: Bool) async throws {
        var answers = Self.everything
        answers["2606:4700:4700::1111"] = nil
        answers["speed.cloudflare.com"] = Self.meta("::ffff:203.0.113.7")
        let hanging: Set<String> = silent ? ["2606:4700:4700::1111", "api6.ipify.org"] : []
        let start = ContinuousClock.now
        let result = try await addresses(answers, hanging: hanging, timeout: silent ? 3 : 30).publicAddresses()
        #expect(start.duration(to: .now) < .seconds(20))
        #expect(result.v6 == nil)
        #expect(result.primary == .v4)
        // IPv4-mapped is IPv4.
        #expect(result.v4?.ip == "203.0.113.7" && result.v4?.provider == "ISP")
    }

    @Test func aSilentServerLeavesTimeForTheFallback() async throws {
        let asked = Asked()
        let result = try await addresses(["api.ipify.org": (200, #"{"ip":"198.51.100.4"}"#)], hanging: ["1.1.1.1"],
                                         asked: asked, timeout: 10).publicAddresses()
        #expect(result == PublicAddresses(v4: PublicIPInfo(ip: "198.51.100.4")))
        #expect(asked.hosts.withLock { $0.contains("api6.ipify.org") && $0.contains("api64.ipify.org") })
    }

    @Test(arguments: ["203.0.113.99", "198.51.100.1"])
    func waitsBrieflyForTheProviderDetails(metaAddress: String) async throws {
        let order = Asked()
        let probe = probe(fetch: { url, _ in
            switch url.host {
            case "www.cloudflare.com": return (200, Data("ip=203.0.113.99\nloc=DE\n".utf8))
            case "speed.cloudflare.com":
                // Slower than the hedged trace, faster than the grace period.
                try? await Task.sleep(for: .seconds(4))
                order.add("meta")
                return (200, Data(Self.meta(metaAddress).1.utf8))
            default: return nil
            }
        }, timeout: 12)
        let result = try await probe.publicAddresses()
        #expect(result.v4?.ip == "203.0.113.99")
        #expect(result.v4?.countryCode == "DE" || result.v4?.city == "Berlin")
        #expect(result.v4?.provider == (metaAddress == "203.0.113.99" ? "ISP" : nil))
    }

    @Test func doesNotWaitForSilentDetails() async throws {
        let start = ContinuousClock.now
        let probe = addresses(["www.cloudflare.com": (200, "ip=203.0.113.99\n")],
                              hanging: ["speed.cloudflare.com"], timeout: 8)
        #expect(try await probe.publicAddresses().v4?.ip == "203.0.113.99")
        #expect(start.duration(to: .now) < .seconds(30))
    }

    @Test func answersOfTheWrongVersionDoNotCount() async throws {
        let answers: [String: (Int, String)] = [
            "1.1.1.1": Self.v6Trace, "api.ipify.org": (200, #"{"ip":"1.2.3"}"#),
            "2606:4700:4700::1111": Self.v4Trace, "api6.ipify.org": (200, #"{"ip":"2001::db8::1"}"#),
            "api64.ipify.org": (200, #"{"ip":"198.51.100.9"}"#),
        ]
        let result = try await addresses(answers).publicAddresses()
        #expect(result == PublicAddresses(v4: PublicIPInfo(ip: "198.51.100.9"), primary: .v4))
    }

    @Test func publicAddressFails() async {
        await #expect(throws: NetworkToolError.timedOut) { try await addresses([:]).publicAddresses() }
        await #expect(throws: NetworkToolError.serverRejected(500)) {
            try await addresses(["1.1.1.1": (500, "")]).publicAddresses()
        }
        await #expect(throws: NetworkToolError.offline) {
            try await addresses([:], connected: false).publicAddresses()
        }
    }

    @Test func publicAddressLookupCanBeCancelled() async {
        let probe = addresses([:], hanging: ["1.1.1.1", "2606:4700:4700::1111", "speed.cloudflare.com"], timeout: 600)
        let task = Task { try await probe.publicAddresses() }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// A captive portal accepts the connection but cannot answer for 1.1.1.1.
    @Test func openPortAloneIsNoInternet() async {
        for response: (status: Int, body: Data)? in [nil, (200, Data("<html>Sign in</html>".utf8)),
                                                     (302, Data("ip=203.0.113.1".utf8))] {
            var results: [ConnectivityCheck.Target: Bool] = [:]
            for await check in probe(fetch: { _, _ in response }, timeout: 30).checkConnectivity(gateway: nil) {
                results[check.target] = check.isReachable
            }
            #expect(results[.internet] == false)
        }
    }

    @Test(arguments: [IPv4(rawValue: 0xC0A8_0101), nil])
    func dnsCheckAsksTheRouter(gateway: IPv4?) async {
        let asked = Mutex<[String?]>([])
        let probe = InternetProbe(dependencies: .init(
            fetch: { _, _ in nil }, ping: { _ in false }, tcp: { _, _, _ in .noAnswer },
            resolve: { _, server in
                asked.withLock { $0.append(server) }
                return false
            },
            isConnected: { true }), timeout: 30)
        for await _ in probe.checkConnectivity(gateway: gateway) {}
        #expect(asked.withLock { $0 } == [gateway?.description])
    }

    @Test func reportsEveryTarget() async {
        var results: [ConnectivityCheck.Target: Bool] = [:]
        for await check in probe(fetch: { url, _ in url.host == "1.1.1.1" ? (200, Data("ip=203.0.113.1\ncolo=FRA\n".utf8)) : (403, Data()) }, timeout: 30).checkConnectivity(gateway: gatewayAddress) {
            results[check.target] = check.isReachable
        }
        #expect(results.count == ConnectivityCheck.Target.allCases.count)
        #expect(results.values.allSatisfy { $0 })
    }

    @Test func offlineTimesOutPerTarget() async {
        var results: [ConnectivityCheck] = []
        let start = ContinuousClock.now
        for await check in probe(fetch: { _, _ in nil }, reachable: false).checkConnectivity(gateway: nil) {
            results.append(check)
        }
        #expect(results.count == ConnectivityCheck.Target.allCases.count - 1)
        #expect(results.allSatisfy { !$0.isReachable && $0.latency == nil })
        #expect(start.duration(to: .now) < .seconds(15))
    }

    private var gatewayAddress: IPv4 { IPv4(rawValue: 0xC0A8_0101) }
}
