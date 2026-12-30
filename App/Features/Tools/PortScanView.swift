import AroundPingCore
import Combine
import SwiftUI
import UIKit

struct PortScanView: View {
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

    /// false for an address from another network, which must not be written onto a local device with the same one.
    private let recordsResults: Bool

    init(host: String = "", recordsResults: Bool = true) {
        _host = State(initialValue: host)
        self.recordsResults = recordsResults
    }

    var body: some View {
        List {
            Section {
                HostField(host: $host, onSubmit: start)
                Picker("Ports", selection: $preset) {
                    ForEach(Preset.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .disabled(run.isRunning)
                if preset == .custom {
                    FieldRow(label: "Port Range") {
                        TextField("For example 22, 80, 8000-8100", text: $range)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                            .frame(minHeight: 44)
                    }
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
                            .disabled(run.isRunning)
                    }
                }
            } footer: {
                Text("Only scan devices and networks that are yours or that you may test.").foregroundStyle(Color.explanatory)
            }
            ErrorSection(error: run.error)
            if let progress {
                Section {
                    if run.isRunning {
                        ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1))) {
                            Text("\(progress.completed) of \(progress.total) ports checked")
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
                    if openPorts.isEmpty && !run.isRunning && run.error == nil {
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
            } else if run.isRunning {
                Section { ProgressView("Starting scan") }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .labelStyle(AlignedLabelStyle())
        .navigationTitle("Port Scan")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if progress != nil && !run.isRunning { ResultActions(text: report) }
        }
        .safeAreaBar(edge: .bottom) {
            PrimaryActionBar(title: "Start", symbol: "play.fill", isRunning: run.isRunning,
                             isDisabled: trimmedHost.isEmpty || ports?.isEmpty != false, identifier: "tool.action") {
                if run.isRunning { run.stop() } else { start() }
            }
        }
        .onChange(of: range, initial: true) { customPorts = PortCatalog.parse(range).flatMap { $0.isEmpty ? nil : $0 } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            run.stop()
        }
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
        guard !host.isEmpty, let ports, !ports.isEmpty else { return }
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
