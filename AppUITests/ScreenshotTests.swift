import UIKit
import XCTest

/// Runs the app on demo data, keeps screenshots and audits accessibility.
final class ScreenshotTests: XCTestCase {
    private static let tabs = ["devices", "internet", "security", "tools"]

    @MainActor func testLightFlowsAndAccessibility() {
        continueAfterFailure = true
        let app = launch()
        for (index, tab) in Self.tabs.enumerated() {
            open(tab: index, in: app)
            keep(app, "light-\(tab)")
            audit(app, tab: tab)
        }

        // A second demo scan finds one unknown device, which the security check must list.
        open(tab: 0, in: app)
        element("scan-button", in: app).tap()
        pause(6)

        open(tab: 1, in: app)
        reach("speedTest.start", in: app).tap()
        XCTAssertTrue(element("speedTest.download", in: app).waitForExistence(timeout: 60), "Speed test has no result")
        waitUntilStill(app)
        keep(app, "light-internet-speed-result")
        audit(app, tab: "speed result")
        reach("diagnosis.run", in: app).tap()
        XCTAssertTrue(element("diagnosis.verdict", in: app).waitForExistence(timeout: 20), "Diagnosis has no verdict")
        keep(app, "light-internet-diagnosis")

        runSecurityCheck(app)
        keep(app, "light-security-result")
        XCTAssertTrue(finding("", in: app).exists || reach(finding("", in: app), in: app).exists, "No security finding")
        reach(finding("unknownDevice", in: app), in: app).tap()
        let markKnown = reach("security.markKnown", in: app)
        keep(app, "light-security-finding")
        audit(app, tab: "security finding")
        markKnown.tap()
        XCTAssertTrue(markKnown.waitForNonExistence(timeout: 5), "Confirmed device is still listed")

        open(tab: 3, in: app)
        reach("tools.ping", in: app).tap()
        let field = element("hostField", in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        reach(field, in: app).tap()
        field.typeText("192.168.1.1\n")
        XCTAssertTrue(element("ping.chart", in: app).waitForExistence(timeout: 20), "Ping shows no replies")
        // Let the run finish so the audit sees a still screen.
        pause(10)
        keep(app, "light-tools-ping")
        audit(app, tab: "ping")
    }

    @MainActor func testDarkAppearance() {
        continueAfterFailure = true
        let app = launch(["-dark"])
        assertDark(app)
        for (index, tab) in Self.tabs.enumerated() {
            open(tab: index, in: app)
            keep(app, "dark-\(tab)")
            audit(app, tab: tab)
        }
        runSecurityCheck(app)
        keep(app, "dark-security-result")
    }

    @MainActor func testGerman() {
        continueAfterFailure = true
        let app = launch(["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"])
        for (index, tab) in Self.tabs.enumerated() {
            open(tab: index, in: app)
            keep(app, "german-\(tab)")
        }
        runSecurityCheck(app)
        keep(app, "german-security-result")
    }

    @MainActor func testAccessibilityTextSize() {
        continueAfterFailure = true
        let app = launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        for (index, tab) in Self.tabs.enumerated() {
            open(tab: index, in: app)
            keep(app, "large-text-\(tab)")
            audit(app, tab: tab)
        }
        runSecurityCheck(app)
        keep(app, "large-text-security-result")
    }

    // MARK: Helpers

    @MainActor private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-tab", "devices"] + extra
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        // The demo scan takes about three seconds and has no language-independent end marker.
        pause(6)
        return app
    }

