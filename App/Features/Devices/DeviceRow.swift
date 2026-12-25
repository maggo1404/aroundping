import AroundPingCore
import SwiftUI
import UIKit

struct DeviceRow: View {
    let device: Device
    let isNew: Bool
    var justCopied = false

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At accessibility sizes an icon column would leave the name too little width.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Theme.Spacing.tight))
            : AnyLayout(HStackLayout(spacing: Theme.Spacing.regular))
        return layout {
            Image(systemName: device.type.symbol)
                .font(.title3)
                .foregroundStyle(device.isOnline ? Theme.accent : Theme.offline)
                .frame(minWidth: typeSize.isAccessibilitySize ? nil : 32)
                .accessibilityLabel(Text(device.type.title))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Theme.Spacing.tight) {
                    Text(verbatim: device.displayName)
                        .font(.body.weight(.medium))
                    if device.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.footnote)
                            .foregroundStyle(Theme.favorite)
                            .accessibilityLabel("Favourite")
                    }
                }
                if device.observation.isSelf {
                    Text("This iPhone").font(.footnote).foregroundStyle(Color.explanatory)
                } else if !hardware.isEmpty {
                    Text(verbatim: hardware).font(.footnote).foregroundStyle(Color.explanatory)
                }
                HStack(spacing: Theme.Spacing.tight) {
                    Text(verbatim: device.ip.description)
                        .monospacedDigit()
                    if justCopied {
                        Image(systemName: "checkmark").accessibilityHidden(true)
                    }
                }
                .font(.footnote)
                .foregroundStyle(Color.explanatory)
                if typeSize.isAccessibilitySize { status }
            }
            if !typeSize.isAccessibilitySize {
                Spacer(minLength: Theme.Spacing.small)
                status
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var hardware: String {
        [device.identity.vendor, device.identity.model]
            .compactMap { $0 }
            .filter { !$0.isEmpty && $0 != device.displayName }
            .joined(separator: " · ")
    }

    @ViewBuilder
    private var status: some View {
        VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
            if isNew {
                TintedLabel(title: "New", symbol: "sparkle", tint: Theme.warning)
            }
            if !device.isOnline {
                Label("Offline", systemImage: "moon.zzz")
                    .foregroundStyle(Color.explanatory)
            } else if let latency = device.observation.latency {
                Text(verbatim: Format.latency(latency))
                    .foregroundStyle(Color.explanatory)
                    .monospacedDigit()
            }
        }
        .labelStyle(CompactLabelStyle())
        .font(.footnote)
    }
}

/// A navigable device with its swipe and context actions.
struct DeviceListRow: View {
    let device: Device
    @Environment(AppModel.self) private var model
    @State private var confirmsDelete = false
    @State private var copies = 0
    @State private var justCopied = false

    var body: some View {
        NavigationLink(value: DeviceRoute.device(device.id)) {
            DeviceRow(device: device, isNew: model.isNew(device), justCopied: justCopied)
        }
        .accessibilityIdentifier("device-row-\(device.ip.description)")
        .swipeActions(edge: .leading) {
            if model.isNew(device) { knownButton }
            favoriteButton.tint(Theme.favorite)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            // No destructive role: the row must stay until the deletion is confirmed.
            Button("Delete", systemImage: "trash") { confirmsDelete = true }
                .tint(Theme.danger)
        }
        .contextMenu {
            if model.isNew(device) { knownButton }
            favoriteButton
            Button("Copy IP Address", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = device.ip.description
                copies += 1
                AccessibilityNotification.Announcement(String(localized: "Copied")).post()
            }
            Button("Delete", systemImage: "trash", role: .destructive) { confirmsDelete = true }
        }
        .sensoryFeedback(.success, trigger: copies)
        .task(id: copies) {
            guard copies > 0 else { return }
            justCopied = true
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { justCopied = false }
        }
        .confirmationDialog("Delete This Device?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task { await model.delete(device) }
            }
        } message: {
            Text("Your name and notes for it are removed. It appears again when a scan finds it.")
        }
    }

    private var knownButton: some View {
        Button("Mark as Known", systemImage: "checkmark.circle") {
            update { $0.isKnown = true }
        }
        .tint(Theme.prominentFill)
    }

    private var favoriteButton: some View {
        Button {
            update { $0.isFavorite.toggle() }
        } label: {
            if device.isFavorite {
                Label("Remove Favourite", systemImage: "star.slash")
            } else {
                Label("Add to Favourites", systemImage: "star")
            }
        }
    }

    private func update(_ change: (inout Device) -> Void) {
        var copy = device
        change(&copy)
        Task { await model.save(copy) }
    }
}
