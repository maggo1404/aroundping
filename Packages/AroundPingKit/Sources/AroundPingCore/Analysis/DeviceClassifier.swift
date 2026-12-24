import Foundation

/// Turns raw evidence into a name, type, vendor and model. Stays at `.generic` when the evidence is weak.
public enum DeviceClassifier {
    public static func identify(_ o: DeviceObservation) -> DeviceIdentity {
        let evidence = Evidence(o)
        var identity = DeviceIdentity(name: name(evidence))
        if o.isSelf {
            identity.type = .phone
            identity.vendor = "Apple"
            identity.model = "iPhone"
            return identity
        }

        let apple = evidence.appleModel
        let macVendor = o.mac.flatMap(VendorDatabase.vendor(for:))
        var type: DeviceType?
        // Ordered from what a device states about itself to what can only be guessed.
        type = o.isGateway ? .router : nil
        type = type ?? apple.flatMap { appleType($0, evidence) }
        type = type ?? castType(evidence)
        type = type ?? homeKitType(evidence)
        type = type ?? printerType(evidence)
        type = type ?? upnpType(evidence)
        type = type ?? serviceType(evidence)
        type = type ?? nameType(evidence)
        type = type ?? webType(evidence)
        type = type ?? portType(evidence)
        type = type ?? vendorType(macVendor)
        // Televisions and consoles offer Spotify Connect too, so it only counts when nothing else does.
        type = type ?? (evidence.has("_spotify-connect") ? .speaker : nil)
        identity.type = type ?? .generic

        if let apple {
            identity.vendor = "Apple"
            identity.model = appleFamily(apple) ?? apple
        } else {
            identity.vendor = clean(
                evidence.txt("_airplay", "manufacturer") ?? o.upnp?.manufacturer ?? evidence.txt("_ipp", "usb_mfg")
                    ?? evidence.txt("_ipps", "usb_mfg") ?? evidence.txt("_printer", "usb_mfg")) ?? macVendor
            identity.model = clean(
                evidence.txt("_googlecast", "md") ?? o.upnp?.modelName ?? evidence.txt("_airplay", "model")
                    ?? evidence.txt("_ipp", "ty") ?? evidence.txt("_ipps", "ty") ?? evidence.txt("_printer", "ty")
                    ?? evidence.txt("_hap", "md") ?? evidence.txt("_device-info", "model") ?? o.upnp?.modelNumber)
            if identity.vendor == nil, let model = evidence.txt("_googlecast", "md")?.lowercased(),
               ["chromecast", "google", "nest"].contains(where: model.hasPrefix) {
                identity.vendor = "Google"
            }
            // Only iOS devices listen for syncing on this port.
            if identity.vendor == nil, o.openPorts.contains(62078) { identity.vendor = "Apple" }
        }
        return identity
    }

    // MARK: Evidence

    private struct Evidence {
        let observation: DeviceObservation
        /// Service type without domain ("_ipp._tcp" becomes "_ipp") to its services.
        let services: [String: [DiscoveredService]]
        /// Lower-cased host names without their domain suffix.
        let hosts: [String]

        init(_ observation: DeviceObservation) {
            self.observation = observation
            // A speaker group is announced by one member but is not that device.
            let own = observation.services.filter { service in
                !(service.type.lowercased().hasPrefix("_googlecast")
                  && service.txt.contains { $0.key.lowercased() == "md" && $0.value.lowercased().contains("group") })
            }
            services = Dictionary(grouping: own) {
                String($0.type.lowercased().prefix { $0 != "." })
            }
            hosts = [observation.mdnsName, observation.netbiosName, observation.reverseDNSName]
                .compactMap { DeviceClassifier.hostName($0)?.lowercased() }
        }

        func has(_ types: String...) -> Bool { types.contains { services[$0] != nil } }

        func txt(_ type: String, _ key: String) -> String? {
            for service in services[type] ?? [] {
                if let value = service.txt.first(where: { $0.key.lowercased() == key })?.value, !value.isEmpty {
                    return value
                }
            }
            return nil
        }

        private static let borrowed = ["Xserve", "RackMac", "MacPro", "TimeCapsule"]

        var servesFilesAsXserve: Bool {
            let model = txt("_device-info", "model") ?? ""
            return (model.hasPrefix("Xserve") || model.hasPrefix("RackMac")) && has("_smb", "_adisk")
                && !has("_companion-link")
        }

