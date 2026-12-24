import SwiftUI

/// Explains the local network permission before the system asks for it.
struct OnboardingView: View {
    let onContinue: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Spacing.wide) {
                VStack(alignment: .leading, spacing: Theme.Spacing.small) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.largeTitle)
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                    Text("Welcome to AroundPing")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                }
                point("magnifyingglass", "See Your Network",
                      "AroundPing lists the devices on your Wi-Fi and checks connections.")
                point("lock.open", "Local Network Access",
                      "iOS will ask you next. Without this access, no device can be found.")
                point("iphone", "Your Data Stays Here",
                      "The device list is stored only on this iPhone. Internet tests contact outside servers when you use them.")
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(Theme.Spacing.wide)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            Button(action: onContinue) {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(Theme.prominentFill)
            .controlSize(.large)
            .frame(maxWidth: 560)
            .padding(.horizontal, Theme.Spacing.wide)
            .padding(.bottom, Theme.Spacing.small)
        }
    }

    private func point(_ symbol: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.regular) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(Theme.accent)
                .frame(minWidth: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Theme.Spacing.tight) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(Color.explanatory)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
