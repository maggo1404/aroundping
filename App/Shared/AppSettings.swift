import Foundation

/// UserDefaults keys shared between the settings screen and the code that acts on them.
enum AppSettings {
    static let onboardingDone = "onboardingDone"
    static let autoScanMinutes = "autoScanMinutes"
    static let notifyNewDevices = "notifyNewDevices"
    static let notifyPresence = "notifyPresence"
    static let backgroundRefresh = "backgroundRefresh"
    static let deviceSort = "deviceSort"

    static let defaultAutoScanMinutes = 5

    /// Demo mode gets a fresh suite, so UI tests never touch the user's settings.
    static func store(isDemo: Bool) -> UserDefaults {
        let suite = "info.aroundping.demo"
        let defaults = isDemo ? UserDefaults(suiteName: suite) ?? .standard : .standard
        if isDemo { defaults.removePersistentDomain(forName: suite) }
        defaults.register(defaults: [
            autoScanMinutes: defaultAutoScanMinutes,
            backgroundRefresh: true,
        ])
        return defaults
    }
}
