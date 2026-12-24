import AroundPingCore
import SwiftUI

struct SubnetCalculatorView: View {
    @Environment(AppModel.self) private var model
    @State private var address = ""
    @State private var prefix = 24

    var body: some View {
        List {
            Section {
                HostField(host: $address, label: "IPv4 Address", prompt: "For example 192.168.1.10")
                Stepper("Prefix length: /\(prefix)", value: $prefix, in: 0...32)
                if !address.isEmpty && ip == nil {
                    Label("Enter four numbers from 0 to 255, for example 192.168.1.10.",
                          systemImage: "exclamationmark.circle")
                        .font(.footnote)
                }
            }
            if let ip {
                Section {
                    ForEach(Array(rows(ip).enumerated()), id: \.offset) { _, row in
                        LabeledContent {
                            Text(verbatim: row.value).monospacedDigit().textSelection(.enabled)
                                .foregroundStyle(Color.explanatory)
                        } label: {
                            Text(row.title)
                        }
                    }
                } header: {
                    Text("Result").readableHeader()
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .labelStyle(AlignedLabelStyle())
        .navigationTitle("Subnet Calculator")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let ip {
                ResultActions(text: rows(ip).map { "\(String(localized: $0.title)): \($0.value)" }.joined(separator: "\n"))
            }
        }
        .onAppear {
            guard address.isEmpty, let network = model.network else { return }
            address = network.localIP.description
            prefix = network.subnet.prefix
        }
    }

    private var ip: IPv4? { IPv4(address.trimmingCharacters(in: .whitespaces)) }

    private func rows(_ ip: IPv4) -> [(title: LocalizedStringResource, value: String)] {
        let subnet = Subnet(containing: ip, prefix: prefix)
        let total = UInt64(1) << UInt64(32 - prefix)
        // /31 and /32 have no network or broadcast address to set aside.
        let reserved: UInt64 = prefix < 31 ? 1 : 0
        let first = IPv4(rawValue: subnet.network.rawValue + UInt32(reserved))
        let last = IPv4(rawValue: subnet.broadcast.rawValue - UInt32(reserved))
        return [
            (LocalizedStringResource("Network Address"), subnet.description),
            (LocalizedStringResource("Subnet Mask"), subnet.netmask.description),
            (LocalizedStringResource("Broadcast Address"), prefix < 31 ? subnet.broadcast.description : "–"),
            (LocalizedStringResource("First Host"), first.description),
            (LocalizedStringResource("Last Host"), last.description),
            (LocalizedStringResource("Usable Hosts"), (total - 2 * reserved).formatted()),
        ]
    }
}
