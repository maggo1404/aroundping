import Foundation
import Testing
@testable import AroundPingCore

@Suite struct RemoteRangeTests {
    @Test(arguments: [
        ("192.168.1.0/24", "192.168.1.0/24"), (" 192.168.1.17/24 \n", "192.168.1.0/24"), ("10.20.30.40/22", "10.20.28.0/22"),
        ("172.16.0.0/22", "172.16.0.0/22"), ("172.31.255.255/32", "172.31.255.255/32"), ("100.64.0.0/24", "100.64.0.0/24"),
        ("100.127.255.0/24", "100.127.255.0/24"), ("169.254.1.0/31", "169.254.1.0/31"),
    ])
    func acceptsPrivateRanges(text: String, expected: String) throws {
        #expect(try RemoteRange.parse(text).get().description == expected)
    }

    @Test(arguments: [
        "", "192.168.1.0", "192.168.1.0/", "/24", "192.168.1/24", "192.168.1.0/33", "192.168.1.0/-1", "192.168.1.0/+24",
        "192.168.1.0/024", "192.168.1.0/24/1", "192.168.1.0 /24", "256.1.1.1/24", "nas.local/24", "192.168.1.0/２４",
    ])
    func rejectsMalformedText(text: String) {
        #expect(RemoteRange.parse(text) == .failure(.malformed))
    }

    @Test(arguments: ["192.168.0.0/21", "10.0.0.0/8", "0.0.0.0/0"])
    func rejectsLargeRanges(text: String) {
        #expect(RemoteRange.parse(text) == .failure(.tooLarge))
    }

    @Test(arguments: [
        "8.8.8.0/24", "172.15.255.0/24", "172.32.0.0/24", "192.169.0.0/24", "100.63.255.0/24", "100.128.0.0/24",
        "127.0.0.0/24", "224.0.0.0/24", "11.0.0.0/22",
    ])
    func rejectsPublicRanges(text: String) {
        #expect(RemoteRange.parse(text) == .failure(.notPrivate))
    }
}

@Suite struct DemoRemoteScanTests {
    private func scan(_ range: String, dnsServer: String?) async throws -> (devices: [DeviceObservation], silent: Int) {
        let subnet = try RemoteRange.parse(range).get()
        var devices: [IPv4: DeviceObservation] = [:]
        var silent = 0
        for try await event in NetworkServices.demo.scanner.scanRemote(subnet, dnsServer: dnsServer, options: ScanOptions()) {
            switch event {
            case .observed(let observation):
                #expect(subnet.contains(observation.ip))
                devices[observation.ip] = observation
            case .dnsServerSilent: silent += 1
            case .dnsServerDenied: Issue.record("the demo never denies")
            case .progress: break
            }
        }
        return (Array(devices.values), silent)
    }

    @Test func findsNamedDevicesInsideTheRange() async throws {
        let result = try await scan("10.1.2.0/24", dnsServer: nil)
        #expect(result.devices.count == 6)
        #expect(result.devices.contains { $0.reverseDNSName == "nas.office.example" })
        #expect(!result.devices.contains { $0.isSelf || $0.isGateway })
        #expect(result.silent == 0)
    }

    @Test(arguments: [("10.1.2.8/29", 3), ("10.1.2.9/32", 1), ("10.1.2.8/31", 2)])
    func smallRangesHoldFewer(range: String, count: Int) async throws {
        #expect(try await scan(range, dnsServer: nil).devices.count == count)
    }

    @Test func oneRangeIsSlowForTheUITest() async throws {
        let subnet = try RemoteRange.parse("10.20.40.0/24").get()
        let start = ContinuousClock.now
        var first: Duration?
        var devices: Set<IPv4> = []
        var progress: [Double] = []
        for try await event in NetworkServices.demo.scanner.scanRemote(subnet, dnsServer: nil, options: ScanOptions()) {
            switch event {
            case .observed(let observation):
                first = first ?? start.duration(to: .now)
                devices.insert(observation.ip)
            case .progress(let value): progress.append(value)
            case .dnsServerSilent, .dnsServerDenied: break
            }
        }
        #expect(try #require(first) < .seconds(10))
        #expect(start.duration(to: .now) >= .seconds(17))
        #expect(devices.count == 6)
        #expect(progress == progress.sorted())
        #expect(progress.last == 1)
        #expect(progress.count > 50)
    }

    @Test func theDocumentationAddressStandsForASilentServer() async throws {
        let result = try await scan("10.1.2.0/24", dnsServer: "192.0.2.1")
        #expect(result.silent == 1)
        #expect(result.devices.allSatisfy { $0.reverseDNSName == nil && $0.netbiosName == nil })
    }
}
