import AroundPingCore
import SwiftUI
import UIKit

struct DeviceDetailView: View {
    let deviceID: UUID

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppSettings.notifyPresence) private var notifyPresence = false
    @AppStorage(AppSettings.backgroundRefresh) private var backgroundRefresh = true
    @State private var edits = false
    @State private var confirmsDelete = false
    @State private var delivery = DeliveryState()
    /// Keeps the page and an open editor alive if the list drops the device for a moment.
    @State private var lastKnown: Device?

    private var device: Device? {
        model.devices.first { $0.id == deviceID }
    }

    private var shown: Device? { device ?? lastKnown }

    var body: some View {
        Group {
            if let shown {
                content(shown)
            } else {
                ContentUnavailableView("Device Not Found", systemImage: "questionmark.circle")
            }
        }
        .onChange(of: device, initial: true) { _, current in
            if let current { lastKnown = current }
        }
        // Outside the branch above, so typed text survives.
        .sheet(isPresented: $edits) {
            if let shown { DeviceEditView(device: shown) }
        }
        .task(id: scenePhase) {
            if scenePhase == .active { delivery = await DeliveryState.current() }
        }
    }

    private func content(_ device: Device) -> some View {
        List {
            identity(device)
            addresses(device)
            actions(device)
            services(device)
            ports(device)
            Section {
                LabeledContent("First Seen", explained: device.firstSeen.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Last Seen", explained: device.lastSeen.formatted(date: .abbreviated, time: .shortened))
            } header: {
                Text("Seen").readableHeader()
            }
            presence(device)
            if !device.notes.isEmpty {
                Section {
                    Text(verbatim: device.notes).textSelection(.enabled)
                } header: {
                    Text("Notes").readableHeader()
                }
            }
            history
            Section {
                Button("Delete Device", role: .destructive) { confirmsDelete = true }
                    .confirmationDialog("Delete This Device?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                        Button("Delete", role: .destructive) { delete(device) }
                    } message: {
                        Text("Your name and notes for it are removed. It appears again when a scan finds it.")
                    }
            }
        }
        .navigationTitle(Text(verbatim: device.displayName))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Edit") { edits = true }
            }
        }
    }

    // MARK: Sections

    private func identity(_ device: Device) -> some View {
        Section {
            VStack(spacing: Theme.Spacing.small) {
                Image(systemName: device.type.symbol)
                    .font(.largeTitle)
                    .foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
                Text(verbatim: device.displayName)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text(device.type.title).foregroundStyle(Color.explanatory)
                if device.isOnline {
                    TintedLabel(title: "Online", symbol: "checkmark.circle.fill", tint: Theme.online)
                        .labelStyle(CompactLabelStyle())
                } else {
                    Label("Offline", systemImage: "moon.zzz")
                        .labelStyle(CompactLabelStyle())
                        .foregroundStyle(Color.explanatory)
                }
            }
            .frame(maxWidth: .infinity)
            // The content is centred, so the separator must not start at the first text.
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            .accessibilityElement(children: .combine)
            if let vendor = device.identity.vendor, !vendor.isEmpty {
                LabeledContent("Vendor", explained: vendor)
            }
            if let name = device.identity.model, !name.isEmpty {
                LabeledContent("Model", explained: name)
            }
            if model.isNew(device) {
                Button("Mark as Known", systemImage: "checkmark.circle") {
                    var copy = device
                    copy.isKnown = true
                    Task { await model.save(copy) }
                }
            }
        }
    }

    private func addresses(_ device: Device) -> some View {
        Section {
            CopyRow(title: "IP Address", value: device.ip.description)
            if let mac = device.mac {
                CopyRow(title: "MAC Address", value: mac.description)
            }
            if let name = device.observation.mdnsName {
                CopyRow(title: "Bonjour Name", value: name)
            }
            if let name = device.observation.reverseDNSName {
                CopyRow(title: "DNS Name", value: name)
            }
            if let name = device.observation.netbiosName {
                CopyRow(title: "NetBIOS Name", value: name)
            }
            if let latency = device.observation.latency {
                LabeledContent("Response Time", explained: Format.latency(latency))
            }
        } header: {
            Text("Addresses").readableHeader()
        } footer: {
            if device.mac == nil {
                Text("iOS hides MAC addresses. You can enter it with Edit, for example from your router.")
                    .foregroundStyle(Color.explanatory)
            }
        }
    }

    private func actions(_ device: Device) -> some View {
        Section {
            NavigationLink {
                PingView(host: device.ip.description)
            } label: {
                Label("Ping", systemImage: "waveform.path.ecg")
            }
            NavigationLink {
                TracerouteView(host: device.ip.description)
            } label: {
                Label("Traceroute", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
            }
            NavigationLink {
                PortScanView(host: device.ip.description)
            } label: {
                Label("Port Scan", systemImage: "door.left.hand.open")
            }
            NavigationLink {
                WakeOnLANView(device: device)
            } label: {
                Label("Wake-on-LAN", systemImage: "power")
            }
            if let url = webURL(device) {
                Button("Open Web Page", systemImage: "safari") { openURL(url) }
            }
        } header: {
            Text("Actions").readableHeader()
        }
    }

    private func webURL(_ device: Device) -> URL? {
        let open = device.observation.openPorts
        if open.contains(443) { return URL(string: "https://\(device.ip.description)") }
        if open.contains(80) { return URL(string: "http://\(device.ip.description)") }
        return nil
    }

    @ViewBuilder
    private func services(_ device: Device) -> some View {
        let services = device.observation.services.sorted { ($0.type, $0.name) < ($1.type, $1.name) }
        if !services.isEmpty {
            Section {
                ForEach(services, id: \.self) { service in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: service.name)
                        Text(verbatim: service.port.map { "\(service.type) · \($0)" } ?? service.type)
                            .font(.footnote)
                            .foregroundStyle(Color.explanatory)
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Text("Services").readableHeader()
            }
        }
    }

    @ViewBuilder
    private func ports(_ device: Device) -> some View {
        let ports = device.observation.openPorts.sorted()
        if !ports.isEmpty {
            Section {
                ForEach(ports, id: \.self) { port in
                    LabeledContent {
                        Text(verbatim: PortCatalog.serviceName(for: port) ?? "–").foregroundStyle(Color.explanatory)
                    } label: {
                        Text(verbatim: String(port)).monospacedDigit()
                    }
                }
            } header: {
                Text("Open Ports").readableHeader()
            }
        }
    }

    private func presence(_ device: Device) -> some View {
        Section {
            Toggle("Notify When Presence Changes", isOn: Binding(
                get: { device.notifiesOnPresence && notifyPresence },
                set: { setNotifies($0, device: device) }
            ))
            if device.notifiesOnPresence && !notifyPresence {
                Text("Presence messages are turned off in AroundPing’s settings. Turn this on to enable them again.")
                    .foregroundStyle(Color.explanatory)
            }
            if (device.notifiesOnPresence && notifyPresence) || delivery.notificationsDenied {
                DeliveryHints(state: delivery, appRefreshOn: backgroundRefresh)
            }
        } footer: {
            Text("Checked at each scan while AroundPing is open and during background refresh. iOS decides when that runs, so a message can arrive late or not at all.")
                .foregroundStyle(Color.explanatory)
        }
    }

    @ViewBuilder
    private var history: some View {
        let own = model.events.filter { $0.deviceID == deviceID }.prefix(20)
        if !own.isEmpty {
            Section {
                ForEach(Array(own)) { event in
                    EventRow(event: event, showsDate: true)
                }
            } header: {
                Text("History").readableHeader()
            }
        }
    }

    // MARK: Actions

    private func setNotifies(_ on: Bool, device: Device) {
        Task {
            if on {
                guard await Notifier.requestAuthorization() else {
                    delivery.notificationsDenied = true
                    return
                }
                // Without the global switch the per-device one would do nothing.
                notifyPresence = true
            }
            delivery.notificationsDenied = false
            var copy = self.device ?? device
            copy.notifiesOnPresence = on
            await model.save(copy)
        }
    }

    private func delete(_ device: Device) {
        Task {
            await model.delete(device)
            dismiss()
        }
    }
}

/// A labelled value that copies itself on tap.
private struct CopyRow: View {
    let title: LocalizedStringKey
    let value: String
    @State private var copies = 0
    @State private var showsCheckmark = false

    var body: some View {
        Button {
            UIPasteboard.general.string = value
            copies += 1
            AccessibilityNotification.Announcement(String(localized: "Copied")).post()
        } label: {
            LabeledContent {
                HStack(spacing: Theme.Spacing.small) {
                    Text(verbatim: value).monospacedDigit().foregroundStyle(Color.explanatory)
                    Image(systemName: showsCheckmark ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                }
            } label: {
                Text(title).foregroundStyle(Color.primary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Copies the value")
        .sensoryFeedback(.success, trigger: copies)
        .task(id: copies) {
            guard copies > 0 else { return }
            showsCheckmark = true
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { showsCheckmark = false }
        }
    }
}
