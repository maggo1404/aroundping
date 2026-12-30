import AroundPingCore
import SwiftUI

struct ToolsView: View {
    init() {}

    var body: some View {
        NavigationStack {
            List {
                Section {
                    link("Ping", "Is a host reachable, and how fast?", "waveform.path.ecg", id: "tools.ping") {
                        PingView()
                    }
                    link("Traceroute", "The route your data takes", "point.topleft.down.to.point.bottomright.curvepath",
                         id: "tools.traceroute") {
                        TracerouteView()
                    }
                    link("Port Scan", "Which services a host offers", "door.left.hand.open", id: "tools.ports") {
                        PortScanView()
                    }
                } header: {
                    Text("Connection").readableHeader()
                }
                Section {
                    link("Remote Network", "Find devices in another network, for example over VPN", "network",
                         id: "tools.remote") {
                        RemoteScanView()
                    }
                    link("DNS Lookup", "Records behind a domain name", "magnifyingglass", id: "tools.dns") {
                        DNSLookupView()
                    }
                    link("Wake-on-LAN", "Wake a sleeping computer", "power", id: "tools.wol") {
                        WakeOnLANView()
                    }
                    link("Subnet Calculator", "Addresses, mask and host range", "function", id: "tools.subnet") {
                        SubnetCalculatorView()
                    }
                } header: {
                    Text("Network").readableHeader()
                }
            }
            .labelStyle(AlignedLabelStyle())
            .navigationTitle("Tools")
        }
    }

    private func link<Destination: View>(_ title: LocalizedStringKey, _ subtitle: LocalizedStringKey, _ symbol: String,
                                         id: String, @ViewBuilder destination: () -> Destination) -> some View {
        let view = destination()
        return NavigationLink {
            view
        } label: {
            Label {
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    Text(title)
                    Text(subtitle).font(.footnote).foregroundStyle(Color.explanatory)
                }
            } icon: {
                Image(systemName: symbol).foregroundStyle(Theme.accent)
            }
        }
        .accessibilityIdentifier(id)
    }
}
