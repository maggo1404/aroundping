import AroundPingCore
import Combine
import SwiftUI
import UIKit

/// A shell without state, so that the screen and a running range scan end when it is left (see `RemoteScanView`).
struct PortScanView: View {
    private let host: String
    /// false for an address from another network, which must not be written onto a local device with the same one.
    private let recordsResults: Bool

    init(host: String = "", recordsResults: Bool = true) {
        self.host = host
        self.recordsResults = recordsResults
    }

    var body: some View {
        PortScanScreen(host: host, recordsResults: recordsResults)
    }
}

private struct PortScanScreen: View {
    private enum Field { case host, ports }

    private enum Preset: CaseIterable {
        case quick, common, custom

        var title: LocalizedStringResource {
            switch self {
            case .quick: LocalizedStringResource("Quick")
            case .common: LocalizedStringResource("Common")
            case .custom: LocalizedStringResource("Custom")
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focus: Field?
    /// Counts scans, to bring the results into view once per start.
    @State private var starts = 0
    @State private var host: String
    @State private var preset = Preset.quick
    @AppStorage(AppSettings.customPortRange) private var range = AppSettings.defaultCustomPortRange
    @AppStorage(AppSettings.scanPorts) private var storedPorts = AppSettings.defaultScanPorts
    /// Parsed once per edit; large ranges are too slow to expand on every redraw.
    @State private var customPorts: [UInt16]?
    @State private var openPorts: [UInt16] = []
    @State private var progress: PortScanProgress?
    @State private var target = ""
    @State private var run = ToolRun()
    @State private var rangeScan = RangePortScan()
    @State private var selected: IPv4?

    private let recordsResults: Bool

    init(host: String, recordsResults: Bool) {
        _host = State(initialValue: host)
        self.recordsResults = recordsResults
    }

    private static let statusID = "ports.status"

    var body: some View {
        ScrollViewReader { proxy in
            screen
                .onChange(of: starts) {
                    // One step later: the results do not exist yet in this update.
                    Task {
                        withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(Self.statusID, anchor: .top) }
                    }
                }
        }
    }

    private var screen: some View {
        List {
            Section {
                HostField(host: $host, prompt: "Host name, IP address or range", onSubmit: start)
                    .focused($focus, equals: .host)
                Text("A range such as 192.168.1.0/24 or 192.168.1.10-50 checks many addresses.")
                    .font(.footnote)
                    .foregroundStyle(Color.explanatory)
                if let problem = rangeProblem {
                    warning(problem)
                }
                Picker("Ports", selection: $preset) {
                    ForEach(Preset.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(isRunning)
                .accessibilityIdentifier("ports.preset")
                if preset == .custom {
                    FieldRow(label: "Own Ports") {
                        TextField("22, 80, 443 or 8000-8100", text: $range)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                            .submitLabel(.go)
                            .focused($focus, equals: .ports)
                            .onSubmit { start() }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("ports.custom")
                    }
                    Text("Single ports, lists and ranges, separated by commas.")
                        .font(.footnote)
                        .foregroundStyle(Color.explanatory)
                    if ports == nil {
                        Label("Enter port numbers from 1 to 65535, separated by commas. Use a hyphen for ranges.",
                              systemImage: "exclamationmark.circle")
                            .font(.footnote)
                    }
                } else if let ports {
                    LabeledContent("Number of Ports", explained: ports.count.formatted())
                    if preset == .quick {
                        if ports.isEmpty {
                            Label("Your port list is empty. Add at least one port for the Quick scan.",
                                  systemImage: "exclamationmark.circle")
                                .font(.footnote)
                        }
                        NavigationLink("Edit Port List") { PortListView() }
                            .disabled(isRunning)
                    }
                }
                if let addresses, let ports, !ports.isEmpty {
                    Text("Addresses: \(addresses.count) · Ports: \(ports.count) · Checks: \(addresses.count * ports.count)")
                        .accessibilityIdentifier("ports.count")
                    let checks = addresses.count * ports.count
                    if checks > AddressRange.maximumProbes {
                        warning(LocalizedStringResource("That is more than the \(AddressRange.maximumProbes) checks possible at once. Use a smaller range or fewer ports."))
                    } else if checks > 3000 {
                        // Silent addresses cost a whole timeout: about 95 checks a second.
                        Text("This can take up to about \((checks + 5699) / 5700) minutes if many addresses do not answer.")
                            .font(.footnote)
                            .foregroundStyle(Color.explanatory)
                    }
                }
            } footer: {
                Text("Only scan devices and networks that are yours or that you may test.").foregroundStyle(Color.explanatory)
            }
            ErrorSection(error: run.error ?? rangeScan.run.error)
            if let scanned = rangeScan.range {
                rangeResults(scanned)
            } else if progress != nil || run.isRunning {
                Section {
                    // A ForEach, because scrollTo finds its identifiers also before the lazy list has built the row.
                    ForEach([Self.statusID], id: \.self) { _ in
                        if let progress {
                            if run.isRunning {
                                ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1))) {
                                    Text("\(progress.completed) of \(progress.total) ports checked")
                                }
                            } else {
                                Text("\(progress.completed) of \(progress.total) ports checked")
                            }
                        } else {
                            ProgressView("Starting scan")
                        }
                    }
                    ForEach(openPorts, id: \.self) { port in
                        LabeledContent {
                            Text(verbatim: PortCatalog.serviceName(for: port) ?? "–").foregroundStyle(Color.explanatory)
                        } label: {
                            Text(verbatim: String(port)).monospacedDigit()
                        }
                        .textSelection(.enabled)
                    }
                    if let progress, openPorts.isEmpty && !run.isRunning && run.error == nil {
                        if progress.completed >= progress.total && !progress.hostResponded {
                            Label("The device did not answer. It may be off, asleep or blocking every request.",
                                  systemImage: "questionmark.circle")
                        } else if progress.completed >= progress.total {
                            Text("No open port among the \(progress.total) checked. Other ports may still be open.")
                        } else {
                            Text("Stopped before the scan was complete.")
                        }
                    }
                } header: {
                    Text("Open Ports").readableHeader()
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .labelStyle(AlignedLabelStyle())
        .navigationTitle("Port Scan")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let text = reportText { ResultActions(text: text) }
        }
        .safeAreaBar(edge: .bottom) {
            PrimaryActionBar(title: "Start", symbol: "play.fill", isRunning: isRunning,
                             isDisabled: !canStart, identifier: "tool.action") {
                if isRunning { stop() } else { start() }
            }
        }
        .navigationDestination(item: $selected) { ip in
            PortScanView(host: ip.description, recordsResults: recordsResults)
        }
        .onChange(of: range, initial: true) { customPorts = PortCatalog.parse(range).flatMap { $0.isEmpty ? nil : $0 } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            stop()
        }
        // The single scan only: a range scan goes on while one of its hosts is open.
        .onDisappear { run.stop() }
    }

    private var ports: [UInt16]? {
        switch preset {
        case .quick: AppSettings.ports(fromStored: storedPorts)
        case .common: PortCatalog.common
        case .custom: customPorts
        }
    }

    private var trimmedHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var isRunning: Bool { run.isRunning || rangeScan.run.isRunning }

    /// nil while the field holds a single host or nothing.
    private var parsedRange: Result<AddressRange, RemoteRange.Problem>? {
        trimmedHost.isEmpty ? nil : AddressRange.parse(trimmedHost)
    }

    private var addresses: AddressRange? { try? parsedRange?.get() }

    private var rangeProblem: LocalizedStringResource? {
        guard case .failure(let problem)? = parsedRange else { return nil }
        return switch problem {
        case .malformed:
            LocalizedStringResource("This is not an address range. Write it as 192.168.1.0/24 or 192.168.1.10-50.")
        case .tooLarge:
            LocalizedStringResource("This range is too large. At most 1024 addresses can be checked at once.")
        case .notPrivate:
            LocalizedStringResource("Only private ranges can be scanned: 10.x.x.x, 172.16–31.x.x, 192.168.x.x and 100.64–127.x.x.")
        }
    }

    private var canStart: Bool {
        guard !trimmedHost.isEmpty, let ports, !ports.isEmpty, rangeProblem == nil else { return false }
        return (addresses?.count ?? 1) * ports.count <= AddressRange.maximumProbes || addresses == nil
    }

    private func warning(_ text: LocalizedStringResource) -> some View {
        Label { Text(text) } icon: {
            Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.warning)
        }
        .font(.footnote)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ports.problem")
    }

    /// The device's name, where the address really is that device: on the current network.
    private func name(of ip: IPv4) -> String? {
        guard recordsResults, model.network?.subnet.contains(ip) == true,
              let device = model.devices.first(where: { $0.ip == ip }), device.displayName != ip.description
        else { return nil }
        return device.displayName
    }

    private func services(_ ports: [UInt16]) -> String {
        ports.map { port in
            PortCatalog.serviceName(for: port).map { "\(port) \($0)" } ?? String(port)
        }
        .joined(separator: " · ")
    }

    @ViewBuilder
    private func rangeResults(_ scanned: AddressRange) -> some View {
        Section {
            ForEach([Self.statusID], id: \.self) { _ in
                if rangeScan.run.isRunning {
                    if rangeScan.total > 0 {
                        ProgressView(value: Double(rangeScan.completed), total: Double(rangeScan.total)) {
                            Text("\(rangeScan.completed) of \(rangeScan.total) checks done")
                        }
                    } else {
                        ProgressView("Starting scan")
                    }
                } else if !rangeScan.isComplete && rangeScan.run.error == nil {
                    Text("Stopped before the scan was complete. The results are incomplete.")
                }
                Text("\(rangeScan.answered) hosts answered")
                    .accessibilityIdentifier("ports.answered")
            }
            if rangeScan.hosts.isEmpty && rangeScan.isComplete && !rangeScan.run.isRunning {
                if rangeScan.answered == 0 {
                    Label("No host answered. They may be off or blocking every request.", systemImage: "questionmark.circle")
                } else {
                    Text("No open port found among the checked ones.")
                }
            }
            ForEach(rangeScan.hosts) { host in
                hostRow(host)
            }
        } header: {
            Text("Hosts with Open Ports").readableHeader()
        } footer: {
            Text(verbatim: scanned.description).foregroundStyle(Color.explanatory)
        }
    }

    private func hostRow(_ host: RangePortScan.Host) -> some View {
        Button {
            selected = host.ip
        } label: {
            HStack(spacing: Theme.Spacing.small) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: host.ip.description).font(.body.weight(.medium)).monospacedDigit()
                    if let name = name(of: host.ip) {
                        Text(verbatim: name).font(.footnote).foregroundStyle(Color.explanatory)
                    }
                    Text(verbatim: services(host.ports)).font(.footnote).foregroundStyle(Color.explanatory)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.explanatory)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ports.host.\(host.ip.description)")
    }

