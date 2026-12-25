import Foundation

enum SpeedMath {
    /// Median of the samples and jitter as the mean difference between neighbours.
    static func latency(_ samples: [TimeInterval]) -> (median: TimeInterval, jitter: TimeInterval)? {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        let middle = sorted.count / 2
        let median = sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        let differences = zip(samples, samples.dropFirst()).map { abs($1 - $0) }
        let jitter = differences.isEmpty ? 0 : differences.reduce(0, +) / Double(differences.count)
        return (median, jitter)
    }

    /// Total bytes moved, as seen `time` seconds into a phase.
    struct Sample: Sendable {
        var time: TimeInterval
        var bytes: Int
    }

    /// Bits per second over the last `window` seconds.
    static func current(_ samples: [Sample], window: TimeInterval = 1) -> Double {
        guard let last = samples.last else { return 0 }
        let first = samples.last { last.time - $0.time >= window } ?? Sample(time: 0, bytes: 0)
        return rate(from: first, to: last)
    }

    /// Bits per second after the ramp-up; nil if nothing moved after it.
    static func sustained(_ samples: [Sample], rampUp: TimeInterval) -> Double? {
        guard let first = samples.first(where: { $0.time >= rampUp }), let last = samples.last,
              last.bytes > first.bytes, last.time > first.time else { return nil }
        return rate(from: first, to: last)
    }

    private static func rate(from: Sample, to: Sample) -> Double {
        to.time > from.time ? Double(max(0, to.bytes - from.bytes)) * 8 / (to.time - from.time) : 0
    }
}