        var appleModel: String? {
            let candidates = [txt("_device-info", "model"), txt("_airplay", "model"), txt("_raop", "am")]
            let prefixes = ["iPhone", "iPad", "iPod", "Watch", "AppleTV", "AudioAccessory", "MacBook", "Macmini",
                            "MacPro", "Mac1", "iMac", "AirPort", "TimeCapsule", "Xserve", "RackMac"]
            return candidates.compactMap { $0 }.first { model in
                prefixes.contains { model.hasPrefix($0) } && model.count <= 40
                    // Samba and Avahi servers borrow these identifiers to get an icon in the Finder.
                    && !(Self.borrowed.contains { model.hasPrefix($0) } && (has("_smb") || has("_adisk"))
                         && !has("_companion-link"))
            }
        }
    }

    // MARK: Type rules

    /// Coarse Apple product line; two different ones cannot be the same device.
    static func appleKind(_ o: DeviceObservation) -> String? {
        guard let family = Evidence(o).appleModel.flatMap(appleFamily) else { return nil }
        return family.contains("Mac") ? "Mac" : family
    }

    private static func appleFamily(_ model: String) -> String? {
        let families = [("iPhone", "iPhone"), ("iPad", "iPad"), ("iPod", "iPod touch"), ("Watch", "Apple Watch"),
                        ("AppleTV", "Apple TV"), ("AudioAccessory", "HomePod"), ("MacBookAir", "MacBook Air"),
                        ("MacBookPro", "MacBook Pro"), ("MacBook", "MacBook"), ("Macmini", "Mac mini"),
                        ("MacPro", "Mac Pro"), ("iMacPro", "iMac Pro"), ("iMac", "iMac"), ("Mac1", "Mac"),
                        ("AirPort", "AirPort"), ("TimeCapsule", "Time Capsule"), ("Xserve", "Xserve"),
                        ("RackMac", "Xserve")]
        return families.first { model.hasPrefix($0.0) }?.1
    }

    private static func appleType(_ model: String, _ evidence: Evidence) -> DeviceType? {
        switch appleFamily(model) {
        case "iPhone", "iPod touch": .phone
        case "iPad": .tablet
        case "Apple Watch": .watch
        case "Apple TV": .streamingBox
        case "HomePod": .speaker
        case "MacBook", "MacBook Air", "MacBook Pro": .laptop
        // Newer "MacNN,N" identifiers do not say whether it is portable.
        case "Mac": evidence.hosts.contains { $0.contains("macbook") } ? .laptop : .computer
        case "Mac mini", "Mac Pro", "iMac", "iMac Pro": .computer
        case "AirPort": .accessPoint
        case "Time Capsule": .nas
        case "Xserve": .server
        default: nil
        }
    }

    private static func castType(_ evidence: Evidence) -> DeviceType? {
        guard evidence.has("_googlecast"), let model = evidence.txt("_googlecast", "md")?.lowercased() else { return nil }
        if model.contains("chromecast") || model.contains("shield") || model.contains("streamer") { return .streamingBox }
        if ["nest audio", "nest mini", "google home", "speaker"].contains(where: model.contains) { return .speaker }
        if model.contains("nest hub") { return .hub }
        if model.contains("tv") || model.contains("bravia") { return .tv }
        return nil
    }

    private static func homeKitType(_ evidence: Evidence) -> DeviceType? {
        guard let text = evidence.txt("_hap", "ci"), let category = Int(text) else { return nil }
        return switch category {
        case 2: .hub
        case 5: .light
        case 7, 8: .plug
        case 9: .thermostat
        case 3, 4, 19...23, 28...30: .appliance
        case 11: .hub
        case 16, 27: .accessPoint
        case 17: .camera
        case 18: .doorbell
        case 24, 35, 36: .streamingBox
        case 25, 26, 34: .speaker
        case 31: .tv
        case 33: .router
        default: nil
        }
    }

    private static func printerType(_ evidence: Evidence) -> DeviceType? {
        // A computer that shares its printer announces IPP too.
        let computer = evidence.has("_workstation", "_companion-link", "_ssh", "_smb")
        if evidence.has("_pdl-datastream", "_scanner", "_uscan") { return .printer }
        return evidence.has("_ipp", "_ipps", "_printer") && !computer ? .printer : nil
    }

