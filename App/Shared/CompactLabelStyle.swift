import SwiftUI

/// For labels placed freely inside a list row. The list's own label style reserves a wide icon column and
/// sizes the label by its title, which cuts off symbols taller than the line.
struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.tight) {
            configuration.icon.accessibilityHidden(true)
            configuration.title.fixedSize(horizontal: false, vertical: true)
        }
    }
}
