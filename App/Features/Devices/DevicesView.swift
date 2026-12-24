import AroundPingCore
import SwiftUI
import UIKit

enum DeviceRoute: Hashable {
    case device(UUID)
    case history
}

struct DevicesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @Environment(\.openURL) private var openURL

    @AppStorage(AppSettings.deviceSort) private var sort = DeviceSort.address
    @State private var filter = DeviceFilter.all
    @State private var search = ""
    @State private var showsSettings = false
    @State private var renames = false
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                if showsOverview {
                    overview
                }
                statusSection
                filterSection
                deviceSections
            }
            .accessibilityIdentifier("device-list")
            .navigationTitle("Devices")
            .searchable(text: $search, prompt: "Name, address or vendor")
            .refreshable { await rescan() }
            .toolbar { toolbarItems }
            .navigationDestination(for: DeviceRoute.self) { route in
                switch route {
                case .device(let id): DeviceDetailView(deviceID: id)
                case .history: HistoryView()
                }
            }
            .sheet(isPresented: $showsSettings) { SettingsView() }
            .alert("Name This Network", isPresented: $renames) {
                TextField("Network name", text: $newName)
                Button("Save") { rename() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("iOS doesn’t let apps read the Wi-Fi name, so you can set your own.")
            }
        }
    }

    // MARK: Content

    private var showsOverview: Bool {
        search.isEmpty && model.profile != nil
    }

    /// The map is decoration on top of the counts, so it gives way when space is scarce.
    private var showsOrbit: Bool {
        !typeSize.isAccessibilitySize && verticalSize != .compact && !model.devices.isEmpty
    }

    @ViewBuilder
    private var overview: some View {
        Section {
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                if showsOrbit {
                    OrbitView(devices: model.devices.filter(\.isOnline),
                              newIDs: Set(model.devices.filter { model.isNew($0) }.map(\.id)),
                              isScanning: model.isScanning)
                        .frame(height: 220)
                }
                if let profile = model.profile {
                    if let name = profile.name, !name.isEmpty {
                        Text(verbatim: name).font(.title2.bold())
                    } else {
                        Text("Wi-Fi Network").font(.title2.bold())
                    }
                    Text(verbatim: profile.subnet.description)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(Color.explanatory)
                }
                counts
                if case .scanning(let progress) = model.scanState {
                    ProgressView(value: progress) {
                        Text("Scanning…").font(.footnote)
                    }
                } else if let lastScan = model.lastScan {
                    Text("Last scan: \(lastScan.formatted(date: .abbreviated, time: .shortened))")
                        .font(.footnote)
                        .foregroundStyle(Color.explanatory)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private var counts: some View {
        let online = model.devices.count(where: { $0.isOnline })
        let new = model.devices.count(where: { model.isNew($0) })
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Spacing.tight))
            : AnyLayout(HStackLayout(spacing: Theme.Spacing.regular))
        return layout {
            Label("\(online) online", systemImage: "checkmark.circle")
            if new > 0 {
                TintedLabel(title: "\(new) new", symbol: "sparkle", tint: Theme.warning)
            }
            Label("\(model.devices.count - online) offline", systemImage: "moon.zzz")
                .foregroundStyle(Color.explanatory)
        }
        .labelStyle(CompactLabelStyle())
        .font(.subheadline)
    }

    @ViewBuilder
    private var statusSection: some View {
        if case .failed(let error) = model.scanState {
            Section {
                unavailable(title: error.title, symbol: "exclamationmark.triangle", advice: error.advice) {
                    if error == .localNetworkDenied {
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.prominentFill)
                    }
                    Button("Try Again") { model.startScan() }
                }
            }
        } else if model.scanState == .unanswered {
            Section {
                unavailable(title: "No Device Answered", symbol: "questionmark.circle",
                            advice: "Guest networks often keep devices apart.") {
                    Button("Try Again") { model.startScan() }
                }
            }
        } else if model.hasCheckedNetwork && model.network == nil {
            Section {
                if model.devices.isEmpty {
                    ContentUnavailableView {
                        Label("No Wi-Fi", systemImage: "wifi.slash")
                    } description: {
                        Text("Connect your iPhone to Wi-Fi to find devices.").foregroundStyle(Color.explanatory)
                    }
                } else {
                    Label("No Wi-Fi. You see the last saved state.", systemImage: "wifi.slash")
                }
            }
        } else if model.devices.isEmpty {
            Section {
                if model.isScanning || !model.hasCheckedNetwork {
                    ProgressView("Looking for devices…")
                        .frame(maxWidth: .infinity)
                } else {
                    ContentUnavailableView {
                        Label("No Devices Yet", systemImage: "dot.radiowaves.left.and.right")
                    } description: {
                        Text("Scan your network to see what is connected.").foregroundStyle(Color.explanatory)
                    } actions: {
                        Button("Scan Network") { model.startScan() }
                            .buttonStyle(.borderedProminent)
                            .tint(Theme.prominentFill)
                    }
                }
            }
        }
    }

    private func unavailable<Actions: View>(title: LocalizedStringResource, symbol: String,
                                            advice: LocalizedStringResource,
                                            @ViewBuilder actions: () -> Actions) -> some View {
        ContentUnavailableView {
            Label { Text(title) } icon: { Image(systemName: symbol) }
        } description: {
            Text(advice).foregroundStyle(Color.explanatory)
        } actions: {
            actions()
        }
    }

    @ViewBuilder
    private var filterSection: some View {
        if filter != .all {
            Section {
                Label { Text(filter.title) } icon: { Image(systemName: "line.3.horizontal.decrease") }
                Button("Show All Devices") { filter = .all }
            }
        }
    }

    private var visibleDevices: [Device] {
        model.devices
            .filter { filter.includes($0) && (search.isEmpty || $0.matches(search)) }
            .sorted(by: sort.areInOrder)
    }

    @ViewBuilder
    private var deviceSections: some View {
        let visible = visibleDevices
        section("New", visible.filter { model.isNew($0) })
        section("Online", visible.filter { !model.isNew($0) && $0.isOnline })
        section("Offline", visible.filter { !model.isNew($0) && !$0.isOnline })
        if visible.isEmpty && !model.devices.isEmpty {
            Section {
                if !search.isEmpty {
                    ContentUnavailableView.search(text: search)
                } else {
                    ContentUnavailableView("Nothing Matches This Filter", systemImage: "line.3.horizontal.decrease")
                }
            }
        }
    }

    @ViewBuilder
    private func section(_ title: LocalizedStringKey, _ devices: [Device]) -> some View {
        if !devices.isEmpty {
            Section {
                ForEach(devices) { device in
                    DeviceListRow(device: device)
                }
            } header: {
                Text(title).readableHeader()
            }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Settings", systemImage: "gearshape") { showsSettings = true }
                .accessibilityIdentifier("settings-button")
        }
        ToolbarItem(placement: .topBarLeading) {
            NavigationLink(value: DeviceRoute.history) {
                Label("History", systemImage: "clock.arrow.circlepath")
            }
            .accessibilityIdentifier("history-button")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                if model.isScanning { model.stopScan() } else { model.startScan() }
            } label: {
                if model.isScanning {
                    Label("Stop", systemImage: "stop.fill")
                } else {
                    Label("Scan", systemImage: "arrow.clockwise")
                }
            }
            .disabled(model.network == nil)
            .accessibilityIdentifier("scan-button")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu("More", systemImage: "ellipsis") {
                Picker("Sort By", selection: $sort) {
                    ForEach(DeviceSort.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                Picker("Filter", selection: $filter) {
                    ForEach(DeviceFilter.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                Divider()
                Button("Mark All as Known", systemImage: "checkmark.circle") {
                    Task { await model.markAllKnown() }
                }
                .disabled(!model.devices.contains { model.isNew($0) })
                Button("Rename Network", systemImage: "pencil") {
                    newName = model.profile?.name ?? ""
                    renames = true
                }
                .disabled(model.profile == nil)
                if !model.devices.isEmpty {
                    Divider()
                    exportLinks
                }
            }
        }
    }

    @ViewBuilder
    private var exportLinks: some View {
        let devices = model.devices.sorted(by: DeviceSort.address.areInOrder)
        let csvName = CSVDeviceFile.fileName
        let jsonName = JSONDeviceFile.fileName
        ShareLink(item: CSVDeviceFile(devices: devices), preview: SharePreview(csvName)) {
            Label("Export as CSV", systemImage: "tablecells")
        }
        ShareLink(item: JSONDeviceFile(devices: devices), preview: SharePreview(jsonName)) {
            Label("Export as JSON", systemImage: "curlybraces")
        }
    }

    // MARK: Actions

    private func rescan() async {
        model.startScan()
        while model.isScanning {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
    }

    private func rename() {
        guard let id = model.profile?.id else { return }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { await model.renameNetwork(id, to: name.isEmpty ? nil : name) }
    }
}