    private static func upnpType(_ evidence: Evidence) -> DeviceType? {
        guard let upnp = evidence.observation.upnp else { return nil }
        let kind = (upnp.deviceType ?? "").lowercased()
        let text = [upnp.manufacturer, upnp.modelName, upnp.friendlyName].compactMap { $0 }.joined(separator: " ").lowercased()
        // Repeaters run the router firmware and describe themselves as gateways.
        if text.contains("repeater") { return .accessPoint }
        if kind.contains("internetgatewaydevice") { return .router }
        if kind.contains("wlanaccesspoint") { return .accessPoint }
        if text.contains("sonos") || kind.contains("zoneplayer") { return .speaker }
        if text.contains("roku") { return .streamingBox }
        if text.contains("synology") || text.contains("qnap") { return .nas }
        if text.contains("hue bridge") { return .hub }
        if kind.contains("printer") { return .printer }
        if kind.contains("securitycamera") { return .camera }
        if kind.contains("mediarenderer") || kind.contains("dial") {
            if ["tv", "bravia", "webos", "viera"].contains(where: { words(in: text).contains($0) }) { return .tv }
            let model = (upnp.modelName ?? "").uppercased()
            if text.contains("samsung"), model.prefixMatch(of: /(UE|QE|GQ|GU|UN|QN|TQ)\d/) != nil { return .tv }
        }
        return nil
    }

    private static func serviceType(_ evidence: Evidence) -> DeviceType? {
        if evidence.has("_axis-video", "_rtsp") { return .camera }
        if evidence.has("_sonos") { return .speaker }
        if evidence.has("_amzn-wplay") { return .streamingBox }
        if evidence.has("_androidtvremote2", "_androidtvremote") { return .tv }
        if evidence.servesFilesAsXserve { return .nas }
        if evidence.has("_airplay"), let model = evidence.txt("_airplay", "model")?.uppercased(),
           ["HT-", "HW-", "SRS-"].contains(where: model.hasPrefix) {
            return .speaker
        }
        // AirPlay with a foreign manufacturer is a television or receiver; only TVs name themselves so.
        if evidence.has("_airplay"), let maker = evidence.txt("_airplay", "manufacturer")?.lowercased(),
           ["samsung", "lg", "sony", "vizio", "tcl", "hisense", "philips", "panasonic"].contains(where: maker.hasPrefix) {
            return .tv
        }
        if evidence.has("_apple-mobdev2") { return evidence.hosts.contains { $0.contains("ipad") } ? .tablet : .phone }
        if evidence.has("_hue") { return .hub }
        if evidence.has("_dirigera") { return .hub }
        if evidence.has("_shelly") { return shellyType(evidence.hosts.first ?? "") }
        if evidence.has("_wled", "_elg") { return .light }
        if evidence.has("_esphomelib", "_arduino") { return .microcontroller }
        if evidence.has("_adisk") && !evidence.has("_companion-link") { return .nas }
        if evidence.has("_nvstream", "_workstation") { return .computer }
        return nil
    }

    /// Shelly sells bulbs and sensors besides plugs and relays.
    private static func shellyType(_ name: String) -> DeviceType {
        if ["bulb", "rgbw", "dimmer", "duo", "vintage"].contains(where: name.contains) { return .light }
        if ["shellyht", "plusht", "htg3", "h&t", "flood", "smoke", "motion"].contains(where: name.contains) { return .generic }
        return .plug
    }

