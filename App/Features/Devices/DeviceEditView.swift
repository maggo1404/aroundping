import AroundPingCore
import SwiftUI

struct DeviceEditView: View {
    let device: Device

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var type: DeviceType?
    @State private var mac: String
    @State private var notes: String
    @State private var confirmsDiscard = false
    @State private var isSaving = false

    init(device: Device) {
        self.device = device
        _name = State(initialValue: device.customName ?? "")
        _type = State(initialValue: device.customType)
        _mac = State(initialValue: device.customMAC?.description ?? "")
        _notes = State(initialValue: device.notes)
    }

    private var trimmedMAC: String { mac.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var macIsValid: Bool { trimmedMAC.isEmpty || MACAddress(trimmedMAC) != nil }
    private var hasChanges: Bool {
        name != (device.customName ?? "") || type != device.customType
            || mac != (device.customMAC?.description ?? "") || notes != device.notes
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(text: $name, prompt: Text(verbatim: device.identity.name ?? device.displayName)) {
                        Text("Name")
                    }
                } header: {
                    Text("Name").readableHeader()
                }
                Section {
                    Picker("Type", selection: $type) {
                        Text("Automatic").tag(DeviceType?.none)
                        ForEach(DeviceType.allCases, id: \.self) { item in
                            Text(item.title).tag(DeviceType?.some(item))
                        }
                    }
                }
                Section {
                    TextField(text: $mac, prompt: Text(verbatim: "AA:BB:CC:DD:EE:FF")) {
                        Text("MAC Address")
                    }
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                } header: {
                    Text("MAC Address").readableHeader()
                } footer: {
                    if macIsValid {
                        Text("Needed for Wake-on-LAN. You find it in your router or on the device.")
                            .foregroundStyle(Color.explanatory)
                    } else {
                        TintedLabel(title: "Enter six pairs of 0–9 and A–F.", symbol: "exclamationmark.circle",
                                    tint: Theme.danger)
                    }
                }
                Section {
                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(3...8)
                } header: {
                    Text("Notes").readableHeader()
                }
            }
            .navigationTitle("Edit Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasChanges { confirmsDiscard = true } else { dismiss() }
                    }
                    .confirmationDialog("Discard Changes?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                        Button("Discard Changes", role: .destructive) { dismiss() }
                        Button("Keep Editing", role: .cancel) {}
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!macIsValid || isSaving)
                        .tint(Theme.prominentFill)
                }
            }
        }
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(hasChanges)
        .storageAlert(inSheet: true)
    }

    private func save() {
        // Start from the newest record so a running scan's evidence is not overwritten.
        var copy = model.devices.first { $0.id == device.id } ?? device
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.customName = trimmedName.isEmpty ? nil : String(trimmedName.prefix(100))
        copy.customType = type
        copy.customMAC = MACAddress(trimmedMAC)
        copy.notes = String(notes.prefix(2000))
        isSaving = true
        // The sheet stays with the entered text if storing fails.
        Task {
            if await model.save(copy) { dismiss() }
            isSaving = false
        }
    }
}
