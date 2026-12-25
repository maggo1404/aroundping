import Foundation

/// Running statistics over ping replies.
public struct PingStatistics: Sendable {
    public private(set) var sent = 0
    public private(set) var received = 0
    public private(set) var minimum: TimeInterval?
    public private(set) var maximum: TimeInterval?
    private var total: TimeInterval = 0
    private var previous: TimeInterval?
    private var differences: TimeInterval = 0

    public init() {}

    /// 0...1
    public var loss: Double { sent == 0 ? 0 : Double(sent - received) / Double(sent) }
    public var average: TimeInterval? { received == 0 ? nil : total / Double(received) }
    /// Mean absolute difference of consecutive latencies; nil until there are two replies.
    public var jitter: TimeInterval? { received < 2 ? nil : differences / Double(received - 1) }

    public mutating func add(_ r: PingReply) {
        sent += 1
        guard let latency = r.latency, latency.isFinite else { return }
        received += 1
        total += latency
        minimum = min(minimum ?? latency, latency)
        maximum = max(maximum ?? latency, latency)
        if let previous { differences += abs(latency - previous) }
        previous = latency
    }
}
