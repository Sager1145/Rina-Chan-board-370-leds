import XCTest

final class RinaBoardUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    override func tearDownWithError() throws {
        app = nil
    }

    @MainActor
    func testLegacyControlCenterAndFaceLibraryAreReachable() throws {
        launch(initialTab: "control")

        let clearFrame = app.buttons
            .matching(NSPredicate(format: "label CONTAINS %@", "清空"))
            .firstMatch
        XCTAssertTrue(scrollToElement(clearFrame), "The restored Control commands were not reachable")

        // "管理表情" was removed from BoardControlCenterView in 6658c34
        // (2026-09-12); the face library is now reached from the Control
        // tab's own「保存列表」chip instead of the control center. This test
        // is about navigation reachability, not library content — the
        // navigation bar's presence is the actual assertion; the row match
        // below only confirms the sheet actually finished loading.
        //
        XCTAssertTrue(FaceLibraryUITestPath.openFaceLibrary(in: app, timeout: 4),
                      "The face library was not reachable from the Control tab")
        XCTAssertTrue(app.navigationBars["表情库"].exists)
        let localSegment = app.segmentedControls.buttons["本机"]
        XCTAssertTrue(localSegment.waitForExistence(timeout: 2))
        XCTAssertTrue(localSegment.isSelected)
    }

    func testDebugWorkspacesAreReachable() throws {
        launch(initialTab: "settings")
        // Identifiers, not navigation bars: the iPad two-column layout has none.
        let debugTools = app.buttons["settings.category.debug"]
        XCTAssertTrue(debugTools.waitForExistence(timeout: 6))
        XCTAssertTrue(scrollToElement(debugTools))
        debugTools.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.detail.debug"].waitForExistence(timeout: 3))

        let workspace = app.segmentedControls["debug.workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 2))
        let destinations = [
            ("概览", "复制诊断摘要"),
            ("测试", "发送当前预览"),
            ("原始数据", "复制脱敏快照")
        ]
        for (segment, expectedContent) in destinations {
            workspace.buttons[segment].tap()
            // The page opens on the row naming the board it is about, which
            // can leave a workspace's last control below the fold, where the
            // lazy list has not built it yet.
            let content = app.buttons[expectedContent]
            if !content.waitForExistence(timeout: 2) { app.swipeUp() }
            XCTAssertTrue(content.waitForExistence(timeout: 2),
                          "Debug workspace \(segment) did not reveal its content")
        }
    }

    func testLogPageHasItsControlsAboveTheLines() throws {
        launch(initialTab: "settings")
        let log = app.buttons["settings.category.log"]
        XCTAssertTrue(log.waitForExistence(timeout: 6))
        // The last row of the list: it starts under the Control Center bar
        // and comes to rest just above it, lower than `scrollToElement`
        // accepts.
        app.swipeUp()
        XCTAssertTrue(log.isHittable)
        log.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.detail.log"].waitForExistence(timeout: 3))

        // Fixed above the lines, so reachable without scrolling.
        XCTAssertTrue(app.textFields["debugLog.search"].waitForExistence(timeout: 2))
        for identifier in ["debugLog.pause", "debugLog.clear", "debugLog.share",
                           "debugLog.level.E", "debugLog.level.W", "debugLog.level.I", "debugLog.level.D",
                           "debugLog.filter", "debugLog.firmware"] {
            XCTAssertTrue(app.descendants(matching: .any)[identifier].firstMatch.isHittable, identifier)
        }
        let pause = app.buttons["debugLog.pause"]
        pause.tap()
        XCTAssertTrue(app.staticTexts["debugLog.status"].waitForExistence(timeout: 2),
                      "A paused log says so and counts what arrives")
        pause.tap()
        XCTAssertFalse(app.staticTexts["debugLog.status"].exists)
    }

    func testSerialMonitorCommandPicker() throws {
        launch(initialTab: "settings")
        let debugTools = app.buttons["settings.category.debug"]
        XCTAssertTrue(scrollToElement(debugTools))
        debugTools.tap()
        let workspace = app.segmentedControls["debug.workspace"]
        XCTAssertTrue(workspace.waitForExistence(timeout: 3))
        workspace.buttons["终端"].tap()
        let send = app.buttons["debug.monitor.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 3))
        XCTAssertFalse(send.isEnabled)
        let commands = app.switches["debug.monitor.commands"]
        XCTAssertTrue(commands.waitForExistence(timeout: 2))
        commands.switches.firstMatch.tap()
        XCTAssertEqual(commands.value as? String, "1")
        let ping = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "PING")).firstMatch
        XCTAssertTrue(scrollToElement(ping))
        ping.tap()
        let input = app.textFields["debug.monitor.input"]
        XCTAssertEqual(input.value as? String, "PING")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Serial Monitor command picker"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func launch(initialTab: String) {
        app.launchArguments = [
            "-AppleLanguages", "(zh-Hans)",
            "-AppleLocale", "zh_CN",
            "-initialTab", initialTab
        ]
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 8),
                      "The boot animation did not reveal the app tabs")
    }

    @discardableResult
    private func scrollToElement(_ element: XCUIElement, attempts: Int = 12) -> Bool {
        _ = element.waitForExistence(timeout: 1)
        for _ in 0..<attempts {
            if isSafelyHittable(element) { return true }
            let targetIsAboveViewport = element.exists && element.frame.midY < 150
            shortSwipe(up: !targetIsAboveViewport)
        }
        let visible = isSafelyHittable(element)
        if !visible {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "Unreachable control"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        return visible
    }

    private func isSafelyHittable(_ element: XCUIElement) -> Bool {
        guard element.exists, element.isHittable else { return false }
        let isNestedPresentation = app.sheets.firstMatch.exists || app.navigationBars.count > 1
        let bottom = isNestedPresentation ? app.frame.maxY - 60 : 650
        return (150...bottom).contains(element.frame.midY)
    }

    private func shortSwipe(up: Bool) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.68 : 0.36))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.44 : 0.60))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

}
