import AroundPingCore
import SwiftUI

extension SavedRemoteScan {
    /// The user's name, or else the range.
    var title: String { name ?? subnet.description }

    var updatedText: String { updated.formatted(date: .abbreviated, time: .shortened) }
}

/// The saved remote scans, with opening, renaming and deleting.
struct SavedScanList: View {
    let scans: [SavedRemoteScan]
    let open: @MainActor (SavedRemoteScan) -> Void
    let rename: @MainActor (SavedRemoteScan) -> Void
    let delete: @MainActor (SavedRemoteScan) -> Void

    var body: some View {
        Section {
            ForEach(scans) { scan in
                Button { open(scan) } label: { row(scan) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("saved.row.\(scan.subnet.description)")
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        // No destructive role: the row must stay until the deletion is confirmed.
                        Button("Delete", systemImage: "trash") { delete(scan) }
                            .tint(Theme.danger)
                        Button("Rename", systemImage: "pencil") { rename(scan) }
                            .tint(Theme.prominentFill)
                    }
                    .contextMenu {
                        Button("Rename", systemImage: "pencil") { rename(scan) }
                        Button("Delete", systemImage: "trash", role: .destructive) { delete(scan) }
                    }
            }
        } header: {
            Text("Saved Scans").readableHeader()
        }
    }

    private func row(_ scan: SavedRemoteScan) -> some View {
        HStack(spacing: Theme.Spacing.small) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: scan.title).font(.body.weight(.medium))
                Group {
                    if scan.name != nil {
                        Text(verbatim: scan.subnet.description).monospacedDigit()
                    }
                    Text("Last updated \(scan.updatedText)")
                    Text("Devices: \(scan.devices.count)")
                }
                .font(.footnote)
                .foregroundStyle(Color.explanatory)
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
}