    private static func nameType(_ evidence: Evidence) -> DeviceType? {
        let names = evidence.hosts + [evidence.observation.upnp?.friendlyName?.lowercased()].compactMap { $0 }
        for name in names {
            let parts = words(in: name)
            let bytes = Array(name.utf8)
            func isLetter(_ index: Int) -> Bool {
                bytes.indices.contains(index) && (bytes[index] >= 128 || (97...122).contains(bytes[index] | 0x20))
            }
            func isDigit(_ index: Int) -> Bool { bytes.indices.contains(index) && (48...57).contains(bytes[index]) }
            /// Whether `fragment` occurs with the required word boundaries (digits may follow a word).
            func occurs(_ fragment: String, atStart: Bool, atEnd: Bool) -> Bool {
                let needle = Array(fragment.utf8)
                guard needle.count <= bytes.count else { return false }
                return (0...(bytes.count - needle.count)).contains { offset in
                    bytes[offset] == needle[0] && bytes[offset..<(offset + needle.count)].elementsEqual(needle)
                        && !(atStart && (isLetter(offset - 1) || isDigit(offset - 1)))
                        && !(atEnd && isLetter(offset + needle.count))
                }
            }
            func contains(_ fragments: String...) -> Bool { fragments.contains { occurs($0, atStart: true, atEnd: false) } }
            func exact(_ fragments: String...) -> Bool { fragments.contains { occurs($0, atStart: true, atEnd: true) } }
            /// Also inside German compounds and run-together names such as "Gartenkamera".
            func anywhere(_ fragments: String...) -> Bool { fragments.contains { occurs($0, atStart: false, atEnd: false) } }
            /// "AnnasiPad" counts, "Ipadress" does not.
            func ending(_ fragments: String...) -> Bool { fragments.contains { occurs($0, atStart: false, atEnd: true) } }
            func word(_ candidates: String...) -> Bool { candidates.contains { parts.contains($0) } }
            if contains("galaxy-watch", "galaxywatch") { return .watch }
            if contains("galaxy-book", "galaxybook") { return .laptop }
            if ending("iphone") || contains("android-phone", "pixel-", "oneplus") || word("pixel") { return .phone }
            if ending("ipad") || contains("galaxy-tab") { return .tablet }
            if contains("galaxy") { return .phone }
            if anywhere("macbook") || contains("thinkpad") || word("laptop", "notebook") { return .laptop }
            if exact("imac") || contains("mac-mini", "macmini") || word("desktop", "pc") { return .computer }
            if contains("apple-tv", "appletv", "chromecast", "firetv", "fire-tv") || word("roku") { return .streamingBox }
            if contains("homepod", "sonos") || word("echo") { return .speaker }
            if contains("playstation", "xbox", "nintendo") || word("ps4", "ps5") { return .gameConsole }
            if contains("diskstation", "synology", "qnap") || word("nas") { return .nas }
            if contains("repeater", "fritz.repeater") { return .accessPoint }
            if anywhere("printer", "drucker") || contains("laserjet", "officejet")
                || (name.hasPrefix("brn") || name.hasPrefix("brw")) && name.count >= 15 { return .printer }
            if contains("doorbell") { return .doorbell }
            if anywhere("camera", "kamera") || contains("ipcam") || word("cam") { return .camera }
            if contains("shelly") { return shellyType(name) }
            if word("plug") { return .plug }
            if contains("tasmota", "esp32", "esp8266", "espressif") || name.hasPrefix("esp-") || name.hasPrefix("esp_") {
                return .microcontroller
            }
            if contains("thermostat") || exact("tado") { return .thermostat }
            if contains("roborock", "roomba", "dishwasher") || exact("washer") { return .appliance }
            if exact("tesla") { return .vehicle }
            if contains("raspberrypi") { return .computer }
            if word("watch") { return .watch }
        }
        return nil
    }

    private static func webType(_ evidence: Evidence) -> DeviceType? {
        let o = evidence.observation
        let text = [o.httpTitle, o.httpServer].compactMap { $0 }.joined(separator: " ").lowercased()
        guard !text.isEmpty else { return nil }
        // The gateway is handled earlier, so a FRITZ! page here belongs to a repeater or mesh node.
        if text.contains("fritz!repeater") || text.contains("fritz!box") { return .accessPoint }
        if text.contains("synology") || text.contains("diskstation") || text.contains("qnap") { return .nas }
        if ["hikvision", "webcam", "ip camera", "ipcamera", "dahua"].contains(where: text.contains) { return .camera }
        if text.contains("printer") || text.contains("laserjet") { return .printer }
        if text.contains("shelly") { return shellyType(text) }
        if text.contains("tasmota") || text.contains("esphome") { return .microcontroller }
        return nil
    }

    private static func portType(_ evidence: Evidence) -> DeviceType? {
        let ports = evidence.observation.openPorts
        // Metrics exporters use 9100 too; printers do not offer SSH.
        if !ports.isDisjoint(with: [9100, 515]), !ports.contains(22) { return .printer }
        if !ports.isDisjoint(with: [554, 8554, 34567, 37777]) { return .camera }
        if ports.contains(32400) { return .server }
        if ports.contains(3389) || ports.contains(445) && ports.contains(135) { return .computer }
        if ports.contains(8009) { return .streamingBox }
        return nil
    }

    private static func vendorType(_ vendor: String?) -> DeviceType? {
        guard let vendor = vendor?.lowercased() else { return nil }
        // Only makers whose network products are essentially of one kind.
        let rules: [(String, DeviceType)] = [
            ("sonos", .speaker), ("nintendo", .gameConsole), ("sony interactive", .gameConsole),
            ("espressif", .microcontroller), ("raspberry pi", .computer), ("synology", .nas), ("qnap", .nas),
            ("hikvision", .camera), ("dahua", .camera), ("reolink", .camera), ("axis communications", .camera),
            ("brother industries", .printer), ("seiko epson", .printer), ("roku", .streamingBox),
            ("tado", .thermostat), ("tesla", .vehicle), ("ubiquiti", .accessPoint),
        ]
        return rules.first { vendor.contains($0.0) }?.1
    }

