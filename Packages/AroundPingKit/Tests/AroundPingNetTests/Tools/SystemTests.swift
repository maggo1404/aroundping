import AroundPingCore
import Foundation
import Testing
@testable import AroundPingNet

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

private func interface(_ name: String, _ ip: String, _ mask: String, pointToPoint: Bool = false) -> InterfaceAddress {
    InterfaceAddress(name: name, isUp: true, isLoopback: false, isPointToPoint: pointToPoint,
                     ipv4: IPv4(ip), netmask: IPv4(mask), ipv6: nil)
}

@Suite struct NetworkInfoTests {
    @Test func picksTheWiFiNetworkAndSkipsTunnels() throws {
        let interfaces = [
            interface("utun3", "10.8.0.2", "255.255.255.0", pointToPoint: true),
            interface("pdp_ip0", "10.1.2.3", "255.255.255.255"),
            interface("bridge100", "172.20.10.1", "255.255.255.240"),
            interface("en2", "169.254.3.4", "255.255.0.0"),
            interface("en0", "192.168.1.23", "255.255.255.0"),
        ]
        var hints = SystemNetworkInfo.PathHints()
        hints.gateways = [try #require(IPv4("10.8.0.1")), try #require(IPv4("192.168.1.1"))]
        let info = try #require(SystemNetworkInfo.build(interfaces: interfaces, hints: hints, dnsServers: [], isDarwin: true))
        #expect(info.interface == "en0")
        #expect(info.kind == .wifi)
        #expect(info.subnet.description == "192.168.1.0/24")
        #expect(info.gateway == IPv4("192.168.1.1"))
        #expect(info.dnsServers == ["192.168.1.1"])
    }

    @Test func noLocalNetwork() {
        let interfaces = [
            interface("pdp_ip0", "10.1.2.3", "255.255.255.255"),
            interface("en0", "192.168.1.23", "255.255.255.255"),
        ]
        #expect(SystemNetworkInfo.build(interfaces: interfaces, hints: .init(), dnsServers: [], isDarwin: true) == nil)
    }

    @Test func readsTheRealInterfaces() async {
        #expect(!InterfaceAddress.all().isEmpty)
        _ = await SystemNetworkInfo().currentNetwork()
    }

    @Test func deniedOnlyForAttachedPrivateHostsOnDarwin() throws {
        let interfaces = [interface("en0", "192.168.1.23", "255.255.255.0")]
        let near = try #require(IPv4("192.168.1.9"))
        func denied(_ code: Int32, _ ip: IPv4, darwin: Bool = true) -> Bool {
            LocalNetwork.looksDenied(code, destination: ip, interfaces: interfaces, isDarwin: darwin)
        }
        #expect(denied(EHOSTUNREACH, near))
        #expect(denied(EPERM, near))
        #expect(!denied(ENETUNREACH, near))
        #expect(!denied(EHOSTUNREACH, near, darwin: false))
        #expect(!denied(EHOSTUNREACH, try #require(IPv4("10.0.0.1"))))
        #expect(!denied(EHOSTUNREACH, try #require(IPv4("8.8.8.8"))))
    }
}

/// Records sends and fails for the addresses in `refused`.
// @unchecked: guarded by `lock`.
private final class SendLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(payload: [UInt8], target: String)] = []
    var targets: [String] { lock.withLock { entries.map(\.target) } }
    var payloads: [[UInt8]] { lock.withLock { entries.map(\.payload) } }

    func sender(refusing refused: Set<String>) -> WakeOnLANSender {
        WakeOnLANSender(access: access()) { payload, endpoint in
            let target = "\(endpoint.addressString):\(endpoint.port)"
            self.lock.withLock { self.entries.append((payload, target)) }
            return refused.contains(endpoint.addressString) ? EPERM : 0
        }
    }
}

@Suite struct WakeOnLANTests {
    private let mac = MACAddress(bytes: [1, 2, 3, 4, 5, 6])!
    private let subnet = Subnet(containing: IPv4(rawValue: 0xC0A8_0100), prefix: 24)
    private let host = IPv4(rawValue: 0xC0A8_0109)