    private func report(_ scanned: AddressRange) -> String {
        var lines = [String(localized: "Port scan of \(scanned.description)")]
        if !rangeScan.isComplete {
            lines.append(String(localized: "Stopped before the scan was complete. The results are incomplete."))
        }
        lines.append(String(localized: "\(rangeScan.completed) of \(rangeScan.total) checks done"))
        lines.append(String(localized: "\(rangeScan.answered) hosts answered"))
        lines += rangeScan.hosts.map { host in
            [host.ip.description, name(of: host.ip), services(host.ports)].compactMap { $0 }.joined(separator: "  ")
        }
        return lines.joined(separator: "\n")
    }

    private func stop() {
        run.stop()
        rangeScan.run.stop()
    }

    /// The report to copy or share, once a run is over.
    private var reportText: String? {
        if let scanned = rangeScan.range {
            return rangeScan.total > 0 && !rangeScan.run.isRunning ? report(scanned) : nil
        }
        return progress != nil && !run.isRunning ? report : nil
    }

    private var report: String {
        var lines = [String(localized: "Port scan of \(target)")]
        lines.append(String(localized: "\(progress?.completed ?? 0) of \(progress?.total ?? 0) ports checked"))
        if let progress, progress.completed >= progress.total, !progress.hostResponded {
            lines.append(String(localized: "The device did not answer. It may be off, asleep or blocking every request."))
        }
        lines += openPorts.map { "\($0) \(PortCatalog.serviceName(for: $0) ?? "")" }
        return lines.joined(separator: "\n")
    }