    private static func words(in text: String) -> [String] {
        text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    // MARK: Names

    private static func name(_ evidence: Evidence) -> String? {
        let o = evidence.observation
        func instances(_ type: String) -> [String?] {
            (evidence.services[type] ?? []).map { service -> String in
                // RAOP instances read "AABBCCDDEEFF@Living Room".
                type == "_raop" ? String(service.name.split(separator: "@").last ?? "") : service.name
            }.map { clean($0, unescaping: true) }
        }
        let upnp = clean(o.upnp?.friendlyName)
        var candidates: [String?] = [clean(evidence.txt("_googlecast", "fn"))]
        // Sonos names its AirPlay service after the room, which says more than the UPnP name.
        if o.upnp?.manufacturer?.lowercased().contains("sonos") == true { candidates += instances("_airplay") }
        candidates.append(upnp)
        for type in ["_airplay", "_companion-link", "_device-info", "_hap", "_smb", "_raop", "_ipp", "_printer"] {
            candidates += instances(type)
        }
        candidates += [hostName(o.mdnsName), hostName(o.netbiosName, unescaping: false), hostName(o.reverseDNSName)]
        return candidates.lazy.compactMap { $0 }.first
    }

    /// A host name without local domain; nil for names that merely repeat the address.
    static func hostName(_ raw: String?, unescaping: Bool = true) -> String? {
        guard var name = clean(raw, unescaping: unescaping) else { return nil }
        if name.lowercased() == "fritz.box" { return "FRITZ!Box" }
        for suffix in [".local", ".fritz.box", ".speedport.ip", ".home.arpa", ".lan", ".home", ".localdomain", ".box"]
        where name.lowercased().hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
            break
        }
        let lower = name.lowercased()
        if name.isEmpty || lower == "localhost" || lower.hasSuffix(".in-addr.arpa") || IPv4(name) != nil
            || name.split(whereSeparator: { $0 == "-" || $0 == "." }).suffix(4).filter({ UInt8($0) != nil }).count == 4 {
            return nil
        }
        return name
    }

    /// Removes "(192.168.1.9)" or "[192.168.1.9]". Plain string work: this runs for every name.
    private static func withoutBracketedAddress(_ text: String) -> String {
        for (open, close) in [("(", ")"), ("[", "]")] as [(Character, Character)] {
            guard let start = text.lastIndex(of: open), let end = text[start...].firstIndex(of: close),
                  IPv4(String(text[text.index(after: start)..<end])) != nil else { continue }
            var head = text[..<start]
            if head.hasSuffix(" ") { head = head.dropLast() }
            return String(head) + text[text.index(after: end)...]
        }
        return text
    }

    /// Drops control characters and limits the length. DNS escapes are resolved only for names that
    /// came through DNS; elsewhere a backslash is a backslash.
    static func clean(_ raw: String?, unescaping: Bool = false) -> String? {
        guard let raw else { return nil }
        let input = Array(raw.utf8.prefix(512))
        var out: [UInt8] = []
        var index = 0
        while index < input.count {
            if unescaping, input[index] == UInt8(ascii: "\\"), index + 1 < input.count {
                if index + 3 < input.count, input[(index + 1)...(index + 3)].allSatisfy({ (48...57).contains($0) }),
                   let byte = UInt8(String(decoding: input[(index + 1)...(index + 3)], as: UTF8.self)) {
                    out.append(byte)
                    index += 4
                } else {
                    out.append(input[index + 1])
                    index += 2
                }
            } else {
                out.append(input[index])
                index += 1
            }
        }
        var text = String(String.UnicodeScalarView(String(decoding: out, as: UTF8.self).unicodeScalars.filter {
            $0.properties.generalCategory != .control && !$0.properties.isBidiControl
        }))
        // Some UPnP names start with the device's address: "192.168.1.5 - Sonos One".
        if let dash = text.range(of: " - "), IPv4(String(text[..<dash.lowerBound])) != nil {
            text = String(text[dash.upperBound...])
        }
        if let id = text.range(of: " - RINCON_") { text = String(text[..<id.lowerBound]) }
        text = withoutBracketedAddress(text)
        text = text.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix(".") { text.removeLast() }
        return text.isEmpty ? nil : String(text.prefix(80))
    }
}