    @Test func magicPacket() {
        let packet = WakeOnLANSender.magicPacket(for: mac)
        #expect(packet.count == 102)
        #expect(packet.prefix(6).allSatisfy { $0 == 0xFF })
        #expect(Array(packet.suffix(6)) == mac.bytes)
        #expect(Array(packet[6..<12]) == mac.bytes)
    }

    @Test func broadcastsToBothAddressesAndPorts() async throws {
        let log = SendLog()
        let result = try await log.sender(refusing: []).wake(mac, subnet: subnet, lastKnownIP: host)
        #expect(result == .broadcast)
        #expect(log.targets == ["192.168.1.255:9", "192.168.1.255:7", "255.255.255.255:9", "255.255.255.255:7"])
    }

    @Test func fallsBackToUnicast() async throws {
        let log = SendLog()
        let sender = log.sender(refusing: ["192.168.1.255", "255.255.255.255"])
        #expect(try await sender.wake(mac, subnet: subnet, lastKnownIP: host) == .unicastOnly)
        #expect(log.targets.suffix(2) == ["192.168.1.9:9", "192.168.1.9:7"])
    }

    @Test(arguments: [EPERM, EHOSTUNREACH, EACCES])
    func refusedBroadcastWithoutAKnownAddress(code: Int32) async {
        let sender = WakeOnLANSender(access: access()) { _, _ in code }
        await #expect(throws: NetworkToolError.broadcastNotAllowed) {
            _ = try await sender.wake(mac, subnet: subnet, lastKnownIP: nil)
        }
    }

    @Test func otherSendErrorsStaySystemErrors() async {
        let offline = WakeOnLANSender(access: access()) { _, _ in ENETUNREACH }
        await #expect(throws: NetworkToolError.system(code: ENETUNREACH)) {
            _ = try await offline.wake(mac, subnet: subnet, lastKnownIP: nil)
        }
        let nothing = SendLog().sender(refusing: ["192.168.1.255", "255.255.255.255", "192.168.1.9"])
        // The witnesses answer, so the refused unicast says nothing about the permission.
        await #expect(throws: NetworkToolError.system(code: EPERM)) {
            _ = try await nothing.wake(mac, subnet: subnet, lastKnownIP: host)
        }
    }


    @Test(arguments: [EHOSTUNREACH, EHOSTDOWN])
    func unreachableSleeperAfterRefusedBroadcast(code: Int32) async {
        let sender = WakeOnLANSender(access: access()) { _, endpoint in
            endpoint.ipv4 == IPv4("192.168.1.9") ? code : EPERM
        }
        await #expect(throws: NetworkToolError.broadcastNotAllowed) {
            _ = try await sender.wake(mac, subnet: subnet, lastKnownIP: host)
        }
    }

    @Test func otherSubnetsAreNotOurs() async {
        let log = SendLog()
        let elsewhere = Subnet(containing: IPv4(rawValue: 0x0A00_0000), prefix: 24)
        await #expect(throws: NetworkToolError.noLocalNetwork) {
            _ = try await log.sender(refusing: []).wake(mac, subnet: elsewhere, lastKnownIP: nil)
        }
        #expect(log.targets.isEmpty)
    }
}

@Suite struct PathInterfaceTests {
    @Test func listsActiveInterfacesDefaultRouteFirst() {
        func interface(_ name: String, up: Bool = true, loopback: Bool = false, ip: String?) -> InterfaceAddress {
            InterfaceAddress(name: name, isUp: up, isLoopback: loopback, isPointToPoint: false,
                             ipv4: ip.flatMap { IPv4($0) })
        }
        let list = [
            interface("lo", loopback: true, ip: "127.0.0.1"), interface("eth0", ip: "192.168.1.2"),
            interface("tun0", ip: "10.8.0.2"), interface("tun0", ip: nil), interface("eth1", up: false, ip: nil),
        ]
        #expect(SystemNetworkInfo.activeNames(list, preferred: ["tun0", "gone0"]) == ["tun0"])
        #expect(SystemNetworkInfo.activeNames(list, preferred: ["eth0"]) == ["eth0", "tun0"])
        #expect(SystemNetworkInfo.activeNames([list[0]], preferred: []) == [])
    }
}