    private func start() {
        let host = trimmedHost
        guard canStart, !isRunning, let ports else { return }
        focus = nil
        starts += 1
        if let addresses {
            progress = nil
            run = ToolRun()
            rangeScan.start(addresses, ports: ports, records: recordsResults, model: model)
            return
        }
        rangeScan = RangePortScan()
        let scanner = model.services.portScanner
        openPorts = []
        progress = nil
        target = host
        // Without the current network a stored address may belong to a different device.
        let network = model.network
        let deviceID = network == nil || !recordsResults ? nil : model.devices.first { $0.ip.description == host }?.id
        run.start {
            var found = Set<UInt16>()
            var finished = false
            var responded = false
            var failure: (any Error)?
            do {
                for try await step in scanner.scan(host: host, ports: ports, timeout: 1) {
                    if Task.isCancelled { break }
                    progress = step
                    finished = step.completed >= step.total
                    responded = step.hostResponded
                    if let port = step.openPort, found.insert(port).inserted {
                        openPorts.insert(port, at: openPorts.firstIndex { $0 > port } ?? openPorts.endIndex)
                    }
                }
            } catch {
                failure = error
            }
            // The same address on a network joined mid-scan is another device.
            if let deviceID, responded, model.network?.subnet == network?.subnet, model.network?.gateway == network?.gateway {
                // Progress does not name closed ports, so an unfinished scan only vouches for the open ones.
                await record(found, probed: finished ? Set(ports) : found, for: deviceID)
            }
            if let failure { throw failure }
        }
    }

    private func record(_ open: Set<UInt16>, probed: Set<UInt16>, for id: UUID) async {
        guard !probed.isEmpty else { return }
        _ = try? await model.store.recordPorts(open: open, probed: probed, for: id)
        await model.reload()
    }
}
