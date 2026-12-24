import Foundation

/// Launch arguments used by UI tests and screenshots.
struct LaunchOptions {
    let isDemo: Bool
    let showsOnboarding: Bool
    let tab: AppTab

    init(arguments: [String] = ProcessInfo.processInfo.arguments) {
        isDemo = arguments.contains("-demo")
        showsOnboarding = arguments.contains("-onboarding")
        var tab = AppTab.devices
        if let flag = arguments.firstIndex(of: "-tab"), arguments.indices.contains(flag + 1) {
            switch arguments[flag + 1] {
            case "internet": tab = .internet
            case "security": tab = .security
            case "tools": tab = .tools
            default: break
            }
        }
        self.tab = tab
    }
}
