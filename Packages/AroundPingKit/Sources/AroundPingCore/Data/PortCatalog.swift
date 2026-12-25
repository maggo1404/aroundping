/// Well-known TCP ports and the lists used by the scanners.
public enum PortCatalog {
    public static func serviceName(for port: UInt16) -> String? { names[port] }

    /// Ports that tell devices apart during discovery.
    public static let quick: [UInt16] = [
        21, 22, 23, 53, 80, 139, 443, 445, 515, 548, 554, 631, 1883, 3389, 5000, 5001,
        5555, 5900, 7000, 8008, 8009, 8080, 9100, 32400, 62078,
    ]

    public static let common: [UInt16] = Set<UInt16>(security + Array(names.keys) + [
        1, 3, 4, 6, 24, 26, 30, 32, 33, 42, 43, 49, 70, 79, 81, 82, 83, 84, 85, 89, 90, 99, 100,
        106, 109, 125, 144, 146, 163, 179, 199, 211, 212, 222, 254, 255, 256, 259, 264, 280, 301,
        306, 311, 340, 366, 406, 407, 416, 417, 425, 444, 458, 481, 497, 500, 512, 541, 545, 555,
        563, 593, 616, 617, 625, 646, 648, 666, 667, 668, 683, 687, 691, 700, 705, 711, 714, 720,
        722, 726, 749, 765, 777, 783, 787, 800, 801, 808, 843, 880, 888, 898, 900, 901, 902, 903,
        911, 981, 987, 992, 999, 1000, 1001, 1002, 1007, 1009, 1010, 1011,
    ]).sorted()

    /// `quick` plus every port the security assessment rates.
    public static let security: [UInt16] = SecurityAssessor.ratedPorts.union(quick).sorted()

    /// Every port the security assessment rates, plus `ports`: for checks that follow the user's own list.
    public static func security(including ports: [UInt16]) -> [UInt16] {
        SecurityAssessor.ratedPorts.union(ports.filter { $0 > 0 }).sorted()
    }

    /// Longest list a scan probes on every device; longer lists are cut.
    public static let maximumScanPorts = 200

    /// The inverse of `parse`: "22, 80, 8000-8100". Empty for an empty list.
    public static func text(for ports: some Collection<UInt16>) -> String {
        let sorted = Set(ports).subtracting([0]).sorted()
        var items: [String] = []
        var start = 0
        while start < sorted.count {
            var end = start
            while end + 1 < sorted.count, sorted[end + 1] == sorted[end] + 1 { end += 1 }
            if end - start >= 2 {
                items.append("\(sorted[start])-\(sorted[end])")
            } else {
                items += sorted[start...end].map(String.init)
            }
            start = end + 1
        }
        return items.joined(separator: ", ")
    }

