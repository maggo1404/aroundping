import AroundPingCore
import Foundation

/// Internationalised domain names as DNS carries them (RFC 3492 Punycode). Foundation's own
/// conversion differs between platforms, so this does it itself.
enum IDNA {
    /// Converts non-ASCII labels to their "xn--" form. mDNS (".local") names are UTF-8 on the wire.
    static func ascii(_ name: String) throws(NetworkToolError) -> String {
        guard !name.utf8.allSatisfy({ $0 < 128 }) else { return name }
        var labels = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if labels.last(where: { !$0.isEmpty })?.lowercased() == "local" { return name }
        for index in labels.indices where !labels[index].utf8.allSatisfy({ $0 < 128 }) {
            let normalised = labels[index].precomposedStringWithCanonicalMapping.lowercased()
            guard let encoded = punycode(normalised), encoded.utf8.count <= 59 else { throw .invalidInput }
            labels[index] = "xn--" + encoded
        }
        return labels.joined(separator: ".")
    }

    static func punycode(_ label: String) -> String? {
        let input = label.unicodeScalars.map(\.value)
        // Longer labels cannot fit into 63 bytes and would only risk overflow.
        guard input.count <= 63 else { return nil }
        let digits = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        var output = String(String.UnicodeScalarView(label.unicodeScalars.filter { $0.value < 128 }))
        let basic = output.unicodeScalars.count
        var handled = basic
        if basic > 0 { output.append("-") }
        var code: UInt32 = 128
        var delta = 0
        var bias = 72
        while handled < input.count {
            guard let next = input.filter({ $0 >= code }).min() else { return nil }
            delta += Int(next - code) * (handled + 1)
            code = next
            for value in input {
                if value < code { delta += 1 }
                guard value == code else { continue }
                var quotient = delta
                var k = 36
                while true {
                    let threshold = min(max(k - bias, 1), 26)
                    if quotient < threshold { break }
                    output.append(digits[threshold + (quotient - threshold) % (36 - threshold)])
                    quotient = (quotient - threshold) / (36 - threshold)
                    k += 36
                }
                output.append(digits[quotient])
                // Bias adaptation.
                var adapted = handled == basic ? delta / 700 : delta / 2
                adapted += adapted / (handled + 1)
                var steps = 0
                while adapted > 455 {
                    adapted /= 35
                    steps += 36
                }
                bias = steps + 36 * adapted / (adapted + 38)
                delta = 0
                handled += 1
            }
            delta += 1
            code += 1
        }
        return output
    }
}
