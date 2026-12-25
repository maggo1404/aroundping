import AroundPingCore
import AroundPingNet
import SwiftUI
import UserNotifications

@main
struct AroundPingApp: App {
    private let options: LaunchOptions
    @State private var model: AppModel

    init() {
        UNUserNotificationCenter.current().delegate = NotificationPresenter.shared
        let options = LaunchOptions()
        let directory = options.isDemo
            ? URL.temporaryDirectory.appending(path: "demo-\(UUID().uuidString)", directoryHint: .isDirectory)
            : URL.applicationSupportDirectory.appending(path: "AroundPing", directoryHint: .isDirectory)
        // A failure surfaces later as a storage error when the first write fails.
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let model = AppModel(services: options.isDemo ? .demo : .live, store: DataStore(directory: directory),
                             defaults: AppSettings.store(isDemo: options.isDemo), isDemo: options.isDemo)
        model.selectedTab = options.tab
        self.options = options
        _model = State(initialValue: model)
    }

    var body: some Scene {
        WindowGroup {
            RootView(options: options)
                .environment(model)
                .defaultAppStorage(model.defaults)
                // UI tests: the simulator ignores XCUIDevice.appearance, so demo runs can force dark.
                .preferredColorScheme(options.isDemo && ProcessInfo.processInfo.arguments.contains("-dark") ? .dark : nil)
        }
        .backgroundTask(.appRefresh(BackgroundRefresh.identifier)) { [model = self.model] in
            await model.backgroundRefresh()
        }
    }
}
