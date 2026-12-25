import AroundPingCore
import SwiftUI

/// Third-party notices that have to ship with the app.
struct LicencesView: View {
    var body: some View {
        ScrollView {
            // Legal text stays in its original language.
            Text(verbatim: DataNotice.vendorData)
                .font(.footnote)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Theme.Spacing.regular)
        }
        .navigationTitle("Licences")
        .navigationBarTitleDisplayMode(.inline)
    }
}
