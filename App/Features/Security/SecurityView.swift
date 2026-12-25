import AroundPingCore
import Combine
import SwiftUI
import UIKit

struct SecurityView: View {
    @Environment(AppModel.self) private var model
    @State private var check = SecurityCheck()

    init() {}

    var body: some View {
        NavigationStack {
            List {
                ErrorSection(error: check.run.error)
                if model.hasCheckedNetwork && model.network == nil {
                    Section {
                        Label("Connect to Wi-Fi to check your network.", systemImage: "wifi.slash")
                    }
                }
                if check.networkChanged {
                    Section {
                        Label("The check stopped because the network changed.", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                if model.isScanning && !check.run.isRunning {
                    Section { ProgressView("Scanning your network") }
                }
                if check.run.isRunning {
                    progressSection
                } else if let report {
                    let findings = current(report.findings)
                    summarySection(report, findings)
                    ForEach(SecurityFinding.Severity.allCases.reversed(), id: \.self) { severity in
                        findingsSection(severity, findings.filter { $0.severity == severity && $0.kind != .possibleCamera })
                    }
                    routerSection(report)
                    cameraSection(findings.filter { $0.kind == .possibleCamera })
                } else {
                    introSection
                }
            }
            .labelStyle(AlignedLabelStyle())
            .navigationTitle("Security")
            .safeAreaBar(edge: .bottom) {
                PrimaryActionBar(title: "Check Network", symbol: "checkmark.shield", isRunning: check.run.isRunning,
                                 isDisabled: model.devices.isEmpty || model.isScanning || model.network == nil, identifier: "security.check") {
                    if check.run.isRunning { check.run.stop() } else { check.start(model) }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                check.run.stop()
            }
        }
    }

    /// A report only counts for the network it was made on.
    private var report: SecurityCheck.Report? {
        check.report.flatMap { $0.networkID == model.profile?.id ? $0 : nil }
    }

    /// The report stays as checked; only devices confirmed since then drop out.
    private func current(_ findings: [SecurityFinding]) -> [SecurityFinding] {
        findings.filter { finding in
            finding.kind != .unknownDevice || model.devices.first { $0.id == finding.deviceID }?.isKnown != true
        }
    }

    private var introSection: some View {
        Section {
            if model.devices.isEmpty {
                Text("No devices known yet. Scan your network first.")
                if !model.isScanning {
                    Button("Scan Network", systemImage: "dot.radiowaves.left.and.right") { model.startScan() }
                        .disabled(model.network == nil)
                }
            } else {
                Text("The check looks for risky open services on your devices, inspects your router, and lists devices you have not confirmed yet.")
            }
        } footer: {
            Text("Only check networks that are yours or that you may test.").foregroundStyle(Color.explanatory)
        }
    }

    private var progressSection: some View {
        Section {
            if check.total > 0 && check.completed < check.total {
                ProgressView(value: Double(check.completed), total: Double(check.total)) {
                    Text("\(check.completed) of \(check.total) devices checked")
                }
            } else {
                ProgressView("Checking your router")
            }
        }
    }

    private func summarySection(_ report: SecurityCheck.Report, _ findings: [SecurityFinding]) -> some View {
        let worst = findings.map(\.severity).max()
        let title: LocalizedStringResource = switch worst {
        case .high?: LocalizedStringResource("Action Needed")
        case .medium?: LocalizedStringResource("Some Things to Look At")
        case .low?, .info?: LocalizedStringResource("A Few Notes")
        case nil: LocalizedStringResource("Nothing Found in This Check")
        }
        return Section {
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                Label {
                    Text(title).font(.title3.weight(.semibold))
                } icon: {
                    // No green "all safe" mark: finding nothing does not prove safety.
                    Image(systemName: worst?.symbol ?? "magnifyingglass")
                        .foregroundStyle(worst?.tint ?? .secondary)
                }
                if worst == nil {
                    Text("This does not prove that your network is secure. Weak passwords, outdated software and devices that were off cannot be detected.")
                        .foregroundStyle(Color.explanatory)
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("security.result")
            LabeledContent("Devices Checked", explained: report.checkedDevices.formatted())
            if report.failedDevices > 0 {
                LabeledContent("Could Not Be Checked", explained: report.failedDevices.formatted())
            }
            LabeledContent("Checked At") {
                Text(report.date, format: .dateTime.hour().minute()).foregroundStyle(Color.explanatory)
            }
        }
    }

    @ViewBuilder
    private func findingsSection(_ severity: SecurityFinding.Severity, _ findings: [SecurityFinding]) -> some View {
        if !findings.isEmpty {
            Section {
                ForEach(findings) { finding in
                    FindingRow(finding: finding, device: model.devices.first { $0.id == finding.deviceID })
                }
            } header: {
                Label {
                    Text(severity.title)
                } icon: {
                    Image(systemName: severity.symbol).foregroundStyle(severity.tint)
                }
                .readableHeader()
            }
        }
    }

    private func routerSection(_ report: SecurityCheck.Report) -> some View {
        Section {
            if let audit = report.audit {
                LabeledContent("Open Ports", explained: audit.openPorts.isEmpty
                    ? String(localized: "None found")
                    : audit.openPorts.sorted().map(String.init).joined(separator: ", "))
                if let mappings = audit.portMappings {
                    if mappings.isEmpty {
                        Text("The router reports no port forwardings set up by devices.")
                    }
                    ForEach(mappings) { mapping in
                        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                            Text("Internet port \(String(mapping.externalPort)) leads to \(mapping.internalClient), port \(String(mapping.internalPort))")
                            Text(verbatim: [mapping.transport, mapping.label].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.footnote).foregroundStyle(Color.explanatory)
                        }
                        .accessibilityElement(children: .combine)
                    }
                } else {
                    Text("Port forwardings could not be read: UPnP port control is off or cannot be checked.")
                }
            } else if let error = report.routerError {
                Text("The router could not be checked.")
                Text(error.advice).font(.footnote).foregroundStyle(Color.explanatory)
            } else {
                Text("The router could not be checked because its address is unknown.")
            }
        } header: {
            Text("Router").readableHeader()
        }
    }

    private func cameraSection(_ findings: [SecurityFinding]) -> some View {
        Section {
            if findings.isEmpty {
                Text("No device found on this network looks like a camera.")
            }
            ForEach(findings) { finding in
                FindingRow(finding: finding, device: model.devices.first { $0.id == finding.deviceID })
            }
        } header: {
            Text("Cameras").readableHeader()
        } footer: {
            Text("This cannot find every camera. Cameras on another network, with their own mobile connection, without any network, or disguised as something else stay invisible.").foregroundStyle(Color.explanatory)
        }
    }
}

private struct FindingRow: View {
    @Environment(AppModel.self) var model
    let finding: SecurityFinding
    let device: Device?

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                Text(finding.explanation)
                Text("What You Can Do").font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text(finding.advice)
            }
            if finding.kind == .unknownDevice, let device, !device.isKnown {
                Button("Mark as Known", systemImage: "checkmark") {
                    var known = device
                    known.isKnown = true
                    Task { await model.save(known) }
                }
                .accessibilityIdentifier("security.markKnown")
            }
        } label: {
            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                Text(finding.title)
                if !subject.isEmpty {
                    Text(verbatim: subject).font(.footnote).foregroundStyle(Color.explanatory)
                }
            }
            .accessibilityIdentifier("security.finding.\(finding.kind.rawValue)")
        }
    }

    private var subject: String {
        var parts: [String] = []
        if let name = finding.deviceName ?? device?.displayName { parts.append(name) }
        if let address = device?.ip.description, address != parts.first { parts.append(address) }
        if let port = finding.port { parts.append("Port \(port)") }
        return parts.joined(separator: " · ")
    }
}
