import BackgroundTasks
import Foundation

enum BackgroundRefresh {
    static let identifier = "aroundping.refresh"

    /// Asks iOS for a later wake-up. The system alone decides whether and when it happens.
    static func schedule(enabled: Bool) {
        guard enabled else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        // Fails in the simulator and when the user turned background refresh off; nothing to do then.
        try? BGTaskScheduler.shared.submit(request)
    }
}
