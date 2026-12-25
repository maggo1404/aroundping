import AroundPingCore
import SwiftUI

/// Loaded only on request, because the lookup discloses the address to a third party.
struct PublicIPSection: View {
    @Environment(AppModel.self) private var model
    @State private var info: PublicIPInfo?
    @State private var run = ToolRun()

    var body: some View {
        Section {
            if let info {
                LabeledContent("IP Address") {
                    Text(verbatim: info.ip).textSelection(.enabled).foregroundStyle(Color.explanatory)
                }
                .accessibilityIdentifier("publicIP.address")
                if let provider = info.provider {
                    LabeledContent("Provider", explained: provider)
                }
                if let asn = info.asn {
                    LabeledContent("AS Number", explained: "AS" + String(asn))
                }
                if let place = place(info) {
                    LabeledContent("Approximate Location", explained: place)
                }
                CopyButton(title: "Copy IP Address", text: info.ip)
            }
            if run.isRunning {
                ProgressView("Looking up your address")
            } else {
                Button(buttonTitle, systemImage: "globe", action: load)
                    .accessibilityIdentifier("publicIP.load")
            }
            if let error = run.error { ErrorRow(error: error) }
        } header: {
            Text("Public Address").readableHeader()
        } footer: {
            Text("This asks Cloudflare, or ipify if Cloudflare does not answer, which address and provider you use. Nothing is sent until you tap the button.").foregroundStyle(Color.explanatory)
        }
    }

    private var buttonTitle: LocalizedStringKey {
        info == nil ? "Show Public IP Address" : "Refresh"
    }

    private func place(_ info: PublicIPInfo) -> String? {
        let country = info.countryCode.map { Locale.current.localizedString(forRegionCode: $0) ?? $0 }
        let parts = [info.city, country].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func load() {
        let internet = model.services.internet
        info = nil
        run.start {
            let result = try await internet.publicIP()
            if !Task.isCancelled { info = result }
        }
    }
}
