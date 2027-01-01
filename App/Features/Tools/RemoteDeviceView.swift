import AroundPingCore
import SwiftUI

/// What a remote scan found out about one device.
struct RemoteDeviceView: View {
    struct Selection: Hashable {
        var id: Device.ID
        var ip: IPv4
    }

    let scan: RemoteScan
    let selection: Selection

    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            if let device {
                content(device)
            } else {
                ContentUnavailableView("Device Not Found", systemImage: "questionmark.circle")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    /// The selected entry. A merge can replace the id of a fresh result with the saved one: then whoever is
    /// at the address now.
    private var device: Device? {
        let devices = scan.devices
        return devices.first { $0.id == selection.id }
            ?? devices.filter { $0.ip == selection.ip && $0.isOnline }.max { $0.lastSeen < $1.lastSeen }
    }

    private func content(_ device: Device) -> some View {
        List {
            Section {
                if !device.isOnline {
                    Label("Not found in the last scan. This is what was seen before.", systemImage: "moon.zzz")
                }
                LabeledContent("Type") {
                    Label { Text(device.type.title) } icon: {
                        Image(systemName: device.type.symbol).foregroundStyle(Theme.accent)
                    }
                    .labelStyle(CompactLabelStyle())
                    .foregroundStyle(Color.explanatory)
                }
                if let vendor = device.identity.vendor, !vendor.isEmpty {
                    value("Vendor", vendor)
                }
                if let model = device.identity.model, !model.isEmpty {
                    value("Model", model)
                }
            }
            Section {
                value("IP Address", device.ip.description)
                if let name = device.observation.reverseDNSName {
                    value("DNS Name", name)
                }
                if let name = device.observation.netbiosName {
                    value("NetBIOS Name", name)
                }
                if let mac = device.mac {
                    value("MAC Address", mac.description)
                }
                if let latency = device.observation.latency {
                    value("Response Time", Format.latency(latency))
                }
                CopyButton(title: "Copy IP Address", text: device.ip.description)
            } header: {
                Text("Addresses").readableHeader()
            }
            ports(device)
            web(device)
            Section {
                NavigationLink {
                    PingView(host: device.ip.description)
                } label: {
                    Label("Ping", systemImage: "waveform.path.ecg")
                }
                NavigationLink {
                    // This address belongs to the other network; a local device may use the same one.
                    PortScanView(host: device.ip.description, recordsResults: false)
                } label: {
                    Label("Port Scan", systemImage: "door.left.hand.open")
                }
                NavigationLink {
                    TracerouteView(host: device.ip.description)
                } label: {
                    Label("Traceroute", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                }
            } header: {
                Text("Actions").readableHeader()
            }
        }
        .labelStyle(AlignedLabelStyle())
        .navigationTitle(Text(verbatim: device.displayName))
    }

    private func value(_ title: LocalizedStringKey, _ text: String) -> some View {
        LabeledContent {
            Text(verbatim: text)
                .monospacedDigit()
                .textSelection(.enabled)
                .foregroundStyle(Color.explanatory)
        } label: {
            Text(title)
        }
    }

    private func ports(_ device: Device) -> some View {
        let ports = device.observation.openPorts.sorted()
        return Section {
            if ports.isEmpty {
                if !device.observation.probedPorts.isEmpty {
                    Text("No open port found among the checked ones.")
                } else if scan.run.isRunning {
                    Text("Ports have not been checked yet.")
                } else {
                    Text("Ports were not checked.")
                }
            }
            ForEach(ports, id: \.self) { port in
                LabeledContent {
                    ExplainedValue(value: PortCatalog.serviceName(for: port) ?? "–")
                } label: {
                    Text(verbatim: String(port)).monospacedDigit()
                }
            }
        } header: {
            Text("Open Ports").readableHeader()
        }
    }

    @ViewBuilder
    private func web(_ device: Device) -> some View {
        let observation = device.observation
        let title = observation.httpTitle
        let server = observation.httpServer
        let name = observation.upnp?.friendlyName
        let url = webURL(device)
        if title != nil || server != nil || name != nil || url != nil {
            Section {
                if let title {
                    value("Page Title", title)
                }
                if let server {
                    value("Web Server", server)
                }
                if let name {
                    value("UPnP Name", name)
                }
                if let url {
                    Button("Open Web Page", systemImage: "safari") { openURL(url) }
                }
            } header: {
                Text("Web").readableHeader()
            }
        }
    }

    private func webURL(_ device: Device) -> URL? {
        let open = device.observation.openPorts
        if open.contains(443) { return URL(string: "https://\(device.ip.description)") }
        if open.contains(80) { return URL(string: "http://\(device.ip.description)") }
        return nil
    }
}
