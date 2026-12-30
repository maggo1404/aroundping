import AroundPingCore
import Combine
import Network
import SwiftUI
import UIKit

/// One scan of a network the iPhone is not part of. Its results live only here and never reach the store,
/// the device list, the history or notifications.
@Observable final class RemoteScan {
    let run = ToolRun()
    /// Sorted by address.
    private(set) var devices: [Device] = []
    private(set) var subnet: Subnet?
    private(set) var progress = 0.0
    private(set) var dnsServerSilent = false
    private(set) var dnsServerDenied = false
    private(set) var isComplete = false
    private(set) var stoppedInBackground = false
    /// `Device` wants a network; this one is never stored.
    private var networkID = UUID()

    // The screen owns the scan in @State, so popping it releases the object and ends the scan here.
    // Not in onDisappear: that also runs when a result or another tab only covers the screen.
    isolated deinit {
        run.stop()
    }

    func start(_ subnet: Subnet, dnsServer: String?, ports: [UInt16], with scanner: any NetworkScanning) {
        self.subnet = subnet
        networkID = UUID()
        devices = []
        progress = 0
        dnsServerSilent = false
        dnsServerDenied = false
        isComplete = false
        stoppedInBackground = false
        // Weak, and held strongly only while one event is handled, so that nothing but the screen keeps the scan alive.
        run.start { [weak self] in
            for try await event in scanner.scanRemote(subnet, dnsServer: dnsServer, options: ScanOptions(ports: ports)) {
                guard let self, !Task.isCancelled else { return }
                switch event {
                case .progress(let value): self.progress = min(max(value, 0), 1)
                case .observed(let observation): self.add(observation)
                case .dnsServerSilent: self.dnsServerSilent = true
                case .dnsServerDenied: self.dnsServerDenied = true
                }
            }
            if !Task.isCancelled { self?.isComplete = true }
        }
    }

    func stopForBackground() {
        guard run.isRunning else { return }
        run.stop()
        stoppedInBackground = true
    }

    /// Why an ended scan is not complete.
    var interruption: LocalizedStringResource {
        stoppedInBackground
            ? LocalizedStringResource("Stopped because the app went to the background. The results are incomplete.")
            : LocalizedStringResource("Stopped before the scan was complete.")
    }

    /// Each observation of an address replaces the previous one.
    private func add(_ observation: DeviceObservation) {
        var device = Device(networkID: networkID, observation: observation,
                            identity: DeviceClassifier.identify(observation), firstSeen: .now, lastSeen: .now)
        if let index = devices.firstIndex(where: { $0.ip == observation.ip }) {
            device.id = devices[index].id
            devices[index] = device
        } else {
            devices.insert(device, at: devices.firstIndex { $0.ip > observation.ip } ?? devices.endIndex)
        }
    }
}

/// A shell without state. NavigationLink builds its destination with the list and keeps that value, so a screen
/// with `@State` of its own used as the destination would keep its first `RemoteScan` alive after popping.
/// Built in this body instead, the screen and its scan exist only while it is presented.
struct RemoteScanView: View {
    var body: some View {
        RemoteScanScreen()
    }
}

private struct RemoteScanScreen: View {
    private enum Field { case range, dns }

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @AppStorage(AppSettings.remoteRange) private var range = ""
    @AppStorage(AppSettings.remoteDNSServer) private var dnsServer = ""
    @State private var scan = RemoteScan()
    @State private var selected: IPv4?
    @FocusState private var focus: Field?
    /// Counts scans, to bring the results into view once per start.
    @State private var starts = 0

    private static let statusID = "remote.status"

