import AroundPingCore
import Foundation

/// UserDefaults keys shared between the settings screen and the code that acts on them.
enum AppSettings {
    static let onboardingDone = "onboardingDone"
    static let autoScanMinutes = "autoScanMinutes"
    static let notifyNewDevices = "notifyNewDevices"
    static let notifyPresence = "notifyPresence"
    static let backgroundRefresh = "backgroundRefresh"
    static let deviceSort = "deviceSort"
    static let scanPorts = "scanPorts"
    static let customPortRange = "customPortRange"
    static let remoteRange = "remoteRange"
    static let remoteDNSServer = "remoteDNSServer"

    static let defaultAutoScanMinutes = 5
    static let defaultCustomPortRange = "1-1024"
    static let defaultScanPorts = PortCatalog.text(for: PortCatalog.quick)

    /// The user's port list as stored. An empty string is an empty list; anything unusable means the default.
    static func ports(fromStored text: String) -> [UInt16] {
        if text.isEmpty { return [] }
        guard let ports = PortCatalog.parse(text), ports.count <= PortCatalog.maximumScanPorts else {
            return PortCatalog.quick
        }
        return ports
    }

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
