import AroundPingCore
import SwiftUI

struct DNSLookupView: View {
    @Environment(AppModel.self) private var model
    @State private var name: String
    @State private var type: DNSRecordType
    @State private var server = ""
    @State private var answer: DNSAnswer?
    @State private var run = ToolRun()

    init(name: String = "") {
        _name = State(initialValue: name)
        _type = State(initialValue: DNSMessage.reverseName(for: name) == nil ? .a : .ptr)
    }

    var body: some View {
        List {
            Section {
                HostField(host: $name, label: "Name or Address", prompt: "Domain name or IP address", onSubmit: start)
                Picker("Record Type", selection: $type) {
                    ForEach(DNSRecordType.allCases, id: \.self) { Text(verbatim: $0.label).tag($0) }
                }
                FieldRow(label: "DNS Server") {
                    TextField("Optional", text: $server)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(minHeight: 44)
                }
            } footer: {
                Text("Without a server, the DNS server of your network is asked, usually your router. If no local network is found, 1.1.1.1 from Cloudflare is used. PTR finds the name for an IP address.").foregroundStyle(Color.explanatory)
            }
            ErrorSection(error: run.error)
            if run.isRunning {
                Section { ProgressView("Asking the DNS server") }
            }
            if let answer {
                Section {
                    if answer.records.isEmpty {
                        Text("The server has no record of this type for that name.")
                    }
                    ForEach(Array(answer.records.enumerated()), id: \.offset) { _, record in
                        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                            Text(verbatim: record.value)
                            Text(verbatim: "\(record.type.label) · \(record.name) · TTL \(record.ttl)")
                                .font(.footnote).foregroundStyle(Color.explanatory)
                        }
                        .textSelection(.enabled)
                        .accessibilityElement(children: .combine)
                    }
                } header: {
                    Text("Answer").readableHeader()
                }
                Section {
                    LabeledContent("Server", explained: answer.server)
                    LabeledContent("Response Time", explained: Format.latency(answer.duration))
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .labelStyle(AlignedLabelStyle())
        .navigationTitle("DNS Lookup")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let answer, !answer.records.isEmpty { ResultActions(text: report(answer)) }
        }
        .safeAreaBar(edge: .bottom) {
            PrimaryActionBar(title: "Look Up", symbol: "magnifyingglass", isRunning: run.isRunning,
                             isDisabled: trimmed(name).isEmpty, identifier: "tool.action") {
                if run.isRunning { run.stop() } else { start() }
            }
        }
        .onChange(of: name) { old, new in
            // Follow the input between names and addresses without overriding a type chosen by hand.
            let isAddress = DNSMessage.reverseName(for: trimmed(new)) != nil
            guard isAddress != (DNSMessage.reverseName(for: trimmed(old)) != nil) else { return }
            if isAddress { type = .ptr } else if type == .ptr { type = .a }
        }
        .onDisappear { run.stop() }
    }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func report(_ answer: DNSAnswer) -> String {
        answer.records.map { "\($0.name) \($0.ttl) \($0.type.label) \($0.value)" }.joined(separator: "\n")
    }

    private func start() {
        let name = trimmed(name)
        guard !name.isEmpty else { return }
        let server = trimmed(server)
        let type = type
        let dns = model.services.dns
        answer = nil
        run.start {
            let result = try await dns.query(name, type: type, server: server.isEmpty ? nil : server)
            if !Task.isCancelled { answer = result }
        }
    }
}