    /// Parses lists such as "22,80,8000-8100". Returns sorted unique ports, nil on any error.
    public static func parse(_ text: String) -> [UInt16]? {
        let items = text.split(separator: ",", omittingEmptySubsequences: false)
        guard items.count <= 4096 else { return nil }
        var ranges: [ClosedRange<UInt16>] = []
        for item in items {
            let ends = item.split(separator: "-", omittingEmptySubsequences: false).map(number)
            guard (1...2).contains(ends.count), let low = ends[0], let high = ends[ends.count - 1], low <= high
            else { return nil }
            ranges.append(low...high)
        }
        // Walking sorted ranges once keeps the work bounded however often they repeat.
        var ports: [UInt16] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let next = ports.last.map { Int($0) + 1 } ?? 0
            guard next <= Int(range.upperBound) else { continue }
            ports.append(contentsOf: max(range.lowerBound, UInt16(next))...range.upperBound)
        }
        return ports
    }

    private static func number(_ text: Substring) -> UInt16? {
        let digits = text.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed()
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = UInt16(String(digits)), value > 0 else { return nil }
        return value
    }

    private static let names: [UInt16: String] = [
        7: "Echo", 9: "Discard", 13: "Daytime", 17: "QOTD", 19: "Chargen", 20: "FTP data", 21: "FTP",
        22: "SSH", 23: "Telnet", 25: "SMTP", 37: "Time", 53: "DNS", 67: "DHCP", 69: "TFTP", 80: "HTTP",
        88: "Kerberos", 102: "S7", 110: "POP3", 111: "RPC", 113: "Ident", 119: "NNTP", 123: "NTP",
        135: "MS RPC", 137: "NetBIOS", 139: "NetBIOS-SSN", 143: "IMAP", 161: "SNMP", 389: "LDAP",
        427: "SLP", 443: "HTTPS", 445: "SMB", 464: "Kpasswd", 465: "SMTPS", 502: "Modbus",
        513: "rlogin", 514: "Syslog", 515: "LPD", 524: "NCP", 543: "klogin", 544: "kshell",
        548: "AFP", 554: "RTSP", 587: "Submission", 623: "IPMI", 631: "IPP", 636: "LDAPS",
        873: "rsync", 989: "FTPS data", 990: "FTPS", 993: "IMAPS", 995: "POP3S", 1025: "MS RPC",
        1080: "SOCKS", 1194: "OpenVPN", 1400: "Sonos", 1433: "MSSQL", 1521: "Oracle", 1701: "L2TP",
        1723: "PPTP", 1883: "MQTT", 1900: "SSDP", 1935: "RTMP", 2000: "SCCP", 2049: "NFS",
        2121: "FTP alt", 2181: "ZooKeeper", 2222: "SSH alt", 2323: "Telnet alt", 2375: "Docker",
        2376: "Docker TLS", 3000: "HTTP dev", 3128: "HTTP proxy", 3260: "iSCSI", 3268: "LDAP GC",
        3283: "Apple Remote Desktop", 3306: "MySQL", 3389: "RDP", 3478: "STUN", 3689: "DAAP",
        3690: "SVN", 4000: "HTTP alt", 4070: "Spotify", 4443: "HTTPS alt", 4444: "HTTP alt",
        5000: "UPnP/HTTP", 5001: "HTTPS alt", 5009: "AirPort Admin", 5060: "SIP", 5061: "SIPS",
        5222: "XMPP", 5269: "XMPP server", 5353: "mDNS", 5357: "WSD", 5432: "PostgreSQL",
        5555: "ADB", 5601: "Kibana", 5672: "AMQP", 5683: "CoAP", 5900: "VNC", 5901: "VNC 1",
        5984: "CouchDB", 5985: "WinRM", 5986: "WinRM TLS", 6000: "X11", 6379: "Redis",
        6443: "Kubernetes", 6667: "IRC", 6881: "BitTorrent", 7000: "AirPlay", 7070: "RTSP alt",
        7100: "AirPlay alt", 7443: "HTTPS alt", 8000: "HTTP alt", 8001: "HTTP alt", 8008: "Cast HTTP",
        8009: "Cast", 8010: "HTTP alt", 8060: "Roku", 8080: "HTTP proxy", 8081: "HTTP alt",
        8086: "InfluxDB", 8088: "HTTP alt", 8096: "Jellyfin", 8123: "Home Assistant",
        8200: "DLNA", 8291: "Winbox", 8333: "Bitcoin", 8443: "HTTPS alt", 8554: "RTSP alt",
        8728: "RouterOS API", 8883: "MQTT TLS", 8888: "HTTP alt", 9000: "HTTP alt",
        9042: "Cassandra", 9090: "HTTP alt", 9092: "Kafka", 9100: "Raw printing",
        9200: "Elasticsearch", 9443: "HTTPS alt", 9999: "HTTP alt", 10000: "Webmin",
        11211: "Memcached", 25565: "Minecraft", 27017: "MongoDB", 32400: "Plex", 34567: "DVR",
        37777: "Dahua", 49152: "UPnP", 49153: "UPnP", 49154: "UPnP", 51413: "Transmission",
        62078: "iOS sync",
    ]
}
