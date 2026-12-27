import AroundPingCore
import SwiftUI

/// The editable list of ports probed by the device scan and the Quick port scan.
struct PortListView: View {
    @AppStorage(AppSettings.scanPorts) private var stored = AppSettings.defaultScanPorts
    @State private var input = ""
    @State private var problem: LocalizedStringResource?
    @State private var confirmsReset = false

    private var ports: [UInt16] { AppSettings.ports(fromStored: stored) }
    private var trimmedInput: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let ports = self.ports
        List {
            Section {
                FieldRow(label: "Add Ports") {
                    TextField("For example 8443 or 8000-8100", text: $input)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit { add() }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("ports.input")
                }
                Button("Add", systemImage: "plus") { add() }
                    .disabled(trimmedInput.isEmpty)
                if let problem {
                    Label { Text(problem) } icon: { Image(systemName: "exclamationmark.circle") }
                        .font(.footnote)
                }
            } footer: {
                Text("The device scan and the Quick port scan use this list. The security check adds it to its own risky ports, which it always checks. With fewer ports, devices are harder to recognise; more ports make scans slower.")
                    .foregroundStyle(Color.explanatory)
            }
            Section {
                if ports.isEmpty {
                    Text("No ports in the list. The Quick port scan needs at least one.")
                }
                ForEach(ports, id: \.self) { port in
                    LabeledContent {
                        ExplainedValue(value: PortCatalog.serviceName(for: port) ?? "–")
                    } label: {
                        Text(verbatim: String(port)).monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("port.\(port)")
                }
                .onDelete { offsets in
                    var remaining = ports
                    remaining.remove(atOffsets: offsets)
                    store(remaining)
                    problem = nil
                }
            } header: {
                Text("\(ports.count) of \(PortCatalog.maximumScanPorts) ports").readableHeader()
            }
            Section {
                Button("Reset to Default", systemImage: "arrow.counterclockwise") { confirmsReset = true }
                    .disabled(ports == PortCatalog.quick)
                    .accessibilityIdentifier("ports.reset")
                    .confirmationDialog("Reset the Port List?", isPresented: $confirmsReset, titleVisibility: .visible) {
                        Button("Reset", role: .destructive) {
                            stored = AppSettings.defaultScanPorts
                            problem = nil
                        }
                    } message: {
                        Text("Your changes to the list are lost.")
                    }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .labelStyle(AlignedLabelStyle())
        .navigationTitle("Ports to Check")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
    }

    private func add() {
        guard !trimmedInput.isEmpty else { return }
        guard let new = PortCatalog.parse(trimmedInput) else {
            report(LocalizedStringResource("Enter port numbers from 1 to 65535, separated by commas. Use a hyphen for ranges."))
            return
        }
        let current = ports
        let merged = Set(current).union(new).sorted()
        guard merged.count <= PortCatalog.maximumScanPorts else {
            report(LocalizedStringResource("The list holds at most \(PortCatalog.maximumScanPorts) ports. Remove some or add a smaller range."))
            return
        }
        input = ""
        if merged.count == current.count {
            report(LocalizedStringResource("Already in the list."))
        } else {
            store(merged)
            problem = nil
        }
    }

    private func store(_ ports: [UInt16]) {
        stored = ports.isEmpty ? "" : PortCatalog.text(for: ports)
    }

    private func report(_ message: LocalizedStringResource) {
        problem = message
        AccessibilityNotification.Announcement(String(localized: message)).post()
    }
}
