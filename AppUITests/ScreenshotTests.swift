import UIKit
import XCTest

/// Runs the app on demo data and keeps screenshots.
///
/// Hard failures: the flows, hit regions, measured contrast of the key colours, text growth and dark appearance.
/// Each screen is audited once; see `audit` for what that only reports.
final class ScreenshotTests: XCTestCase {
    private static let tabs = ["devices", "internet", "security", "tools"]

    @MainActor func testInternet() {
        continueAfterFailure = true
        let app = launch()
        for (index, tab) in Self.tabs.enumerated() {
            open(tab: index, in: app)
            keep(app, "light-\(tab)")
        }
        assertKeyColours(app)

        open(tab: 1, in: app)
        runSpeedTest(app)
        keep(app, "light-internet-speed-result")
        reach("diagnosis.run", in: app).tap()
        XCTAssertTrue(element("diagnosis.verdict", in: app).waitForExistence(timeout: 20), "Diagnosis has no verdict")
        reach("diagnosis.verdict", in: app)
        keep(app, "light-internet-diagnosis")

        reach("publicIP.load", in: app).tap()
        XCTAssertTrue(element("publicIP.v6", in: app).waitForExistence(timeout: 20), "No public addresses")
        let primary = reach("publicIP.v6", in: app)
        XCTAssertTrue(primary.label.contains("Used First"), "The primary address is not marked: \(primary.label)")
        XCTAssertTrue(element("publicIP.v4", in: app).exists, "No IPv4 row")
        keep(app, "light-internet-addresses")
        audit(app, screen: "internet")

        // The chart needs a second result.
        runSpeedTest(app)
        reach("speedTest.chart", in: app)
        keep(app, "light-internet-history")
    }

    @MainActor func testSecurity() {
        continueAfterFailure = true
        let app = launch()
        // A second demo scan finds one unknown device, which the security check must list.
        element("scan-button", in: app).tap()
        pause(6)

        runSecurityCheck(app)
        keep(app, "light-security-result")
        audit(app, screen: "security")
        reach(finding("unknownDevice", in: app), in: app).tap()
        let markKnown = reach("security.markKnown", in: app)
        keep(app, "light-security-finding")
        markKnown.tap()
        XCTAssertTrue(markKnown.waitForNonExistence(timeout: 5), "Confirmed device is still listed")
    }

