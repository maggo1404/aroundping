import Foundation

/// Cloudflare names its sites by the nearest airport, which says little to people.
enum CloudflareSite {
    /// The city for a known site code, otherwise the code itself.
    static func name(for code: String) -> String {
        cities[code.uppercased()] ?? code
    }

    private static let cities: [String: String] = [
        "AMS": "Amsterdam", "ARN": "Stockholm", "BCN": "Barcelona", "BER": "Berlin", "BTS": "Bratislava",
        "BUD": "Budapest", "CDG": "Paris", "DUB": "Dublin", "DUS": "Düsseldorf", "EDI": "Edinburgh",
        "FRA": "Frankfurt", "HAM": "Hamburg", "HEL": "Helsinki", "IST": "Istanbul", "LHR": "London",
        "MAD": "Madrid", "MAN": "Manchester", "MRS": "Marseille", "OSL": "Oslo", "PMO": "Palermo", "RIX": "Riga",
        "SOF": "Sofia", "STR": "Stuttgart", "TLL": "Tallinn", "TXL": "Berlin", "VNO": "Vilnius", "ZAG": "Zagreb",
        "ATL": "Atlanta", "BKK": "Bangkok", "BOG": "Bogotá", "BOM": "Mumbai", "DFW": "Dallas", "DOH": "Doha",
        "DXB": "Dubai", "EWR": "Newark", "EZE": "Buenos Aires", "GRU": "São Paulo", "IAD": "Washington",
        "ICN": "Seoul", "JNB": "Johannesburg", "LAX": "Los Angeles", "LIM": "Lima", "LOS": "Lagos",
        "MEL": "Melbourne", "MIA": "Miami", "NBO": "Nairobi", "ORD": "Chicago", "SCL": "Santiago", "SEA": "Seattle",
        "SJC": "San Jose", "SYD": "Sydney", "TLV": "Tel Aviv", "YUL": "Montréal", "YYZ": "Toronto",
        "ATH": String(localized: "Athens"), "BEG": String(localized: "Belgrade"),
        "BRU": String(localized: "Brussels"), "CPH": String(localized: "Copenhagen"),
        "FCO": String(localized: "Rome"), "GVA": String(localized: "Geneva"), "KBP": String(localized: "Kyiv"),
        "LIS": String(localized: "Lisbon"), "LUX": String(localized: "Luxembourg"),
        "MUC": String(localized: "Munich"), "MXP": String(localized: "Milan"),
        "OTP": String(localized: "Bucharest"), "PRG": String(localized: "Prague"),
        "VIE": String(localized: "Vienna"), "WAW": String(localized: "Warsaw"), "ZRH": String(localized: "Zurich"),
        "CAI": String(localized: "Cairo"), "CPT": String(localized: "Cape Town"),
        "DEL": String(localized: "New Delhi"), "HKG": String(localized: "Hong Kong"),
        "MEX": String(localized: "Mexico City"), "NRT": String(localized: "Tokyo"),
        "SIN": String(localized: "Singapore"),
    ]
}
