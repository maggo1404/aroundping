import AroundPingCore
import Combine
import Network
import SwiftUI
import UIKit

/// A shell without state. NavigationLink builds its destination with the list and keeps that value, so a screen
/// with `@State` of its own used as the destination would keep its first `RemoteScan` alive after popping.
/// Built in this body instead, the screen and its scan exist only while it is presented.
struct RemoteScanView: View {
    var body: some View {
        RemoteScanScreen()
    }
}

/// The form with the saved scans, or with `opened` one saved scan.
private struct RemoteScanScreen: View {
    private enum Field { case range, dns }

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @AppStorage(AppSettings.remoteRange) private var range = ""
    @AppStorage(AppSettings.remoteDNSServer) private var dnsServer = ""
    @State private var scan: RemoteScan
    @State private var selected: RemoteDeviceView.Selection?
    @FocusState private var focus: Field?
    /// Counts scans, to bring the results into view once per start.
    @State private var starts = 0
    @State private var records: [SavedRemoteScan] = []
    @State private var openedRecord: SavedRemoteScan?
    @State private var renamed: SavedRemoteScan?
    @State private var deleted: SavedRemoteScan?
    @State private var isSaving = false
    @State private var saveReplaces = false
    @State private var name = ""

    private let isOpened: Bool

    private static let statusID = "remote.status"

    init(opened: SavedRemoteScan? = nil) {
        isOpened = opened != nil
        _scan = State(initialValue: RemoteScan(saved: opened))
    }

