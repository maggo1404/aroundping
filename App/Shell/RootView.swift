import SwiftUI

struct RootView: View {
    private let isDemo: Bool
    @State private var needsOnboarding: Bool

    init(options: LaunchOptions) {
        isDemo = options.isDemo
        _needsOnboarding = State(initialValue: options.isDemo
            ? options.showsOnboarding
            : !UserDefaults.standard.bool(forKey: AppSettings.onboardingDone))
    }

    var body: some View {
        if needsOnboarding {
            OnboardingView {
                if !isDemo { UserDefaults.standard.set(true, forKey: AppSettings.onboardingDone) }
                needsOnboarding = false
            }
        } else {
            MainTabView()
        }
    }
}

struct MainTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var model = model
        let newDevices = model.devices.count(where: { model.isNew($0) })
        TabView(selection: $model.selectedTab) {
            Tab("Devices", systemImage: "dot.radiowaves.left.and.right", value: AppTab.devices) {
                DevicesView()
            }
            .badge(newDevices)
            Tab("Internet", systemImage: "globe", value: AppTab.internet) {
                InternetView()
            }
            Tab("Security", systemImage: "checkmark.shield", value: AppTab.security) {
                SecurityView()
            }
            Tab("Tools", systemImage: "wrench.and.screwdriver", value: AppTab.tools) {
                ToolsView()
            }
        }
        // Scanning starts only here, after the local network explanation was read.
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active:
                model.activate()
            case .background:
                model.deactivate()
                model.scheduleBackgroundRefresh()
            default:
                break
            }
        }
        .storageAlert(inSheet: false)
    }
}
