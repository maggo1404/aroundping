import SwiftUI

/// Status colour stays on the symbol: orange, green and red text is too faint on light backgrounds.
struct TintedLabel: View {
    let title: LocalizedStringKey
    let symbol: String
    let tint: Color

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol).foregroundStyle(tint)
        }
    }
}
