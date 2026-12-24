import AroundPingCore
import SwiftUI

struct WakeOnLANView: View {
    @Environment(AppModel.self) private var model
    @State private var deviceID: UUID?
    @State private var address: String
    /// What the device picker filled in, as opposed to what the user typed.
    @State private var filled: String
    @State private var ipText = ""
    @State private var result: WakeOnLANResult?
    @State private var run = ToolRun()

    init(device: Device? = nil) {
        let mac = device?.mac?.description ?? ""
        _deviceID = State(initialValue: device?.id)
        _address = State(initialValue: mac)
        _filled = State(initialValue: mac)
    }

    var body: some View {
        List {
            Section {
                Picker("Device", selection: $deviceID) {
                    Text("Enter Address by Hand").tag(UUID?.none)
                    ForEach(model.devices) { device in
                        Text(verbatim: device.displayName).tag(UUID?.some(device.id))
                    }
                }
                FieldRow(label: "MAC Address") {
                    TextField("AA:BB:CC:DD:EE:FF", text: $address, axis: .vertical)
                        .textInputAutocapitalization(.characters)
                        .keyboardType(.asciiCapable)
                        .autocorrectionDisabled()
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("wol.mac")
                }
                if !address.isEmpty && mac == nil {
                    Label("A MAC address has 12 characters from 0–9 and A–F.", systemImage: "exclamationmark.circle")
                        .font(.footnote)
                }
                if let device, let mac, device.mac != mac {
                    Button("Save Address for This Device") { save(mac, to: device) }
                }
                if device == nil {
                    FieldRow(label: "IP Address (Optional)") {
                        TextField("For example 192.168.1.10", text: $ipText)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                            .frame(minHeight: 44)
                    }
                    if !isIPUsable {
                        Label("Enter four numbers from 0 to 255, for example 192.168.1.10.",
                              systemImage: "exclamationmark.circle")
                            .font(.footnote)
                    }
                }
            } footer: {
                VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                    if device == nil {
                        Text("iOS usually blocks the signal to the whole network unless the app comes from a paid developer account. With the device's IP address, the signal can be sent there directly.")
                    }
                    Text("iOS does not reveal the MAC addresses of other devices. You find it in the device's network settings or in your router. Wake-on-LAN must be turned on at the device.")
                }
                .foregroundStyle(Color.explanatory)
            }
            ErrorSection(error: run.error)
            if let result {
                Section {
                    switch result {
                    case .broadcast:
                        Label("Wake signal sent to the whole network. Whether the device wakes up depends on its settings.",
                              systemImage: "checkmark.circle")
                    case .unicastOnly:
                        Label {
                            Text("Sent only to the last known address. iOS did not allow sending to the whole network, so a sleeping device will often not receive the signal. Your router may offer its own wake function.")
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                        }
                    }
                } header: {
                    Text("Result").readableHeader()
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .labelStyle(AlignedLabelStyle())
        .navigationTitle("Wake-on-LAN")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaBar(edge: .bottom) {
            PrimaryActionBar(title: "Wake", symbol: "power", isRunning: run.isRunning,
                             isDisabled: mac == nil || (device == nil && !isIPUsable), identifier: "tool.action") {
                if run.isRunning { run.stop() } else { wake() }
            }
        }
        .onChange(of: deviceID) {
            result = nil
            if let known = device?.mac?.description {
                address = known
                filled = known
            } else if address == filled {
                address = ""
                filled = ""
            }
        }
        .onDisappear { run.stop() }
    }

    private var device: Device? { model.devices.first { $0.id == deviceID } }

    private var mac: MACAddress? { MACAddress(address) }

    private var typedIP: String { ipText.trimmingCharacters(in: .whitespaces) }

    private var isIPUsable: Bool { typedIP.isEmpty || IPv4(typedIP) != nil }

    private func save(_ mac: MACAddress, to device: Device) {
        var changed = device
        changed.customMAC = mac
        // Now it belongs to this device and must not carry over to the next one picked.
        address = mac.description
        filled = mac.description
        Task { await model.save(changed) }
    }

    private func wake() {
        guard let mac else { return }
        let sender = model.services.wakeOnLAN
        let subnet = model.network?.subnet
        let lastKnownIP = device?.ip ?? IPv4(typedIP)
        result = nil
        run.start {
            guard let subnet else { throw NetworkToolError.noLocalNetwork }
            let outcome = try await sender.wake(mac, subnet: subnet, lastKnownIP: lastKnownIP)
            if !Task.isCancelled { result = outcome }
        }
    }
}
