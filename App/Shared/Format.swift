import Foundation

enum Format {
    /// "12 ms", "0.8 ms"
    static func latency(_ seconds: TimeInterval) -> String {
        let ms = seconds * 1000
        return ms.formatted(.number.precision(.fractionLength(ms < 10 ? 1 : 0))) + " ms"
    }

    /// "93.4 Mbit/s"
    static func speed(_ bitsPerSecond: Double) -> String {
        let mbit = bitsPerSecond / 1_000_000
        return mbit.formatted(.number.precision(.fractionLength(mbit < 100 ? 1 : 0))) + " Mbit/s"
    }
}