    @MainActor private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor private func finding(_ kind: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "security.finding." + kind)).firstMatch
    }

    @MainActor @discardableResult
    private func reach(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        reach(element(identifier, in: app), in: app)
    }

    /// Lists create rows lazily, and the floating action bar and tab bar can cover what is already there.
    @MainActor @discardableResult
    private func reach(_ target: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        // Down the list first, then back up in case the target was already passed.
        for attempt in 0..<24 {
            if target.exists && target.isHittable && isClear(target, in: app) { break }
            if attempt < 12 {
                app.swipeUp(velocity: .slow)
            } else {
                app.swipeDown(velocity: .slow)
            }
        }
        XCTAssertTrue(target.exists && target.isHittable, "Cannot reach \(target)")
        return target
    }

    @MainActor private func isClear(_ target: XCUIElement, in app: XCUIApplication) -> Bool {
        var limit = app.tabBars.firstMatch.exists ? app.tabBars.firstMatch.frame.minY : app.frame.maxY
        for identifier in ["speedTest.start", "security.check", "tool.action"] {
            let bar = element(identifier, in: app)
            if bar.exists {
                if bar.frame.intersects(target.frame) && target.identifier == identifier { return true }
                limit = min(limit, bar.frame.minY)
            }
        }
        return target.frame.maxY <= limit
    }

    /// Tabs are addressed by position because their titles are localised.
    @MainActor private func open(tab index: Int, in app: XCUIApplication) {
        let button = app.tabBars.buttons.element(boundBy: index)
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        pause(1)
    }

    @MainActor private func runSecurityCheck(_ app: XCUIApplication) {
        open(tab: 2, in: app)
        let button = element("security.check", in: app)
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 30), .completed, "Check stays disabled after the demo scan")
        button.tap()
        XCTAssertTrue(element("security.result", in: app).waitForExistence(timeout: 90), "Security check has no result")
    }

    @MainActor private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    /// Animated numbers must have settled before a screenshot is judged.
    @MainActor private func waitUntilStill(_ app: XCUIApplication) {
        var last = app.screenshot().pngRepresentation
        for _ in 0..<10 {
            pause(0.5)
            let next = app.screenshot().pngRepresentation
            if next == last { return }
            last = next
        }
    }

    /// Averages the whole screen into one pixel: dark appearance is far below mid grey.
    @MainActor private func assertDark(_ app: XCUIApplication) {
        guard let image = app.screenshot().image.cgImage else { return XCTFail("No screenshot") }
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.interpolationQuality = .high
            context?.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        let brightness = (Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])) / 3
        XCTAssertLessThan(brightness, 90, "The app is not in dark appearance")
        XCTAssertGreaterThan(pixel[3], 0, "The screenshot could not be sampled")
    }

    @MainActor private func keep(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Section headers of the English audit runs. The system draws them in its own secondary colour.
    private static let sectionHeaders: Set<String> = [
        "Online", "Offline", "Connection", "Network", "Connection Diagnosis", "Public Address", "History", "Latency",
        "Statistics", "Replies", "High Risk", "Medium Risk", "Low Risk", "For Your Information", "Router", "Cameras",
    ]

    @MainActor private func audit(_ app: XCUIApplication, tab: String) {
        let tabBar = app.tabBars.firstMatch.frame
        // Top edge of whatever floats at the bottom of this screen.
        var barTop = tabBar.minY
        var actionBar = CGRect.null
        for identifier in ["speedTest.start", "security.check", "tool.action"] {
            let bar = element(identifier, in: app)
            guard bar.exists else { continue }
            actionBar = bar.frame
            barTop = min(barTop, bar.frame.minY)
        }
        var problems: [String] = []
        do {
            try app.performAccessibilityAudit(for: [.contrast, .hitRegion, .textClipped, .dynamicType]) { issue in
                // Contrast reports without an element come from system materials and cannot be located or fixed.
                guard let element = issue.element else { return issue.auditType == .contrast }
                let frame = element.frame
                // The system draws the tab bar; its labels do not grow and use the large content viewer instead.
                if tabBar.contains(frame) { return true }
                // Content that reaches under the floating bars is judged through them. The action button is not.
                if frame.maxY > barTop && !actionBar.contains(frame) { return true }
                // The search field and the section headers are drawn by the system.
                if element.elementType == .searchField { return true }
                if issue.auditType == .contrast && element.elementType == .staticText
                    && Self.sectionHeaders.contains(element.label) { return true }
                // Collected below, because the audit's own failures do not name the element.
                problems.append("\(issue.compactDescription): '\(element.label.prefix(50))' #\(element.identifier) type \(element.elementType.rawValue) \(frame.integral)")
                return true
            }
        } catch {
            XCTFail("Accessibility audit of \(tab) could not run: \(error)")
        }
        for problem in problems { XCTFail("Audit of \(tab): \(problem)") }
    }
}