    var body: some View {
        ScrollViewReader { proxy in
            list
                .onChange(of: starts) {
                    // One step later: on the first start the results do not exist yet in this update.
                    Task {
                        withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(Self.statusID, anchor: .top) }
                    }
                }
        }
    }

    private var list: some View {
        List {
            form
            if let subnet = scan.subnet {
                results(subnet)
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .labelStyle(AlignedLabelStyle())
        .navigationTitle("Remote Network")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $selected) { ip in RemoteDeviceView(scan: scan, ip: ip) }
        .toolbar {
            if !scan.devices.isEmpty && !scan.run.isRunning { ResultActions(text: report) }
        }
        .safeAreaBar(edge: .bottom) {
            PrimaryActionBar(title: "Start", symbol: "play.fill", isRunning: scan.run.isRunning,
                             isDisabled: subnet == nil || !isDNSServerValid, identifier: "tool.action") {
                if scan.run.isRunning { scan.run.stop() } else { start() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            scan.stopForBackground()
        }
    }

    private var trimmedRange: String { range.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var subnet: Subnet? { try? RemoteRange.parse(trimmedRange).get() }

    private var trimmedDNSServer: String { dnsServer.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Blank, an IPv6 address, or something made of the characters of IPv4 addresses and host names.
    private var isDNSServerValid: Bool {
        let server = trimmedDNSServer
        if server.isEmpty { return true }
        if server.contains(":") { return IPv6Address(server) != nil }
        return !server.hasPrefix(".") && !server.contains("..")
            && server.allSatisfy { $0.isLetter || $0.isNumber || "-._".contains($0) }
    }

    /// Nothing is said about a field nobody has typed into.
    private var problem: LocalizedStringResource? {
        guard !trimmedRange.isEmpty, case .failure(let problem) = RemoteRange.parse(trimmedRange) else { return nil }
        return switch problem {
        case .malformed:
            LocalizedStringResource("Enter an address and a prefix length, for example 192.168.1.0/24.")
        case .tooLarge:
            LocalizedStringResource("This range is too large. At most /22 (1024 addresses) can be scanned at once.")
        case .notPrivate:
            LocalizedStringResource("Only private ranges can be scanned: 10.x.x.x, 172.16–31.x.x, 192.168.x.x and 100.64–127.x.x.")
        }
    }

    private var form: some View {
        Section {
            FieldRow(label: "IP Range") {
                TextField("For example 192.168.1.0/24", text: $range)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($focus, equals: .range)
                    .onSubmit { start() }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("remote.range")
            }
            if let problem {
                Label { Text(problem) } icon: {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.warning)
                }
                .font(.footnote)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("remote.problem")
            }
            FieldRow(label: "DNS Server (Optional)") {
                TextField("Address or host name", text: $dnsServer)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($focus, equals: .dns)
                    .onSubmit { start() }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("remote.dns")
            }
            if !isDNSServerValid {
                Label { Text("Enter an IP address or a host name without spaces, or leave the field empty.") } icon: {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.warning)
                }
                .font(.footnote)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("remote.dns.problem")
            }
            Text("The DNS server of the other network provides the device names. Without an entry, the normal DNS server is used.")
                .font(.footnote)
                .foregroundStyle(Color.explanatory)
        } footer: {
            Text("This iPhone must be able to reach the network, for example through a VPN or a route in your router. Only scan networks that are yours or that you may test.")
                .foregroundStyle(Color.explanatory)
        }
    }

    @ViewBuilder
    private func results(_ scanned: Subnet) -> some View {
        Section {
            // A ForEach, because scrollTo finds its identifiers also before the lazy list has built the row.
            ForEach([Self.statusID], id: \.self) { _ in
                if scan.run.isRunning {
                    ProgressView(value: scan.progress) {
                        Text("\(scan.devices.count) devices found")
                    }
                } else {
                    if let error = scan.run.error { ErrorRow(error: error) }
                    // Said with results too: a stopped scan must not look complete.
                    if scan.run.error == nil || !scan.devices.isEmpty {
                        Text("\(scan.devices.count) devices found")
                        if !scan.isComplete { Text(scan.interruption) }
                    }
                }
            }
            if nobodyElseAnswered {
                Label("Nobody answered. Is the VPN connected and the range right? Devices can also block requests.",
                      systemImage: "questionmark.circle")
            }
            if scan.dnsServerDenied {
                Label("The DNS server is in your local network and iOS refuses access to it, so names are missing. Allow Local Network for AroundPing in Settings.",
                      systemImage: "lock.trianglebadge.exclamationmark")
                Button("Open Settings", systemImage: "gear") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            if scan.dnsServerSilent {
                Label("The DNS server did not answer, so names are missing.", systemImage: "exclamationmark.triangle")
            }
            if let local = model.network?.subnet, local.contains(scanned.network) || scanned.contains(local.network) {
                Label("This range includes the network you are in. The Devices tab finds more there.",
                      systemImage: "info.circle")
            }
            ForEach(scan.devices) { device in row(device) }
        } header: {
            Text("Results for \(scanned.description)").readableHeader()
        } footer: {
            Text("These results are not saved. They are gone when you leave this screen.")
                .foregroundStyle(Color.explanatory)
        }
    }

    /// This iPhone is listed when its own address lies in the range, which says nothing about the network.
    private var nobodyElseAnswered: Bool {
        scan.isComplete && scan.devices.allSatisfy(\.observation.isSelf)
    }

    private func row(_ device: Device) -> some View {
        Button {
            focus = nil
            selected = device.ip
        } label: {
            HStack(spacing: Theme.Spacing.small) {
                DeviceRow(device: device, isNew: false)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.explanatory)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("remote.row.\(device.ip.description)")
    }

    private var report: String {
        let scanned = scan.subnet?.description ?? ""
        var lines = [String(localized: "Remote scan of \(scanned)")]
        if !scan.isComplete { lines.append(String(localized: scan.interruption)) }
        if nobodyElseAnswered {
            lines.append(String(localized: "Nobody answered. Is the VPN connected and the range right? Devices can also block requests."))
        }
        if scan.dnsServerSilent {
            lines.append(String(localized: "The DNS server did not answer, so names are missing."))
        }
        if scan.dnsServerDenied {
            lines.append(String(localized: "The DNS server is in your local network and iOS refuses access to it, so names are missing. Allow Local Network for AroundPing in Settings."))
        }
        lines += scan.devices.map { device in
            var parts = [device.ip.description]
            if device.displayName != device.ip.description { parts.append(device.displayName) }
            if let vendor = device.identity.vendor, vendor != device.displayName { parts.append(vendor) }
            if let latency = device.observation.latency { parts.append(Format.latency(latency)) }
            return parts.joined(separator: "  ")
        }
        return lines.joined(separator: "\n")
    }

    private func start() {
        guard let subnet, isDNSServerValid else { return }
        focus = nil
        let server = trimmedDNSServer
        scan.start(subnet, dnsServer: server.isEmpty ? nil : server, ports: model.scanPorts,
                   with: model.services.scanner)
        starts += 1
    }
}
