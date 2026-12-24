import Foundation

/// Vendor lookup in the bundled IEEE assignment table (see Resources/about-data.txt).
public enum VendorDatabase {
    public static func vendor(for mac: MACAddress) -> String? {
        // Randomised and group addresses carry no assignment.
        guard !mac.isRandomized, mac.bytes[0] & 0x01 == 0 else { return nil }
        return table?.vendor(for: mac.bytes.reduce(0) { $0 << 8 | UInt64($1) })
    }

    private static let table = Table()

    /// "OUI1", three record counts, then records (prefix, name offset) sorted by prefix, then NUL-terminated names.
    private struct Table: Sendable {
        private struct Section: Sendable {
            let start: Int
            let count: Int
            let width: Int
            let bits: Int
        }

        private let data: [UInt8]
        /// Longest prefix first, so that a sub-assignment beats the block it was cut from.
        private let sections: [Section]
        private let names: Int

        init?() {
            guard let url = Bundle.module.url(forResource: "oui", withExtension: "bin"),
                  let file = try? Data(contentsOf: url) else { return nil }
            let data = [UInt8](file)
            guard data.count > 16, data.starts(with: "OUI1".utf8) else { return nil }
            var sections: [Section] = []
            var start = 16
            for (index, (width, bits)) in [(3, 24), (4, 28), (5, 36)].enumerated() {
                let count = data[(4 + index * 4)..<(8 + index * 4)].reduce(0) { $0 << 8 | Int($1) }
                sections.append(Section(start: start, count: count, width: width, bits: bits))
                start += count * (width + 3)
            }
            guard start <= data.count else { return nil }
            self.data = data
            self.sections = sections.reversed()
            names = start
        }

        private func number(at offset: Int, length: Int) -> UInt64 {
            data[offset..<(offset + length)].reduce(0) { $0 << 8 | UInt64($1) }
        }

        func vendor(for address: UInt64) -> String? {
            for section in sections {
                let key = address >> (48 - section.bits)
                var low = 0
                var high = section.count
                while low < high {
                    let middle = (low + high) / 2
                    let record = section.start + middle * (section.width + 3)
                    let prefix = number(at: record, length: section.width)
                    if prefix == key {
                        let start = names + Int(number(at: record + section.width, length: 3))
                        guard start < data.count, let end = data[start...].firstIndex(of: 0) else { return nil }
                        return String(decoding: data[start..<end], as: UTF8.self)
                    }
                    if prefix < key { low = middle + 1 } else { high = middle }
                }
            }
            return nil
        }
    }
}
