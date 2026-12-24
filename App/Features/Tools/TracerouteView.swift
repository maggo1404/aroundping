import AroundPingCore
import SwiftUI

struct TracerouteView: View {
    @Environment(AppModel.self) private var model
    @State private var host: String
    @State private var hops: [TracerouteHop] = []
    @State private var target = ""
    @State private var isComplete = false
    @State private var run = ToolRun()

    init(host: String = "") {
        _host = State(initialValue: host)
    }

    var body: some View {
        List {
            Section {
                HostField(host: $host, onSubmit: start)
            } footer: {
                Text("Some routers do not answer. A gap does not mean the connection is broken.").foregroundStyle(Color.explanatory)
            }
            ErrorSection(error: run.error)
            if !hops.isEmpty || run.isRunning {
                Section {
                    ForEach(hops) { hop in row(hop) }
                    if run.isRunning {
                        ProgressView("Looking for hop \(hops.count + 1)")
                    }
                    if isComplete && !hops.contains(where: \.isDestination) {
                        Label("Destination not reached", systemImage: "flag.slash")
                    }
                } header: {
                    Text("Route").readableHeader()
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .labelStyle(AlignedLabelStyle())
        .navigationTitle("Traceroute")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !hops.isEmpty { ResultActions(text: report) }
        }
        .safeAreaBar(edge: .bottom) {
            PrimaryActionBar(title: "Start", symbol: "play.fill", isRunning: run.isRunning,
                             isDisabled: trimmedHost.isEmpty, identifier: "tool.action") {
                if run.isRunning { run.stop() } else { start() }
            }
        }
        .onDisappear { run.stop() }
    }

    private func row(_ hop: TracerouteHop) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.regular) {
            Text(verbatim: "\(hop.ttl)").monospacedDigit().foregroundStyle(Color.explanatory)
            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                if let address = hop.address {
                    Text(verbatim: hop.hostname ?? address)
                    if hop.hostname != nil {
                        Text(verbatim: address).font(.footnote).foregroundStyle(Color.explanatory)
                    }
                } else {
                    Text("No answer").foregroundStyle(Color.explanatory)
                }
                if !hop.latencies.isEmpty {
                    Text(verbatim: hop.latencies.map { Format.latency($0) }.joined(separator: " · "))
                        .font(.footnote).monospacedDigit().foregroundStyle(Color.explanatory)
                }
                if hop.isDestination {
                    Label("Destination reached", systemImage: "flag.checkered").font(.footnote)
                }
            }
        }
        .textSelection(.enabled)
        .accessibilityElement(children: .combine)
    }

    private var trimmedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var report: String {
        var lines = ["Traceroute \(target)"]
        lines += hops.map { hop in
            let name = [hop.hostname, hop.address].compactMap { $0 }.joined(separator: " ")
            let times = hop.latencies.map { Format.latency($0) }.joined(separator: " ")
            return "\(hop.ttl)  \(name.isEmpty ? "*" : name)  \(times)"
        }
        return lines.joined(separator: "\n")
    }

    private func start() {
        let host = trimmedHost
        guard !host.isEmpty else { return }
        let tracer = model.services.tracer
        hops = []
        isComplete = false
        target = host
        run.start {
            for try await hop in tracer.trace(host: host, maximumHops: 30) {
                if Task.isCancelled { return }
                if let index = hops.firstIndex(where: { $0.ttl == hop.ttl }) {
                    hops[index] = hop
                } else {
                    hops.append(hop)
                }
            }
            if !Task.isCancelled { isComplete = true }
        }
    }
}
