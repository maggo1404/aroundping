import SwiftUI

/// Says plainly what iOS does not let a network app do.
struct AboutView: View {
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
    }

    var body: some View {
        List {
            Section {
                limit("MAC Addresses",
                      "iOS hides other devices’ MAC addresses. Some come from the devices themselves, the rest you can enter.")
                limit("Wi-Fi Name", "Apps like this can’t read the Wi-Fi name or signal strength. Name your networks yourself.")
                limit("Monitoring", "iOS wakes apps only occasionally, so AroundPing can’t watch your network all the time.")
                limit("Wake-on-LAN", "iOS may block the broadcast. Then the wake packet only goes to the last known address.")
                limit("Blocking Devices", "Pausing or blocking devices has to be done in your router.")
            } header: {
                Text("Limits Set by iOS").readableHeader()
            }
            Section {
                Text("Networks, devices, history and saved scans stay on this iPhone. Speed test, public IP and connection checks contact internet servers when you use them.")
            } header: {
                Text("Privacy").readableHeader()
            }
            Section {
                NavigationLink("Licences") { LicencesView() }
                LabeledContent("Version", explained: version)
            }
        }
        .navigationTitle("About and Limits")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func limit(_ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
            Text(title).font(.headline)
            Text(text).foregroundStyle(Color.explanatory)
        }
        .accessibilityElement(children: .combine)
    }
}
