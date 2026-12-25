import Foundation

public enum DeviceExport {
    /// RFC 4180 CSV. Cells that a spreadsheet would run as a formula are prefixed with an apostrophe.
    public static func csv(_ d: [Device]) -> String {
        let header = ["Name", "Type", "IP address", "MAC address", "Vendor", "Model", "Hostname", "Open ports",
                      "Online", "Known", "Favorite", "First seen", "Last seen", "Notes"]
        let style = Date.ISO8601FormatStyle()
        let rows = d.map { device -> [String] in
            let o = device.observation
            return [
                device.displayName, device.type.rawValue, device.ip.description, device.mac?.description ?? "",
                device.identity.vendor ?? "", device.identity.model ?? "",
                o.mdnsName ?? o.reverseDNSName ?? o.netbiosName ?? "",
                o.openPorts.sorted().map(String.init).joined(separator: " "),
                device.isOnline ? "yes" : "no", device.isKnown ? "yes" : "no", device.isFavorite ? "yes" : "no",
                device.firstSeen.formatted(style), device.lastSeen.formatted(style), device.notes,
            ]
        }
        // The byte order mark makes spreadsheet apps read the file as UTF-8.
        return "\u{FEFF}" + ([header] + rows).map { $0.map(cell).joined(separator: ",") + "\r\n" }.joined()
    }

    public static func json(_ d: [Device]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(d)
    }

    private static func cell(_ value: String) -> String {
        var text = value
        // Scalars, not Characters: "\r\n" is one Character and would slip past these checks.
        let start = text.unicodeScalars.first { $0 != " " }
        if let start, "=+-@\t\r\n＝＋－＠".unicodeScalars.contains(start) { text = "'" + text }
        guard text.unicodeScalars.contains(where: { ",;\t\"\r\n".unicodeScalars.contains($0) }) else { return text }
        var quoted = "\""
        for scalar in text.unicodeScalars {
            if scalar == "\"" { quoted += "\"\"" } else { quoted.unicodeScalars.append(scalar) }
        }
        return quoted + "\""
    }
}
