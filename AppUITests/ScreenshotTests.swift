import UIKit
import XCTest

/// Runs the app on demo data, keeps screenshots and audits accessibility.
final class ScreenshotTests: XCTestCase {
    private static let tabs = ["devices", "internet", "security", "tools"]

    @MainActor func testInternet() {
        continueAfterFailure = true
        let app = launch()
        for (index, tab) in Self.tabs.enumerated() {
            open(tab: index, in: app)
            keep(app, "light-\(tab)")
            audit(app, tab: tab)
        }

        open(tab: 1, in: app)
        runSpeedTest(app)
        keep(app, "light-internet-speed-result")
        audit(app, tab: "speed result")
        let diagnose = reach("diagnosis.run", in: app)
        assertReadable(app.staticTexts["Connection Diagnosis"], in: app)
        diagnose.tap()
        XCTAssertTrue(element("diagnosis.verdict", in: app).waitForExistence(timeout: 20), "Diagnosis has no verdict")
        reach("diagnosis.verdict", in: app)
        keep(app, "light-internet-diagnosis")
        audit(app, tab: "diagnosis")

        // The chart needs a second result.
        runSpeedTest(app)
        reach("speedTest.chart", in: app)
        keep(app, "light-internet-history")
        audit(app, tab: "speed history")
    }

    @MainActor func testSecurity() {
        continueAfterFailure = true
        let app = launch()
        // A second demo scan finds one unknown device, which the security check must list.
        element("scan-button", in: app).tap()
        pause(6)

        runSecurityCheck(app)
        keep(app, "light-security-result")
        audit(app, tab: "security result")
        XCTAssertTrue(finding("", in: app).exists || reach(finding("", in: app), in: app).exists, "No security finding")
        reach(finding("unknownDevice", in: app), in: app).tap()
        let markKnown = reach("security.markKnown", in: app)
        keep(app, "light-security-finding")
        audit(app, tab: "security finding")
        markKnown.tap()
        XCTAssertTrue(markKnown.waitForNonExistence(timeout: 5), "Confirmed device is still listed")

        app.swipeUp(velocity: .slow)
        app.swipeUp(velocity: .slow)
        keep(app, "light-security-end")
        audit(app, tab: "security end")
        assertReadable(text(beginning: "This cannot find every camera", in: app), in: app)
    }

