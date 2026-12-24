import SwiftUI

/// Colours with a fixed meaning. Always pair them with a symbol or text, never colour alone.
enum Theme {
    static let accent = Color.accentColor
    static let online = Color.green
    static let offline = Color.secondary
    static let warning = Color.orange
    static let danger = Color.red

    enum Spacing {
        static let tight: CGFloat = 4
        static let small: CGFloat = 8
        static let regular: CGFloat = 16
        static let wide: CGFloat = 24
    }

    static let cardRadius: CGFloat = 20
}

/// Grouped content surface. Content is never glass; Liquid Glass stays on bars and floating controls.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.small) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Spacing.regular)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: Theme.cardRadius))
    }
}

/// One measured value with its caption, read as a single VoiceOver element.
struct Metric: View {
    let caption: LocalizedStringKey
    let value: String
    var tint: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
            Text(caption).font(.footnote).foregroundStyle(.secondary)
            Text(verbatim: value).font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(tint)
        }
        .accessibilityElement(children: .combine)
    }
}
