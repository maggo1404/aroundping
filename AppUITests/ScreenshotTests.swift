import XCTest

final class ScreenshotTests: XCTestCase {
    @MainActor func testLaunch() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20))
    }
}
