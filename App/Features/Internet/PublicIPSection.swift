import AroundPingCore
import SwiftUI
import UIKit

/// Loaded only on request, because the lookup discloses the addresses to a third party.
struct PublicIPSection: View {
    @Environment(AppModel.self) private var model
    let lookup: PublicAddressLookup

    var body: some View {
        Section {
            if let addresses = lookup.addresses {
                result(addresses)
            }
            if lookup.connectionChanged {
                Label("The connection changed. Look up the addresses again.", systemImage: "arrow.triangle.2.circlepath")
            }
            if lookup.run.isRunning {
                ProgressView("Looking up your addresses")
            } else {
                Button(buttonTitle, systemImage: "globe") { lookup.load(model.services) }
                    .accessibilityIdentifier("publicIP.load")
            }
            if let error = lookup.run.error { ErrorRow(error: error) }
        } header: {
            Text("Public Addresses").readableHeader()
        } footer: {
            Text("This asks Cloudflare, or ipify if Cloudflare does not answer, over IPv4 and IPv6 which address and provider you use. Nothing is sent until you tap the button.").foregroundStyle(Color.explanatory)
        }
    }

    @ViewBuilder
    private func result(_ addresses: PublicAddresses) -> some View {
        let described = describedVersion(addresses)
        let details = described.flatMap { addresses[$0] }.map(Details.init)
        ForEach(PublicAddresses.Version.allCases, id: \.self) { version in
            AddressRow(version: version, address: addresses[version]?.ip,
                       details: ownDetails(addresses[version], unless: version == described, or: details?.provider),
                       isPrimary: addresses.primary == version && addresses[version] != nil)
        }
        if let primary = addresses.primary, addresses[primary] != nil {
            note(Text("When looked up, iOS used the marked address for servers that offer both IPv4 and IPv6."))
        } else if addresses.v4 != nil && addresses.v6 != nil {
            note(Text("Which address iOS uses first could not be determined."))
        }
        if let described, let details {
            if addresses.v4 != nil && addresses.v6 != nil && !details.line.isEmpty {
                note(Text("These details belong to the \(described.name) address."))
            }
            if let provider = details.provider {
                LabeledContent("Provider", explained: provider)
            }
            if let asn = details.asn {
                LabeledContent("AS Number", explained: asn)
            }
            if let place = details.place {
                LabeledContent("Approximate Location", explained: place)
            }
        }
        if let date = lookup.date {
            note(Text("As of \(date.formatted(date: .omitted, time: .shortened))"))
        }
    }

    private func note(_ text: Text) -> some View {
        text.font(.footnote).foregroundStyle(Color.explanatory)
    }

    /// The primary address, which usually is the one with full details; otherwise whichever names a provider.
    private func describedVersion(_ addresses: PublicAddresses) -> PublicAddresses.Version? {
        if let primary = addresses.primary, addresses[primary] != nil { return primary }
        return PublicAddresses.Version.allCases.first { addresses[$0]?.provider != nil }
            ?? PublicAddresses.Version.allCases.first { addresses[$0] != nil }
    }

    /// The other address only gets a line of its own if it belongs to another provider.
    private func ownDetails(_ info: PublicIPInfo?, unless isDescribed: Bool, or provider: String?) -> String? {
        guard !isDescribed, let info, let own = info.provider, own != provider else { return nil }
        return Details(info).line
    }

    private struct Details {
        let provider: String?
        let asn: String?
        let place: String?

        init(_ info: PublicIPInfo) {
            provider = info.provider
            asn = info.asn.map { "AS" + String($0) }
            let country = info.countryCode.map { Locale.current.localizedString(forRegionCode: $0) ?? $0 }
            let parts = [info.city, country].compactMap { $0 }
            place = parts.isEmpty ? nil : parts.joined(separator: ", ")
        }

        var line: String {
            [provider, asn, place].compactMap { $0 }.joined(separator: " · ")
        }
    }

    private var buttonTitle: LocalizedStringKey {
        lookup.addresses == nil ? "Show Public IP Addresses" : "Refresh"
    }
}

private extension PublicAddresses.Version {
    var name: String { self == .v4 ? "IPv4" : "IPv6" }
}

private struct AddressRow: View {
    let version: PublicAddresses.Version
    let address: String?
    let details: String?
    let isPrimary: Bool
    // Not private: that would make the memberwise initializer private.
    @State var copied: String?

    var body: some View {
        HStack(spacing: Theme.Spacing.small) {
            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                Text(verbatim: version.name).font(.headline)
                if isPrimary {
                    Label {
                        Text("Used First")
                    } icon: {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(Theme.accent)
                    }
                    .labelStyle(CompactLabelStyle())
                    .font(.subheadline.weight(.semibold))
                }
                if let address {
                    // A long IPv6 address wraps instead of being cut off.
                    Text(verbatim: address)
                        .monospacedDigit()
                        .foregroundStyle(Color.explanatory)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                } else {
                    Text("Not available").foregroundStyle(Color.explanatory)
                }
                if let details, !details.isEmpty {
                    Text(verbatim: details).font(.footnote).foregroundStyle(Color.explanatory)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("publicIP.\(version.rawValue)")
            if let address {
                Button {
                    UIPasteboard.general.string = address
                    copied = address
                    AccessibilityNotification.Announcement(String(localized: "Copied")).post()
                } label: {
                    Image(systemName: copied == address ? "checkmark" : "doc.on.doc")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(version == .v4 ? Text("Copy IPv4 Address") : Text("Copy IPv6 Address"))
                .sensoryFeedback(.success, trigger: copied) { _, new in new != nil }
            }
        }
    }
}
