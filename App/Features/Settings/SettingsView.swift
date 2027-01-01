import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage(AppSettings.autoScanMinutes) private var autoScanMinutes = AppSettings.defaultAutoScanMinutes
    @AppStorage(AppSettings.notifyNewDevices) private var notifyNewDevices = false
    @AppStorage(AppSettings.notifyPresence) private var notifyPresence = false
    @AppStorage(AppSettings.backgroundRefresh) private var backgroundRefresh = true
    @State private var delivery = DeliveryState()
    @State private var confirmsErase = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Automatic Scan", selection: $autoScanMinutes) {
                        Text("Off").tag(0)
                        Text("Every Minute").tag(1)
                        Text("Every 5 Minutes").tag(5)
                        Text("Every 15 Minutes").tag(15)
                    }
                } footer: {
                    Text("Repeats the scan while AroundPing is open.")
                        .foregroundStyle(Color.explanatory)
                }
                Section {
                    NavigationLink("Ports to Check") { PortListView() }
                        .accessibilityIdentifier("settings.ports")
                }
                Section {
                    Toggle("New Devices", isOn: notificationBinding($notifyNewDevices))
                    Toggle("Presence of Selected Devices", isOn: notificationBinding($notifyPresence))
                    if notifyNewDevices || notifyPresence || delivery.notificationsDenied {
                        DeliveryHints(state: delivery, appRefreshOn: backgroundRefresh)
                    }
                } header: {
                    Text("Notifications").readableHeader()
                } footer: {
                    Text("Sent after scans while AroundPing is open and after background refreshes. Choose devices for presence messages on their detail page.")
                        .foregroundStyle(Color.explanatory)
                }
                Section {
                    Toggle("Background Refresh", isOn: $backgroundRefresh)
                } footer: {
                    Text("A short check when iOS allows it. iOS decides when this runs, sometimes only rarely. It isn’t continuous monitoring.")
                        .foregroundStyle(Color.explanatory)
                }
                Section {
                    NavigationLink("Known Networks") { NetworksView() }
                    NavigationLink("About and Limits") { AboutView() }
                }
                Section {
                    Button("Erase All Data", role: .destructive) { confirmsErase = true }
                        .confirmationDialog("Erase All Data?", isPresented: $confirmsErase, titleVisibility: .visible) {
                            Button("Erase All Data", role: .destructive) {
                                Task { await model.eraseAll() }
                            }
                        } message: {
                            Text("Networks, devices, history, saved scans and speed tests are deleted from this iPhone. You can’t undo this.")
                        }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .tint(Theme.prominentFill)
                }
            }
            .onChange(of: backgroundRefresh) { model.scheduleBackgroundRefresh() }
            // Permissions can change in the Settings app while this sheet stays open.
            .task(id: scenePhase) {
                if scenePhase == .active { delivery = await DeliveryState.current() }
            }
        }
        .storageAlert(inSheet: true)
    }

    /// Asks for permission only at the moment a notification is switched on.
    private func notificationBinding(_ value: Binding<Bool>) -> Binding<Bool> {
        Binding(
            get: { value.wrappedValue },
            set: { on in
                value.wrappedValue = on
                guard on else { return }
                Task {
                    let granted = await Notifier.requestAuthorization()
                    delivery.notificationsDenied = !granted
                    if !granted { value.wrappedValue = false }
                }
            }
        )
    }
}
