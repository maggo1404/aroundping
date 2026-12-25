import Foundation

/// The title of a device's web page, often its product name.
enum HTMLTitle {
    static let maximumBytes = 64 * 1024

    static func extract(from data: Data, contentType: String? = nil) -> String? {
        var bytes = [UInt8](data.prefix(maximumBytes))
        let html = decode(&bytes, contentType: contentType)
        var rest = Substring(html)
        while let open = rest.firstIndex(of: "<") {
            rest = rest[open...]
            if rest.hasPrefix("<!--") {
                guard let end = rest.range(of: "-->") else { return nil }
                rest = rest[end.upperBound...]
            } else if isTag(rest, "<script") || isTag(rest, "<style") {
                let closing = isTag(rest, "<script") ? "</script" : "</style"
                guard let end = rest.range(of: closing, options: .caseInsensitive) else { return nil }
                rest = rest[end.upperBound...]
            } else if isTag(rest, "<title") {
                guard let start = rest.firstIndex(of: ">") else { return nil }
                let body = rest[rest.index(after: start)...]
                guard let end = body.range(of: "</title", options: .caseInsensitive) else { return nil }
                return clean(String(body[..<end.lowerBound].prefix(1000)))
            } else {
                rest = rest.dropFirst()
            }
        }
        return nil
    }

    private static func isTag(_ text: Substring, _ tag: String) -> Bool {
        let head = text.prefix(tag.count + 1)
        guard head.count == tag.count + 1, head.dropLast().lowercased() == tag, let next = head.last else { return false }
        return next == ">" || next == "/" || next.isWhitespace
    }

    private static func decode(_ bytes: inout [UInt8], contentType: String?) -> String {
        let declared = charset(in: contentType ?? "")
            ?? charset(in: String(decoding: bytes.prefix(2048), as: UTF8.self))
        switch declared {
        case "iso-8859-1", "latin1", "us-ascii", "iso-8859-15", "windows-1252", "cp1252":
            return latin1(bytes)
        default:
            // The size cap may have cut a character in half.
            for drop in 0...min(3, bytes.count) {
                if let text = String(validatingUTF8Bytes: bytes.dropLast(drop)) { return text }
            }
            return latin1(bytes)
        }
    }

    private static func latin1(_ bytes: [UInt8]) -> String {
        String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) }))
    }

    private static func charset(in text: String) -> String? {
        guard let range = text.range(of: "charset=", options: .caseInsensitive) else { return nil }
        let value = text[range.upperBound...].drop { $0 == "\"" || $0 == "'" }
            .prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return value.isEmpty ? nil : value.lowercased()
    }

    private static func clean(_ raw: String) -> String? {
        var scalars = String.UnicodeScalarView()
        for scalar in decodeEntities(raw).unicodeScalars {
            let isSpace = scalar.properties.isWhitespace
            // Control and format characters could reorder the surrounding text in the UI.
            let category = scalar.properties.generalCategory
            if isSpace { scalars.append(" ") } else if category != .control && category != .format { scalars.append(scalar) }
        }
        let title = String(scalars).split(separator: " ").joined(separator: " ")
        return title.isEmpty ? nil : String(title.prefix(120))
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "copy": "©", "reg": "®",
        "trade": "™", "ndash": "–", "mdash": "—", "middot": "·", "bull": "•", "raquo": "»", "laquo": "«",
        "auml": "ä", "ouml": "ö", "uuml": "ü", "Auml": "Ä", "Ouml": "Ö", "Uuml": "Ü", "szlig": "ß", "eacute": "é",
    ]

    static func decodeEntities(_ text: String) -> String {
        var result = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            result += rest[..<amp]
            rest = rest[rest.index(after: amp)...]
            if let semicolon = rest.prefix(10).firstIndex(of: ";"), let value = entity(rest[..<semicolon]) {
                result += value
                rest = rest[rest.index(after: semicolon)...]
            } else {
                result += "&"
            }
        }
        return result + rest
    }

    private static func entity(_ name: Substring) -> String? {
        guard name.hasPrefix("#") else { return named[String(name)] }
        let digits = name.dropFirst()
        let isHex = digits.hasPrefix("x") || digits.hasPrefix("X")
        guard let code = UInt32(isHex ? digits.dropFirst() : digits, radix: isHex ? 16 : 10),
              let scalar = Unicode.Scalar(code) else { return nil }
        return String(Character(scalar))
    }
}

private extension String {
    /// nil when the bytes are not valid UTF-8.
    init?(validatingUTF8Bytes bytes: ArraySlice<UInt8>) {
        let text = String(decoding: bytes, as: UTF8.self)
        guard text.utf8.elementsEqual(bytes) else { return nil }
        self = text
    }
}