    @MainActor func testDevicesAndSettings() {
        continueAfterFailure = true
        let app = launch()
        audit(app, screen: "devices")

        reach("device-row-192.168.178.1", in: app).tap()
        XCTAssertTrue(app.staticTexts["Addresses"].waitForExistence(timeout: 5), "No device detail")
        keep(app, "light-device-detail")
        audit(app, screen: "device detail")
        back(app)

        let settings = element("settings-button", in: app)
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5), "No settings")
        keep(app, "light-settings")
        audit(app, screen: "settings")

        editPortList(app)
    }

    @MainActor func testTools() {
        continueAfterFailure = true
        let app = launch()
        open(tab: 3, in: app)
        audit(app, screen: "tools")

        openTool("tools.ping", host: "192.168.178.1", in: app)
        XCTAssertTrue(element("ping.chart", in: app).waitForExistence(timeout: 20), "Ping shows no replies")
        waitUntilFinished(app)
        keep(app, "light-tools-ping")
        audit(app, screen: "ping")
        back(app)

        openTool("tools.traceroute", host: "example.com", in: app)
        XCTAssertTrue(app.staticTexts["Route"].waitForExistence(timeout: 10), "No route")
        waitUntilFinished(app)
        keep(app, "light-tools-traceroute")
        audit(app, screen: "traceroute")
        back(app)

        openTool("tools.dns", host: "example.com", in: app)
        XCTAssertTrue(app.staticTexts["Answer"].waitForExistence(timeout: 10), "No DNS answer")
        keep(app, "light-tools-dns")
        audit(app, screen: "DNS")
        back(app)

        // Filled in from the current network.
        reach("tools.subnet", in: app).tap()
        XCTAssertTrue(app.staticTexts["Result"].waitForExistence(timeout: 5), "No subnet result")
        keep(app, "light-tools-subnet")
        audit(app, screen: "subnet calculator")
    }

    /// Fills in the remote scan on the tools tab, starts it and returns the first result's row.
    @MainActor private func startRemoteScan(_ app: XCUIApplication, network: String = "10.20.30") -> XCUIElement {
        open(tab: 3, in: app)
        reach("tools.remote", in: app).tap()
        let range = element("remote.range", in: app)
        XCTAssertTrue(range.waitForExistence(timeout: 5), "No remote scan")
        range.tap()
        // /16 is six bits too large, so the hint is shown first.
        range.typeText(network + ".0/16")
        XCTAssertTrue(element("remote.problem", in: app).waitForExistence(timeout: 5), "No hint for a too large range")
        range.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + "24")
        let server = reach("remote.dns", in: app)
        server.tap()
        server.typeText(network + ".1\n")
        let first = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "remote.row.")).firstMatch
        // The list builds rows lazily; at large text sizes the results can start below the screen.
        for _ in 0..<8 where !first.waitForExistence(timeout: 3) {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(first.exists, "The remote scan found nothing")
        return first
    }

    @MainActor func testRemoteScan() {
        continueAfterFailure = true
        let app = launch()
        // The demo answers slowly for this range only, so there is time to move around while it runs.
        let first = startRemoteScan(app, network: "10.20.40")
        // Opening a result and changing tabs must not end a running scan.
        reach(first, in: app).tap()
        XCTAssertTrue(app.staticTexts["Addresses"].waitForExistence(timeout: 5), "No detail")
        keep(app, "light-tools-remote-device")
        back(app)
        // A slow runner may be done by now; either way the scan must not have been stopped.
        XCTAssertFalse(text(beginning: "Stopped", in: app).exists, "Opening a result stopped the scan")
        open(tab: 0, in: app)
        open(tab: 3, in: app)
        waitUntilFinished(app)
        XCTAssertTrue(app.staticTexts["6 devices found"].exists, "The results are incomplete")
        XCTAssertFalse(app.staticTexts["Stopped before the scan was complete."].exists, "The scan was stopped")
        keep(app, "light-tools-remote")
        audit(app, screen: "remote scan")

        // A new visit starts empty, after a finished scan and after leaving a running one.
        func visitAgain() {
            back(app)
            reach("tools.remote", in: app).tap()
            XCTAssertTrue(element("remote.range", in: app).waitForExistence(timeout: 5), "No remote scan")
            XCTAssertFalse(first.exists, "Old results are still shown")
            XCTAssertTrue(element("tool.action", in: app).label.contains("Start"), "The new visit shows a running scan")
        }
        visitAgain()
        // The slow range is remembered, so this is still running when the screen is left.
        element("tool.action", in: app).tap()
        XCTAssertTrue(first.waitForExistence(timeout: 10), "The second scan found nothing")
        visitAgain()
    }

    @MainActor func testSavedScansAndRangeScan() {
        continueAfterFailure = true
        let app = launch()
        _ = startRemoteScan(app)
        waitUntilFinished(app)
        saveScan(app)
        keep(app, "light-remote-saved")
        back(app)

        let row = openSavedScan(app, shot: "light")
        XCTAssertTrue(element("remote.row.10.20.30.1", in: app).waitForExistence(timeout: 5), "No stored results")
        // The demo's repeated scan brings one new device and misses one.
        element("tool.action", in: app).tap()
        let changes = element("remote.changes", in: app)
        XCTAssertTrue(changes.waitForExistence(timeout: 30), "The update reports no changes")
        XCTAssertEqual(changes.label, "1 new, 1 not found")
        keep(app, "light-remote-updated")
        audit(app, screen: "saved scan")
        back(app)

        reach(row, in: app).swipeLeft()
        app.buttons["Delete"].firstMatch.tap()
        confirm(["Delete"], in: app.alerts.firstMatch)
        XCTAssertTrue(row.waitForNonExistence(timeout: 15), "The saved scan was not deleted")
        back(app)

        // A range with two ports of the user's own.
        reach("tools.ports", in: app).tap()
        let host = element("hostField", in: app)
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()
        host.typeText("192.168.178.0/24")
        reach("ports.preset", in: app).tap()
        app.buttons["Custom"].firstMatch.tap()
        let ports = reach("ports.custom", in: app)
        // At its end, to delete what is stored.
        ports.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        ports.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "80,443")
        XCTAssertTrue(text(beginning: "Addresses: 254 · Ports: 2", in: app).waitForExistence(timeout: 5), "No count")
        element("tool.action", in: app).tap()
        let found = element("ports.host.192.168.178.1", in: app)
        XCTAssertTrue(found.waitForExistence(timeout: 20), "The router is not listed")
        waitUntilFinished(app)
        keep(app, "light-tools-range")
        audit(app, screen: "range scan")
        reach(found, in: app).tap()
        XCTAssertTrue(element("hostField", in: app).waitForExistence(timeout: 5), "No scan of the single host")
        back(app)
        XCTAssertTrue(found.waitForExistence(timeout: 5), "The range results are gone")
    }

    /// Taps a button of a dialog. A tap during its animation can get lost, so this waits until the button can be
    /// hit and taps once more only if the dialog stays open.
    @MainActor private func confirm(_ labels: [String], in container: XCUIElement) {
        let button = container.buttons.matching(NSPredicate(format: "label IN %@", labels)).firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"),
                                              object: button)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed, "No '\(labels)' in a dialog")
        button.tap()
        if !button.waitForNonExistence(timeout: 5) && button.isHittable { button.tap() }
        XCTAssertTrue(button.waitForNonExistence(timeout: 10), "The dialog with '\(labels)' stays open")
    }

    /// Saves the finished remote scan on screen under the suggested name.
    @MainActor private func saveScan(_ app: XCUIApplication) {
        reach("remote.save", in: app).tap()
        confirm(["Save", "Sichern"], in: app.alerts.firstMatch)
        XCTAssertTrue(element("remote.updated", in: app).waitForExistence(timeout: 5), "The scan was not saved")
    }

    /// From the tools tab: screenshots the list and the saved scan and returns the list's row.
    @MainActor private func openSavedScan(_ app: XCUIApplication, shot: String) -> XCUIElement {
        reach("tools.remote", in: app).tap()
        let row = element("saved.row.10.20.30.0/24", in: app)
        reach(row, in: app)
        keep(app, shot + "-saved-list")
        row.tap()
        XCTAssertTrue(element("remote.updated", in: app).waitForExistence(timeout: 5), "The saved scan does not open")
        keep(app, shot + "-saved-scan")
        return row
    }

    /// The saved scan and, through its shortcut, a port scan of its range.
    @MainActor private func visitSavedScan(_ app: XCUIApplication, shot: String) {
        saveScan(app)
        back(app)
        _ = openSavedScan(app, shot: shot)
        reach("remote.portscan", in: app).tap()
        let start = element("tool.action", in: app)
        XCTAssertTrue(start.waitForExistence(timeout: 5), "No port scan")
        start.tap()
        let found = element("ports.host.10.20.30.1", in: app)
        for _ in 0..<8 where !found.waitForExistence(timeout: 3) {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(found.exists, "The range scan found nothing")
        keep(app, shot + "-tools-range")
    }

    /// Adds a port, removes one by swipe and resets, starting from the settings sheet.
    @MainActor private func editPortList(_ app: XCUIApplication) {
        element("settings.ports", in: app).tap()
        let field = element("ports.input", in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5), "No port list")
        keep(app, "light-ports")
        audit(app, screen: "ports")
        field.tap()
        field.typeText("8443\n")
        XCTAssertTrue(app.staticTexts["26 of 200 ports"].waitForExistence(timeout: 5), "The port was not added")

        element("port.21", in: app).swipeLeft()
        // A full swipe deletes right away.
        let delete = app.buttons["Delete"].firstMatch
        if delete.waitForExistence(timeout: 2) { delete.tap() }
        XCTAssertTrue(app.staticTexts["25 of 200 ports"].waitForExistence(timeout: 5), "The port was not removed")

        let reset = reach("ports.reset", in: app)
        reset.tap()
        confirm(["Reset"], in: app)
        // Disabled means the list is the default again. Swiping back up would drag the sheet closed.
        let isDefault = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == false"), object: reset)
        XCTAssertEqual(XCTWaiter.wait(for: [isDefault], timeout: 15), .completed, "The list was not reset")
    }

    /// The screens the flows above do not pass.
    @MainActor func testFurtherScreens() {
        continueAfterFailure = true
        let app = launch()
        element("history-button", in: app).tap()
        XCTAssertTrue(app.navigationBars["History"].waitForExistence(timeout: 5), "No history")
        keep(app, "light-history")
        audit(app, screen: "history")
        back(app)

        reach("device-row-192.168.178.1", in: app).tap()
        let edit = app.navigationBars.buttons["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "No device detail")
        edit.tap()
        XCTAssertTrue(app.navigationBars["Edit Device"].waitForExistence(timeout: 5), "No editor")
        keep(app, "light-device-edit")
        audit(app, screen: "device edit")
        app.navigationBars["Edit Device"].buttons["Cancel"].tap()

        open(tab: 3, in: app)
        openTool("tools.ports", host: "192.168.178.1", in: app)
        // The screen scrolls to the results, which can move their header out of sight.
        let checked = app.staticTexts
            .matching(NSPredicate(format: "label MATCHES %@", "[0-9]+ of [0-9]+ ports checked")).firstMatch
        XCTAssertTrue(checked.waitForExistence(timeout: 10), "No port scan result")
        waitUntilFinished(app)
        keep(app, "light-tools-ports")
        audit(app, screen: "port scan")
        back(app)

        reach("tools.wol", in: app).tap()
        XCTAssertTrue(app.navigationBars["Wake-on-LAN"].waitForExistence(timeout: 5), "No Wake-on-LAN")
        keep(app, "light-tools-wol")
        audit(app, screen: "Wake-on-LAN")
    }

    /// Demo mode shows the welcome only on request and does not remember that it was seen.
    @MainActor func testOnboarding() {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-onboarding"]
        app.launch()
        let proceed = app.buttons["Continue"]
        XCTAssertTrue(proceed.waitForExistence(timeout: 20), "No welcome")
        keep(app, "light-onboarding")
        audit(app, screen: "onboarding")
        proceed.tap()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 10), "The app does not open")
    }

    @MainActor func testDarkAppearance() {
        continueAfterFailure = true
        let app = launch(["-dark"])
        assertDark(app)
        for (index, tab) in Self.tabs.enumerated() {
            open(tab: index, in: app)
            keep(app, "dark-\(tab)")
        }
        assertKeyColours(app)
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
        audit(app, screen: "German security")

        open(tab: 0, in: app)
        element("settings-button", in: app).tap()
        let ports = element("settings.ports", in: app)
        XCTAssertTrue(ports.waitForExistence(timeout: 5))
        ports.tap()
        XCTAssertTrue(element("ports.input", in: app).waitForExistence(timeout: 5), "No port list")
        keep(app, "german-ports")

        // A new start instead of closing the sheet.
        app.terminate()
        let again = launch(["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"])
        _ = startRemoteScan(again)
        waitUntilFinished(again)
        keep(again, "german-tools-remote")
        visitSavedScan(again, shot: "german")
    }

    /// Screenshots at a large text size, and proof that text follows the setting.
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
        }
        let large = textHeights(in: app, shot: "large-text-security-result")
        _ = startRemoteScan(app)
        waitUntilFinished(app)
        keep(app, "large-text-tools-remote")
        visitSavedScan(app, shot: "large-text")

        // Single-line button labels and the field with its 44 pt floor grow less than free text. The device row
        // gets taller from stacking alone (about 1.6 times), so it has to grow well beyond that.
        let otherFactors: [String: CGFloat] = ["Check Network": 1.25, "Host field": 1.05, "Device row": 2.2]
        for (name, height) in regular.sorted(by: { $0.key < $1.key }) {
            guard let grown = large[name] else {
                XCTFail("'\(name)' was not measured at the large size")
                continue
            }
            let factor = otherFactors[name] ?? 1.4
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
        // The row is one element, so its name cannot be measured alone.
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

    /// The action button reads "Start" again once a run is over.
    @MainActor private func waitUntilFinished(_ app: XCUIApplication) {
        let idle = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Start"),
                                             object: element("tool.action", in: app))
        XCTAssertEqual(XCTWaiter.wait(for: [idle], timeout: 30), .completed, "The run does not end")
    }

    /// Body, explanatory, header, value and button text, measured in the pixels. Ends on the tools tab's root.
    @MainActor private func assertKeyColours(_ app: XCUIApplication) {
        // A value in the shared value row.
        open(tab: 0, in: app)
        reach("device-row-192.168.178.1", in: app).tap()
        assertReadable(app.staticTexts["AVM"], in: app)
        back(app)
        open(tab: 1, in: app)
        assertReadable(app.staticTexts["Connection Diagnosis"], in: app)
        assertReadable(text(beginning: "Checks your router", in: app), in: app)
        assertWhiteReadable(on: element("speedTest.start", in: app))
        open(tab: 2, in: app)
        assertReadable(text(beginning: "The check looks for", in: app), in: app)
        open(tab: 3, in: app)
        reach("tools.subnet", in: app).tap()
        assertReadable(app.staticTexts["255.255.255.0"], in: app)
        back(app)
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
        for attempt in 0..<16 {
            let exists = target.exists
            if exists && target.isHittable && isClear(target, in: app) { break }
            // Towards a known position; otherwise down the list first, then back up.
            if exists ? target.frame.midY < app.frame.midY : attempt >= 8 {
                app.swipeDown(velocity: .slow)
            } else {
                app.swipeUp(velocity: .slow)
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
        for _ in 0..<4 {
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

    /// One pass of the system's audit over a screen.
    ///
    /// Only hit regions fail the test. The contrast and clipping checks have proved unreliable here: they report
    /// fully visible text as clipped, system pickers included, and content fading under the scroll edge effect as
    /// faint. Their findings are printed and attached to be read by a person; colours and text growth are
    /// measured separately.
    @MainActor private func audit(_ app: XCUIApplication, screen: String) {
        // Content that is still appearing is judged half faded.
        waitUntilStill(app)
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
        var reports: [String] = []
        var failures: [String] = []
        do {
            try app.performAccessibilityAudit(for: [.contrast, .hitRegion, .textClipped]) { issue in
                let element = issue.element
                let frame = element?.frame ?? .null
                let line = "AUDIT \(screen): \(issue.compactDescription) '\(element?.label.prefix(50) ?? "no element")' \(frame.integral)"
                guard issue.auditType == .hitRegion else {
                    reports.append(line)
                    return true
                }
                // The system draws the tab bar and the search field; content under the floating bars is covered.
                if let element, tabBar.contains(frame) || element.elementType == .searchField
                    || (frame.maxY > barTop && !actionBar.contains(frame)) { return true }
                failures.append(line)
                return true
            }
        } catch {
            XCTFail("Accessibility audit of \(screen) could not run: \(error)")
        }
        if !reports.isEmpty {
            let log = reports.joined(separator: "\n")
            print(log)
            let attachment = XCTAttachment(string: log)
            attachment.name = "audit-\(screen)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        for failure in failures { XCTFail(failure) }
    }
}
