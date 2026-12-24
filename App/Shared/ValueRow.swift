import SwiftUI

struct ExplainedValue: View {
    let value: String

    var body: some View {
        Text(verbatim: value).foregroundStyle(Color.explanatory)
    }
}

extension LabeledContent where Label == Text, Content == ExplainedValue {
    /// A title with its value, in a grey that stays readable unlike the system's value colour.
    init(_ title: LocalizedStringKey, explained value: String) {
        self.init {
            ExplainedValue(value: value)
        } label: {
            Text(title)
        }
    }
}