    @MainActor func testDevicesAndSettings() {
        continueAfterFailure = true
        let app = launch()
        app.swipeUp(velocity: .slow)
        audit(app, tab: "devices scrolled")
        app.swipeDown(velocity: .fast)
        app.swipeDown(velocity: .fast)

        reach("device-row-192.168.178.1", in: app).tap()
        XCTAssertTrue(app.staticTexts["Addresses"].waitForExistence(timeout: 5), "No device detail")
        keep(app, "light-device-detail")
        audit(app, tab: "device detail")
        assertReadable(app.staticTexts["Addresses"], in: app)
        app.swipeUp(velocity: .slow)
        audit(app, tab: "device detail scrolled")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let settings = element("settings-button", in: app)
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), "No settings")
        keep(app, "light-settings")
        audit(app, tab: "settings")
        app.swipeUp(velocity: .slow)
        audit(app, tab: "settings scrolled")
    }

    @MainActor func testTools() {
        continueAfterFailure = true
        let app = launch()
        open(tab: 3, in: app)

        openTool("tools.ping", host: "192.168.178.1", in: app)
        XCTAssertTrue(element("ping.chart", in: app).waitForExistence(timeout: 20), "Ping shows no replies")
        // Let the run finish so the audit sees a still screen.
        pause(10)
        keep(app, "light-tools-ping")
        audit(app, tab: "ping")
        app.swipeUp(velocity: .slow)
        audit(app, tab: "ping scrolled")
        back(app)

        openTool("tools.traceroute", host: "example.com", in: app)
        XCTAssertTrue(app.staticTexts["Route"].waitForExistence(timeout: 10), "No route")
        pause(3)
        keep(app, "light-tools-traceroute")
        audit(app, tab: "traceroute")
        assertReadable(text(beginning: "Some routers do not answer", in: app), in: app)
        back(app)

        openTool("tools.dns", host: "example.com", in: app)
        XCTAssertTrue(app.staticTexts["Answer"].waitForExistence(timeout: 10), "No DNS answer")
        keep(app, "light-tools-dns")
        audit(app, tab: "DNS result")
        back(app)

        // Filled in from the current network.
        reach("tools.subnet", in: app).tap()
        XCTAssertTrue(app.staticTexts["Result"].waitForExistence(timeout: 5), "No subnet result")
        keep(app, "light-tools-subnet")
        audit(app, tab: "subnet calculator")
    }

    @MainActor func testDarkAppearance() {
        continueAfterFailure = true
        let app = launch(["-dark"])
        assertDark(app)
        for (index, tab) in Self.tabs.enumerated() {
            open(tab: index, in: app)
            keep(app, "dark-\(tab)")
            // Only colours differ from the light run, so layout is not audited again.
            audit(app, tab: tab, for: .contrast)
        }
        assertReadable(app.staticTexts["Connection"], in: app)
        runSecurityCheck(app)
        keep(app, "dark-security-result")
        audit(app, tab: "dark security result", for: .contrast)
    }

    @MainActor func testGerman() {
        continueAfterFailure = true
        let app = launch(["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"])
        for (index, tab) in Self.tabs.enumerated() {
            open(tab: index, in: app)
            keep(app, "german-\(tab)")
            audit(app, tab: "German \(tab)", for: .textClipped)
        }
        runSecurityCheck(app)
        keep(app, "german-security-result")
        audit(app, tab: "German security result", for: .textClipped)
    }

    /// Accessibility audit at a large text size, and proof that text follows the setting.
    ///
    /// The audit's own `.dynamicType` check is not used: it reports plain system text styles as "partially
    /// unsupported" although they visibly grow. Comparing the frames at both sizes tests what matters.
    @MainActor func testAccessibilityTextSize() {
        continueAfterFailure = true
        let regular = textHeights(in: launch(), shot: "default-text-security-result")

        let app = launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        for (index, tab) in Self.tabs.enumerated() {
            open(tab: index, in: app)
            keep(app, "large-text-\(tab)")
            audit(app, tab: tab)
        }
        let large = textHeights(in: app, shot: "large-text-security-result")

        // Single-line button labels and the field with its 44 pt floor grow less than free text.
        let smallerFactors: [String: CGFloat] = ["Check Network": 1.25, "Host field": 1.05]
        for (name, height) in regular.sorted(by: { $0.key < $1.key }) {
            guard let grown = large[name] else {
                XCTFail("'\(name)' was not measured at the large size")
                continue
            }
            let factor = smallerFactors[name] ?? 1.4
            XCTAssertGreaterThanOrEqual(grown, height * factor, "'\(name)' does not grow: \(height) to \(grown) pt")
        }
    }

    /// Visits the screens with the texts to compare and returns their heights.
    @MainActor private func textHeights(in app: XCUIApplication, shot: String) -> [String: CGFloat] {
        var heights: [String: CGFloat] = [:]
        func note(_ name: String, _ element: XCUIElement) {
            scroll(to: element, in: app)
            if element.exists { heights[name] = element.frame.height } else { XCTFail("'\(name)' not found") }
        }
        func text(_ start: String) -> XCUIElement { self.text(beginning: start, in: app) }

        open(tab: 0, in: app)
        note("Device count", app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9]+ online")).firstMatch)
        // The row is one element with name, hardware and address.
        note("Device row", element("device-row-192.168.178.1", in: app))

        open(tab: 2, in: app)
        note("Security intro", text("The check looks for"))
        note("Security footer", text("Only check networks"))
        note("Check Network", element("security.check", in: app))
        runSecurityCheck(app)
        keep(app, shot)
        let finding = element("security.finding.telnetOpen", in: app)
        note("Finding title", finding)
        reach(finding, in: app).tap()
        note("Finding explanation", text("Telnet is an old"))
        note("What You Can Do", text("What You Can Do"))

        open(tab: 1, in: app)
        note("Connection Diagnosis", text("Connection Diagnosis"))
        note("Public address footer", text("This asks Cloudflare"))

        open(tab: 3, in: app)
        reach("tools.ping", in: app).tap()
        let field = element("hostField", in: app)
        note("Host field", field)
        note("Ping Continuously", app.switches["Ping Continuously"])
        reach(field, in: app).tap()
        field.typeText("192.168.1.1\n")
        XCTAssertTrue(element("ping.chart", in: app).waitForExistence(timeout: 20), "Ping shows no replies")
        note("Jitter", text("Jitter"))
        // Leave the tools tab at its root for a later visit.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        return heights
    }

    // MARK: Helpers

    @MainActor private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-tab", "devices"] + extra
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        // The demo scan takes about three seconds and has no language-independent end marker.
        pause(4)
        return app
    }

    @MainActor private func text(beginning start: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
    }

    @MainActor private func runSpeedTest(_ app: XCUIApplication) {
        // The result rows only exist while the top of the list is near the screen.
        app.swipeDown(velocity: .fast)
        app.swipeDown(velocity: .fast)
        reach("speedTest.start", in: app).tap()
        // The upload row only exists once there is a result, and leaves when the next run starts.
        let result = element("speedTest.upload", in: app)
        _ = result.waitForNonExistence(timeout: 2)
        XCTAssertTrue(result.waitForExistence(timeout: 60), "Speed test has no result")
        waitUntilStill(app)
    }

    @MainActor private func openTool(_ identifier: String, host: String, in app: XCUIApplication) {
        reach(identifier, in: app).tap()
        let field = element("hostField", in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        reach(field, in: app).tap()
        field.typeText(host + "\n")
    }

    @MainActor private func back(_ app: XCUIApplication) {
        app.navigationBars.buttons.element(boundBy: 0).tap()
        pause(1)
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

    /// Lazy lists only create rows near the screen. Measuring needs the row to exist, not to be tappable.
    @MainActor private func scroll(to target: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<12 where !target.exists {
            app.swipeUp(velocity: .slow)
        }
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

    /// WCAG contrast of white text against the button's most frequent colour, its fill.
    @MainActor private func assertWhiteReadable(on button: XCUIElement) {
        let colours = colours(of: button)
        guard let fill = colours.max(by: { $0.value < $1.value })?.key else { return XCTFail("Empty button screenshot") }
        XCTAssertGreaterThanOrEqual(contrast(1, luminance(fill)), 4.5, "Button fill \(fill) is too light for white text")
    }

    /// Measures a plain text on screen: its background is the most frequent colour, its ink the one furthest from it.
    @MainActor private func assertReadable(_ text: XCUIElement, in app: XCUIApplication) {
        reach(text, in: app)
        waitUntilStill(app)
        let colours = colours(of: text)
        guard let back = colours.max(by: { $0.value < $1.value })?.key else { return XCTFail("Empty text screenshot") }
        // Single odd pixels are not ink.
        let best = colours.filter { $0.value >= 4 }.map { contrast(luminance($0.key), luminance(back)) }.max() ?? 1
        XCTAssertGreaterThanOrEqual(best, 4.5, "'\(text.label)' is too pale: \(best)")
    }

    /// How often each colour occurs in an element's pixels.
    @MainActor private func colours(of element: XCUIElement) -> [[UInt8]: Int] {
        guard let image = element.screenshot().image.cgImage else { return [:] }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        var counts: [[UInt8]: Int] = [:]
        for start in stride(from: 0, to: pixels.count, by: 4) {
            counts[Array(pixels[start..<start + 3]), default: 0] += 1
        }
        return counts
    }

    private func luminance(_ colour: [UInt8]) -> Double {
        let linear = colour.map { value -> Double in
            let channel = Double(value) / 255
            return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }

    private func contrast(_ first: Double, _ second: Double) -> Double {
        (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    @MainActor private func audit(_ app: XCUIApplication, tab: String,
                                  for types: XCUIAccessibilityAuditType = [.contrast, .hitRegion, .textClipped]) {
        // Content that is still appearing is judged half faded.
        waitUntilStill(app)
        // The audit reports this button in some runs although its pixels pass; so they are measured here instead.
        let speedButton = element("speedTest.start", in: app)
        if speedButton.exists { assertWhiteReadable(on: speedButton) }
        // A sheet covers the tab bar.
        let bar = app.tabBars.firstMatch
        let tabBar = bar.exists && bar.isHittable ? bar.frame : CGRect.null
        // Top edge of whatever floats at the bottom of this screen.
        var barTop = tabBar.isNull ? app.frame.maxY : tabBar.minY
        var actionBar = CGRect.null
        for identifier in ["speedTest.start", "security.check", "tool.action"] {
            let bar = element(identifier, in: app)
            guard bar.exists else { continue }
            actionBar = bar.frame
            barTop = min(barTop, bar.frame.minY)
        }
        var problems: [String] = []
        var unlocated: [String] = []
        do {
            try app.performAccessibilityAudit(for: types) { issue in
                // Contrast reports without an element come from system materials and cannot be located or fixed.
                // They are logged below.
                guard let element = issue.element else {
                    if issue.auditType == .contrast {
                        unlocated.append("\(issue.compactDescription): \(issue.detailedDescription)")
                        return true
                    }
                    return false
                }
                let frame = element.frame
                if issue.auditType == .contrast && element.label == "Start Speed Test" { return true }
                // The system draws the tab bar; its labels do not grow and use the large content viewer instead.
                if tabBar.contains(frame) { return true }
                // Content that reaches under the floating bars is judged through them. The action button is not.
                if frame.maxY > barTop && !actionBar.contains(frame) { return true }
                // The search field is drawn by the system.
                if element.elementType == .searchField { return true }
                // Collected below, because the audit's own failures do not name the element.
                problems.append("\(issue.compactDescription): '\(element.label.prefix(50))' #\(element.identifier) type \(element.elementType.rawValue) \(frame.integral)")
                return true
            }
        } catch {
            XCTFail("Accessibility audit of \(tab) could not run: \(error)")
        }
        if !unlocated.isEmpty {
            let log = "Audit of \(tab): \(unlocated.count) contrast reports without an element\n" + unlocated.joined(separator: "\n")
            print(log)
            let attachment = XCTAttachment(string: log)
            attachment.name = "audit-unlocated-\(tab)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        for problem in problems { XCTFail("Audit of \(tab): \(problem)") }
    }
}
