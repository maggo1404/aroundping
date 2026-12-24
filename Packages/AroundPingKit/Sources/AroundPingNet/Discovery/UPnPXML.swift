import AroundPingCore
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// UPnP device descriptions and SOAP answers. Everything here comes from untrusted devices.
enum UPnPXML {
    struct Service: Equatable, Sendable {
        var type: String
        var controlURL: String
    }

    struct Document: Equatable, Sendable {
        var description = UPnPDescription()
        var urlBase: String?
        var services: [Service] = []
        /// First text of every leaf element, by local name. Used for SOAP answers.
        var values: [String: String] = [:]
    }

    static let maximumBytes = 256 * 1024

    static func parse(_ data: Data) -> Document? {
        guard data.count <= maximumBytes, let xml = sanitized(data) else { return nil }
        let delegate = Delegate()
        let parser = XMLParser(data: xml)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        let finished = parser.parse()
        // A broken tail must not throw away a device name that was already read.
        guard !delegate.aborted, finished || delegate.document != Document() else { return nil }
        return delegate.document
    }

    static func description(from data: Data, location: URL) -> UPnPDescription? {
        guard var description = parse(data)?.description, description != UPnPDescription() else { return nil }
        description.location = location
        return description
    }

    /// Returns the document re-encoded as UTF-8 without its XML declaration, or nil if it is not acceptable.
    /// Decoding it ourselves means the DTD check sees exactly what the parser will see. Device descriptions never
    /// carry a DTD, so refusing one removes entity expansion and external entities. Invalid UTF-8 is replaced,
    /// because Foundation's parser on Linux traps on it.
    private static func sanitized(_ data: Data) -> Data? {
        var bytes = data[...]
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        bytes = bytes.drop(while: { $0 == 0x20 || (0x09...0x0D).contains($0) })
        guard !bytes.contains(0), bytes.first == UInt8(ascii: "<") else { return nil }
        var charset = "utf-8"
        if bytes.starts(with: Array("<?xml".utf8)) {
            guard let end = bytes.prefix(256).firstIndex(of: UInt8(ascii: ">")) else { return nil }
            let declaration = String(decoding: bytes[...end], as: UTF8.self)
            guard declaration.hasSuffix("?>") else { return nil }
            if let range = declaration.range(of: "encoding", options: .caseInsensitive) {
                let value = declaration[range.upperBound...]
                    .drop { $0.isWhitespace || $0 == "=" || $0 == "\"" || $0 == "'" }
                    .prefix { $0 != "\"" && $0 != "'" }
                charset = value.lowercased()
            }
            bytes = bytes[bytes.index(after: end)...]
        }
        let text: String
        switch charset {
        // The Windows and Latin-9 variants differ only in a few symbols, not in letters that matter here.
        case "iso-8859-1", "latin1", "iso-8859-15", "windows-1252", "cp1252":
            text = String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) }))
        default:
            text = String(decoding: bytes, as: UTF8.self)
        }
        guard text.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil,
              text.range(of: "<!ENTITY", options: .caseInsensitive) == nil else { return nil }
        return Data(text.utf8)
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var document = Document()
        var aborted = false
        private var path: [String] = []
        private var text = ""
        private var hasChild = false
        private var rootDeviceDepth: Int?
        private var rootDeviceClosed = false
        private var serviceType: String?
        private var controlURL: String?
        private var elements = 0

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            elements += 1
            guard path.count < 32, elements <= 5000 else {
                aborted = true
                parser.abortParsing()
                return
            }
            let name = String(elementName.split(separator: ":").last ?? "")
            path.append(name)
            text = ""
            hasChild = false
            if name == "device", rootDeviceDepth == nil { rootDeviceDepth = path.count }
            if name == "service" {
                serviceType = nil
                controlURL = nil
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if text.utf8.count < 1024 { text += string.prefix(1024) }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            guard let name = path.last else { return }
            let value = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(256))
            if !hasChild, !value.isEmpty {
                if document.values[name] == nil, document.values.count < 100 { document.values[name] = value }
                if let depth = rootDeviceDepth, !rootDeviceClosed, path.count == depth + 1 { assign(name, value) }
                switch name {
                case "URLBase": document.urlBase = value
                case "serviceType": serviceType = value
                case "controlURL": controlURL = value
                default: break
                }
            }
            if name == "service", let type = serviceType, let url = controlURL, document.services.count < 64 {
                document.services.append(Service(type: type, controlURL: url))
            }
            if path.count == rootDeviceDepth { rootDeviceClosed = true }
            path.removeLast()
            text = ""
            hasChild = true
        }

        private func assign(_ name: String, _ value: String) {
            switch name {
            case "friendlyName": document.description.friendlyName = value
            case "manufacturer": document.description.manufacturer = value
            case "modelName": document.description.modelName = value
            case "modelNumber": document.description.modelNumber = value
            case "deviceType": document.description.deviceType = value
            default: break
            }
        }
    }
}
