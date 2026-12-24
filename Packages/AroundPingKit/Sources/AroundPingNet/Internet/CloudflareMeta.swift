import AroundPingCore
import Foundation

/// Parsers for the two ways Cloudflare tells a client who it is, plus ipify as a fallback.
enum CloudflareMeta {
    struct Info: Equatable, Sendable {
        var ip: String?
        var provider: String?
        var asn: Int?
        var city: String?
        var countryCode: String?
        var colo: String?
    }

    /// `/meta`, also understands ipify's `{"ip": ...}`.
    static func parse(json data: Data) -> Info? {
        guard data.count <= 64 * 1024,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        func text(_ value: Any?) -> String? {
            guard let string = value as? String, !string.isEmpty else { return nil }
            return String(string.prefix(128))
        }
        let colo = object["colo"]
        let info = Info(ip: address(text(object["clientIp"]) ?? text(object["ip"])),
                        provider: text(object["asOrganization"]),
                        asn: (object["asn"] as? Int) ?? text(object["asn"]).flatMap { Int($0) },
                        city: text(object["city"]), countryCode: text(object["country"]),
                        colo: text(colo) ?? text((colo as? [String: Any])?["iata"]))
        return info == Info() ? nil : info
    }

    /// `/cdn-cgi/trace`: one `key=value` per line.
    static func parse(trace data: Data) -> Info? {
        guard data.count <= 64 * 1024 else { return nil }
        var values: [Substring: String] = [:]
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            guard let equals = line.firstIndex(of: "=") else { continue }
            values[line[..<equals]] = String(line[line.index(after: equals)...].prefix(128))
        }
        let info = Info(ip: address(values["ip"]), countryCode: values["loc"], colo: values["colo"])
        return info.ip == nil && info.colo == nil ? nil : info
    }

    /// Only something that looks like an address may be shown as one.
    private static func address(_ text: String?) -> String? {
        guard let text, text.utf8.count <= 45, text.contains(where: { $0 == "." || $0 == ":" }),
              text.allSatisfy({ $0.isHexDigit || $0 == "." || $0 == ":" }) else { return nil }
        return text
    }
}