    var body: some View {
        ScrollViewReader { proxy in
            screen
                .onChange(of: starts) {
                    // One step later: on the first start the results do not exist yet in this update.
                    Task {
                        withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(Self.statusID, anchor: .top) }
                    }
                }
        }
    }

    private var screen: some View {
        list
            .navigationDestination(item: $openedRecord) { RemoteScanScreen(opened: $0) }
            .alert("Save Scan", isPresented: $isSaving) {
                TextField("Name", text: $name)
                Button("Save") {
                    let name = trimmedName
                    Task { await scan.save(name: name) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if saveReplaces {
                    Text("A saved scan of this range already exists and is updated.")
                } else {
                    Text("Leave the name empty to use the range.")
                }
            }
            .alert("Rename", isPresented: isPresented($renamed), presenting: renamed) { record in
                TextField("Name", text: $name)
                Button("Save") {
                    let name = trimmedName
                    change { try await model.store.renameSavedScan(record.id, to: name.isEmpty ? nil : name) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { record in
                Text(verbatim: record.subnet.description)
            }
            .alert("Delete Saved Scan?", isPresented: isPresented($deleted), presenting: deleted) { record in
                Button("Delete", role: .destructive) {
                    change { try await model.store.deleteSavedScan(record.id) }
                }
                Button("Cancel", role: .cancel) {}
            } message: { record in
                Text("The saved results of “\(record.title)” are deleted from this iPhone.")
            }
    }

    private var list: some View {
        List {
            if !isOpened { form }
            if let subnet = scan.subnet {
                results(subnet)
            }
            if !isOpened && !records.isEmpty {
                SavedScanList(scans: records) { record in
                    focus = nil
                    openedRecord = record
                } rename: { record in
                    name = record.name ?? ""
                    renamed = record
                } delete: { record in
                    deleted = record
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .labelStyle(AlignedLabelStyle())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $selected) { selection in RemoteDeviceView(scan: scan, selection: selection) }
        .toolbar {
            if !scan.devices.isEmpty && !scan.run.isRunning { ResultActions(text: report) }
        }
        .safeAreaBar(edge: .bottom) {
            PrimaryActionBar(title: isOpened ? "Update" : "Start", symbol: isOpened ? "arrow.clockwise" : "play.fill",
                             isRunning: scan.run.isRunning,
                             isDisabled: !isOpened && (subnet == nil || !isDNSServerValid), identifier: "tool.action") {
                if scan.run.isRunning { scan.stop() } else { start() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            scan.stopForBackground()
        }
        // Also on the way back from an opened scan.
        .onAppear { reload() }
        .onChange(of: scan.revision) { reload() }
    }

    private var title: Text {
        guard isOpened else { return Text("Remote Network") }
        return Text(verbatim: scan.saved?.title ?? scan.subnet?.description ?? "")
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func isPresented(_ item: Binding<SavedRemoteScan?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    private func reload() {
        guard !isOpened else { return }
        Task {
            records = await model.store.savedScans()
            scan.refresh(from: records)
        }
    }

    private func change(_ work: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await work()
            } catch {
                model.storageProblem = .change
            }
            reload()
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
                status
            }
            actions(scanned)
            if scan.nobodyElseAnswered {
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
            let new = Set(scan.saved?.newDevices.map(\.id) ?? [])
            // A saved scan can hold a device that is gone and another one at its former address.
            let shared = Set(Dictionary(grouping: scan.devices, by: \.ip).filter { $0.value.count > 1 }.keys)
            ForEach(scan.devices) { device in
                row(device, isNew: new.contains(device.id), sharesAddress: shared.contains(device.ip))
            }
        } header: {
            Text("Results for \(scanned.description)").readableHeader()
        } footer: {
            Group {
                if scan.saved == nil {
                    Text("These results are kept only if you save them.")
                } else {
                    Text("Saved on this iPhone. “Update” in the saved scan refreshes it.")
                }
            }
            .foregroundStyle(Color.explanatory)
        }
    }

    @ViewBuilder
    private var status: some View {
        if scan.run.isRunning {
            ProgressView(value: scan.progress) {
                Text("\(scan.found.count) devices found")
            }
        } else {
            if let error = scan.run.error { ErrorRow(error: error) }
            if let saved = scan.saved {
                Text("Last updated \(saved.updatedText)")
                    .accessibilityIdentifier("remote.updated")
                Text("Devices: \(saved.devices.count)")
                if saved.updated > saved.created {
                    let missing = saved.devices.count(where: { !$0.isOnline })
                    Text("\(saved.newDevices.count) new, \(missing) not found")
                        .accessibilityIdentifier("remote.changes")
                }
                if scan.hasRun && !scan.isComplete {
                    Text(scan.interruption)
                } else if !saved.isComplete {
                    Text("The last scan was stopped early, so the list may be incomplete.")
                }
                if scan.leftUnchanged {
                    Text("Nobody answered, so the saved results are unchanged.")
                        .accessibilityIdentifier("remote.unchanged")
                }
                if let server = saved.dnsServer {
                    LabeledContent("DNS Server", explained: server)
                }
            } else if scan.run.error == nil || !scan.found.isEmpty {
                // Said with results too: a stopped scan must not look complete.
                Text("\(scan.found.count) devices found")
                if !scan.isComplete { Text(scan.interruption) }
            }
        }
    }

    @ViewBuilder
    private func actions(_ scanned: Subnet) -> some View {
        if !scan.run.isRunning {
            if scan.saved == nil {
                // Nothing worth keeping when at most this iPhone was found.
                if !scan.found.allSatisfy(\.observation.isSelf) {
                    Button("Save Scan", systemImage: "square.and.arrow.down") { askForName() }
                        .accessibilityIdentifier("remote.save")
                }
            } else {
                NavigationLink {
                    // Addresses of the other network; local devices may use the same ones.
                    PortScanView(host: scanned.description, recordsResults: false)
                } label: {
                    Label("Scan Ports in This Range", systemImage: "door.left.hand.open")
                }
                .accessibilityIdentifier("remote.portscan")
            }
        }
    }

    private func askForName() {
        focus = nil
        name = ""
        saveReplaces = records.contains { $0.subnet == scan.subnet && $0.dnsServer == scan.dnsServer }
        isSaving = true
    }

    private func row(_ device: Device, isNew: Bool, sharesAddress: Bool) -> some View {
        Button {
            focus = nil
            selected = RemoteDeviceView.Selection(id: device.id, ip: device.ip)
        } label: {
            HStack(spacing: Theme.Spacing.small) {
                DeviceRow(device: device, isNew: isNew)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.explanatory)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("remote.row.\(device.ip.description)" + (sharesAddress ? ".\(device.id.uuidString)" : ""))
    }

    private var report: String {
        let scanned = scan.subnet?.description ?? ""
        var lines = [String(localized: "Remote scan of \(scanned)")]
        if let saved = scan.saved {
            if let name = saved.name { lines.append(name) }
            lines.append(String(localized: "Last updated \(saved.updatedText)"))
        }
        if scan.hasRun && !scan.isComplete {
            lines.append(String(localized: scan.interruption))
        } else if scan.saved?.isComplete == false {
            lines.append(String(localized: "The last scan was stopped early, so the list may be incomplete."))
        }
        if scan.nobodyElseAnswered {
            lines.append(String(localized: "Nobody answered. Is the VPN connected and the range right? Devices can also block requests."))
        }
        if scan.dnsServerSilent {
            lines.append(String(localized: "The DNS server did not answer, so names are missing."))
        }
        if scan.dnsServerDenied {
            lines.append(String(localized: "The DNS server is in your local network and iOS refuses access to it, so names are missing. Allow Local Network for AroundPing in Settings."))
        }
        let new = Set(scan.saved?.newDevices.map(\.id) ?? [])
        lines += scan.devices.map { device in
            var parts = [device.ip.description]
            if device.displayName != device.ip.description { parts.append(device.displayName) }
            if let vendor = device.identity.vendor, vendor != device.displayName { parts.append(vendor) }
            if new.contains(device.id) { parts.append(String(localized: "New")) }
            if !device.isOnline {
                parts.append(String(localized: "Offline"))
            } else if let latency = device.observation.latency {
                parts.append(Format.latency(latency))
            }
            return parts.joined(separator: "  ")
        }
        return lines.joined(separator: "\n")
    }

    private func start() {
        focus = nil
        if isOpened {
            guard let subnet = scan.subnet else { return }
            scan.start(subnet, dnsServer: scan.dnsServer, model: model)
        } else {
            guard let subnet, isDNSServerValid else { return }
            let server = trimmedDNSServer
            scan.start(subnet, dnsServer: server.isEmpty ? nil : server, model: model)
        }
        starts += 1
    }
}
