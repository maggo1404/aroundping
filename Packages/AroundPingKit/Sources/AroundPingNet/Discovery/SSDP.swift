import AroundPingCore
import Foundation

/// Unicast SSDP. Multicast discovery needs an entitlement that free accounts do not get.
enum SSDP {
    static let port: UInt16 = 1900

    struct Response: Equatable, Sendable {
        var location: URL?
    }

    static func searchRequest(host: IPv4, target: String = "ssdp:all") -> [UInt8] {
        Array("M-SEARCH * HTTP/1.1\r\nHOST: \(host):1900\r\nMAN: \"ssdp:discover\"\r\nMX: 1\r\nST: \(target)\r\n\r\n".utf8)
    }

    static func parse(_ bytes: [UInt8]) -> Response? {
        guard bytes.count <= 8192 else { return nil }
        let lines = String(decoding: bytes, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let status = lines.first, status.hasPrefix("HTTP/1."), status.split(separator: " ").dropFirst().first == "200"
        else { return nil }
        var response = Response()
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let value = String(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces).prefix(512))
            guard !value.isEmpty else { continue }
            switch line[..<colon].lowercased() {
            case "location": response.location = URL(string: value)
            default: break
            }
        }
        return response
    }

    /// A device may only point to itself. Anything else would let a stranger on the network steer our requests.
    static func isTrusted(_ url: URL, device: IPv4) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              url.user == nil, url.password == nil, let host = url.host else { return false }
        return IPv4(host) == device
    }
}
