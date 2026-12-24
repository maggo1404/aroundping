import AroundPingCore
import Charts
import SwiftUI

struct PingView: View {
    /// Continuous pings run for hours; only the newest replies are kept for chart and list.
    private static let keptReplies = 120

    @Environment(AppModel.self) private var model
    @State private var host: String
    @State private var continuous = false
    @State private var replies: [PingReply] = []
    @State private var statistics = PingStatistics()
    @State private var target = ""
    @State private var run = ToolRun()

    init(host: String = "") {
        _host = State(initialValue: host)
    }

    var body: some View {
        List {
            Section {
                HostField(host: $host, onSubmit: start)
                Toggle("Ping Continuously", isOn: $continuous)
                    .disabled(run.isRunning)
            }
            ErrorSection(error: run.error)
            if run.isRunning && replies.isEmpty {
                Section { ProgressView("Waiting for the first reply") }
            }
            if !replies.isEmpty {
                Section {
                    chart
                } header: {
                    Text("Latency").readableHeader()
                }
                statisticsSection
                Section {
                    ForEach(replies.reversed()) { reply in row(reply) }
                } header: {
                    Text("Replies").readableHeader()
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .labelStyle(AlignedLabelStyle())
        .navigationTitle("Ping")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !replies.isEmpty { ResultActions(text: report) }
        }
        .safeAreaBar(edge: .bottom) {
            PrimaryActionBar(title: "Start", symbol: "play.fill", isRunning: run.isRunning,
                             isDisabled: trimmedHost.isEmpty, identifier: "tool.action") {
                if run.isRunning { run.stop() } else { start() }
            }
        }
        .onDisappear { run.stop() }
    }

    private var chart: some View {
        Chart(replies) { reply in
            if let latency = reply.latency {
                LineMark(x: .value("Packet", reply.sequence), y: .value("Latency in ms", latency * 1000))
                    .accessibilityHidden(true)
                PointMark(x: .value("Packet", reply.sequence), y: .value("Latency in ms", latency * 1000))
                    .accessibilityLabel("Packet \(reply.sequence)")
                    .accessibilityValue(Format.latency(latency))
            } else {
                // Shape, not only colour, marks a lost packet.
                PointMark(x: .value("Packet", reply.sequence), y: .value("Latency in ms", 0.0))
                    .symbol(.cross)
                    .foregroundStyle(Theme.danger)
                    .accessibilityLabel("Packet \(reply.sequence)")
                    .accessibilityValue(Text("No reply"))
            }
        }
        .chartXScale(domain: .automatic(includesZero: false))
        .chartYAxisLabel { Text(verbatim: "ms") }
        .frame(height: 180)
        .accessibilityIdentifier("ping.chart")
    }

    private var statisticsSection: some View {
        Section {
            LabeledContent("Sent", explained: statistics.sent.formatted())
                .accessibilityIdentifier("ping.sent")
            LabeledContent("Received", explained: statistics.received.formatted())
            LabeledContent("Lost", explained: statistics.loss.formatted(.percent.precision(.fractionLength(0...1))))
            LabeledContent("Minimum", explained: text(statistics.minimum))
            LabeledContent("Average", explained: text(statistics.average))
            LabeledContent("Maximum", explained: text(statistics.maximum))
            LabeledContent("Jitter", explained: text(statistics.jitter))
        } header: {
            Text("Statistics").readableHeader()
        }
    }

    private func row(_ reply: PingReply) -> some View {
        LabeledContent {
            Group {
                switch reply.outcome {
                case .reply(let latency): Text(verbatim: Format.latency(latency)).monospacedDigit()
                case .timeout: Text("No reply")
                case .unreachable: Text("Unreachable")
                }
            }
            .foregroundStyle(Color.explanatory)
        } label: {
            Text(verbatim: "#\(reply.sequence)  \(reply.address)")
        }
    }

    private var trimmedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func text(_ value: TimeInterval?) -> String { value.map { Format.latency($0) } ?? "–" }

    private var report: String {
        var lines = ["Ping \(target)"]
        lines += replies.map { "#\($0.sequence) \($0.address) \(text($0.latency))" }
        lines.append(String(localized: "Sent: \(statistics.sent), received: \(statistics.received)"))
        lines.append(String(localized: "Average: \(text(statistics.average))"))
        return lines.joined(separator: "\n")
    }

    private func start() {
        let host = trimmedHost
        guard !host.isEmpty else { return }
        let pinger = model.services.pinger
        let count: Int? = continuous ? nil : 10
        replies = []
        statistics = PingStatistics()
        target = host
        run.start {
            for try await reply in pinger.ping(host: host, count: count, interval: 1, timeout: 2) {
                if Task.isCancelled { return }
                statistics.add(reply)
                replies.append(reply)
                if replies.count > Self.keptReplies { replies.removeFirst(replies.count - Self.keptReplies) }
            }
        }
    }
}
