import AroundPingCore
import SwiftUI
import UIKit

/// One cancellable network operation and its outcome.
@Observable final class ToolRun {
    private(set) var isRunning = false
    private(set) var error: NetworkToolError?
    private var task: Task<Void, Never>?

    func start(_ work: @escaping @MainActor () async throws -> Void) {
        stop()
        error = nil
        isRunning = true
        task = Task {
            do {
                try await work()
            } catch {
                if !Task.isCancelled { self.error = error as? NetworkToolError ?? .system(code: 0) }
            }
            // A cancelled run must not touch the state of the run that replaced it.
            if !Task.isCancelled { self.isRunning = false }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        isRunning = false
    }
}

extension Color {
    /// The system's secondary grey reaches only about 3.4:1 on grouped backgrounds; this is for text people must read.
    static var explanatory: Color { .primary.opacity(0.7) }
}

/// Wrapped text keeps its own column; at accessibility sizes the icon moves above it to give the text the full width.
struct AlignedLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        AlignedLabel(configuration: configuration)
    }

    private struct AlignedLabel: View {
        @Environment(\.dynamicTypeSize) var typeSize
        let configuration: LabelStyleConfiguration

        var body: some View {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                    configuration.icon
                    configuration.title
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.small) {
                    configuration.icon.frame(minWidth: 28)
                    configuration.title
                }
            }
        }
    }
}

struct ErrorRow: View {
    let error: NetworkToolError

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
            Label {
                Text(error.title).font(.headline)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            }
            Text(error.advice).foregroundStyle(Color.explanatory)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("tool.error")
    }
}

struct ErrorSection: View {
    let error: NetworkToolError?

    var body: some View {
        if let error {
            Section { ErrorRow(error: error) }
        }
    }
}

/// A text field whose purpose stays visible after something was typed.
struct FieldRow<Field: View>: View {
    let label: LocalizedStringKey
    @ViewBuilder var field: Field

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
            Text(label).font(.footnote).foregroundStyle(Color.explanatory).accessibilityHidden(true)
            field.accessibilityLabel(label)
        }
    }
}

/// Address entry with a shortcut to the devices found by the scanner.
struct HostField: View {
    @Environment(AppModel.self) var model
    @Binding var host: String
    var label: LocalizedStringKey = "Host"
    var prompt: LocalizedStringKey = "Host name or IP address"
    var onSubmit: @MainActor () -> Void = {}

    var body: some View {
        HStack(spacing: Theme.Spacing.small) {
            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                Text(label).font(.footnote).foregroundStyle(Color.explanatory).accessibilityHidden(true)
                TextField(prompt, text: $host)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit { onSubmit() }
                    .frame(minHeight: 44)
                    .accessibilityLabel(label)
                    .accessibilityIdentifier("hostField")
            }
            if !host.isEmpty {
                Button {
                    host = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Clear Text")
            }
            if !model.devices.isEmpty {
                Menu {
                    ForEach(model.devices) { device in
                        Button {
                            host = device.ip.description
                        } label: {
                            Text(verbatim: device.displayName)
                            Text(verbatim: device.ip.description)
                        }
                    }
                } label: {
                    Image(systemName: "list.bullet")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Choose a Known Device")
            }
        }
    }
}

/// The one prominent action of a screen, floating within thumb reach.
struct PrimaryActionBar: View {
    let title: LocalizedStringResource
    let symbol: String
    var isRunning = false
    var isDisabled = false
    let identifier: String
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                Text(isRunning ? LocalizedStringResource("Stop") : title)
            } icon: {
                Image(systemName: isRunning ? "stop.fill" : symbol)
            }
            // A second line would let the floating button cover even more of the content.
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .tint(Theme.prominentFill)
        .controlSize(.large)
        .disabled(isDisabled && !isRunning)
        .padding(.horizontal, Theme.Spacing.regular)
        .padding(.bottom, Theme.Spacing.small)
        .accessibilityIdentifier(identifier)
    }
}

struct CopyButton: View {
    let title: LocalizedStringKey
    let text: String
    // Not private: that would make the memberwise initializer private.
    @State var copied: String?

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copied = text
        } label: {
            Label(copied == text ? "Copied" : title, systemImage: copied == text ? "checkmark" : "doc.on.doc")
        }
        .sensoryFeedback(.success, trigger: copied) { _, new in new != nil }
    }
}

struct ResultActions: ToolbarContent {
    let text: String

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            CopyButton(title: "Copy Results", text: text)
            ShareLink(item: text)
        }
    }
}
