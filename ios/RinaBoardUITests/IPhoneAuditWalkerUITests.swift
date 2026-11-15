import XCTest

#if targetEnvironment(simulator)
/// The iPhone audit walker (spec section G). It is opt-in: it does nothing
/// unless `TEST_RUNNER_AUDIT_DIR` names a directory, and it needs the local
/// protocol emulators (`tools/run_simulator_group_boards.py`, ports 15370...).
///
/// Per state it launches the app, waits for the first page (never a frame of
/// the boot overlay), and saves a screenshot per tab, per card stop, per
/// sheet and per confirmation as `<AUDIT_TAG>-<state>-<step>.png`. It also
/// asserts the layout facts the audit found by eye: the preview is no taller
/// than a third of the screen, the card never covers the primary controls at
/// the end of the page, and chips are 44 pt.
@MainActor
final class IPhoneAuditWalkerUITests: XCTestCase {
    private var directory: String?
    private var tag = "shot"
    private var language = "zh"

    override func setUpWithError() throws {
        continueAfterFailure = true
        let environment = ProcessInfo.processInfo.environment
        directory = environment["AUDIT_DIR"]
        try XCTSkipIf(directory == nil, "Opt-in: set TEST_RUNNER_AUDIT_DIR")
        try FileManager.default.createDirectory(atPath: directory!, withIntermediateDirectories: true)
        tag = environment["AUDIT_TAG"] ?? "shot"
        language = environment["AUDIT_LANG"] ?? "zh"
    }

    /// A system permission alert (the microphone on 口型) is a state of the
    /// audit too: shot, then declined so the walk goes on.
    private func watchForSystemAlerts() {
        addUIInterruptionMonitor(withDescription: "system alert") { [self] alert in
            shot("system-alert", "alert")
            for label in ["Don’t Allow", "Don't Allow", "不允许", "不允許", "許可しない"] where alert.buttons[label].firstMatch.exists {
                alert.buttons[label].firstMatch.tap()
                return true
            }
            return false
        }
    }

    private func launch(boards: Int, tab: String, play: Bool = false, group: String = "Test · 3 boards") -> XCUIApplication {
        let app = XCUIApplication()
        let locale = language == "en" ? ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
                                      : ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        var arguments = locale + ["-initialTab", tab, "-disableStarAnimation", "YES"]
        if boards > 0 {
            arguments += ["-seedTestGroups", "YES", "-connectTestBoards", "YES", "-testBoardPort", "15370",
                          "-testBoardCount", "\(boards)", "-testGroupName", group,
                          "-playTestGroup", play ? "YES" : "NO"]
        }
        app.launchArguments = arguments
        app.launch()
        watchForSystemAlerts()
        XCTAssertTrue(app.descendants(matching: .any)["app.content"].waitForExistence(timeout: 30), "no first page")
        // The boot overlay and the connection settle before anything is shot.
        let boot = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ OR label CONTAINS %@", "加载中", "oading")).firstMatch
        _ = boot.waitForNonExistence(timeout: 20)
        if boards > 0 { sleep(play ? 8 : 5) } else { sleep(2) }
        return app
    }

    private func shot(_ name: String, _ state: String) {
        guard let directory else { return }
        let png = XCUIScreen.main.screenshot().pngRepresentation
        try? png.write(to: URL(fileURLWithPath: "\(directory)/\(tag)-\(state)-\(name).png"))
    }

    /// The tab bar's buttons are in tab order; their identifiers are not
    /// exposed on the bar's buttons.
    private func openTab(_ app: XCUIApplication, _ id: String) {
        let order = ["control", "text", "lipSync", "presetLive", "settings"]
        guard let index = order.firstIndex(of: id) else { return }
        let button = app.tabBars.firstMatch.buttons.element(boundBy: index)
        if button.waitForExistence(timeout: 5) { button.tap() }
        sleep(1)
    }

    private func drag(_ handle: XCUIElement, by distance: CGFloat) {
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)),
                    withVelocity: .slow, thenHoldForDuration: 0.2)
        sleep(1)
    }

    // MARK: States

    func testNoBoardsEveryTab() throws {
        let app = launch(boards: 0, tab: "control")
        defer { app.terminate() }
        for tab in ["control", "text", "lipSync", "presetLive", "settings"] {
            openTab(app, tab)
            shot(tab, "0b")
        }
        // One Settings term: the tab label is the page's title.
        openTab(app, "settings")
        let settingsTab = app.tabBars.firstMatch.buttons.element(boundBy: 4)
        XCTAssertFalse(app.buttons["controlCenter.card.handle"].exists, "no card over Settings")
        XCTAssertTrue(app.navigationBars[settingsTab.label].exists || app.staticTexts[settingsTab.label].exists,
                      "the Settings page is titled like its tab: \(settingsTab.label)")
    }

    func testOneBoardTabsAndCardStops() throws {
        let app = launch(boards: 1, tab: "control")
        defer { app.terminate() }
        assertPhoneChrome(app, state: "1b")
        for tab in ["text", "lipSync", "presetLive", "settings"] {
            openTab(app, tab)
            shot(tab, "1b")
        }
        openTab(app, "control")
        walkCard(app, state: "1b")
    }

    func testGroupPlayingStitchedTabsSheetsAndConfirmations() throws {
        let app = launch(boards: 3, tab: "text", play: true)
        defer { app.terminate() }
        shot("text-playing", "3b")
        for tab in ["control", "lipSync", "presetLive", "settings"] {
            openTab(app, tab)
            shot(tab, "3b-playing")
        }
        openTab(app, "control")
        assertPhoneChrome(app, state: "3b-playing")
        walkCard(app, state: "3b-playing")
        walkSheets(app, state: "3b-playing")
    }

    func testTwoBoardsInTheirOwnModeTabsAndConfirmation() throws {
        let app = launch(boards: 2, tab: "control", group: "Test · 2 boards")
        defer { app.terminate() }
        for tab in ["control", "text", "lipSync", "presetLive", "settings"] {
            openTab(app, tab)
            shot(tab, "2b")
        }
        // A mode switch asks first: the confirmation is shot, then declined.
        openTab(app, "lipSync")
        let switchButton = app.buttons["board.stateCard.switch"]
        if switchButton.waitForExistence(timeout: 5) {
            switchButton.tap()
            sleep(1)
            shot("switch-confirmation", "2b")
            let alert = app.alerts.firstMatch
            if alert.exists, let cancel = alert.buttons.allElementsBoundByIndex.first { cancel.tap() }
        }
    }

    // MARK: Walkers

    private func walkCard(_ app: XCUIApplication, state: String) {
        let handle = app.buttons["controlCenter.card.handle"]
        guard handle.waitForExistence(timeout: 5) else { XCTFail("no card handle"); return }
        shot("card-collapsed", state)
        drag(handle, by: -220)
        shot("card-half", state)
        drag(handle, by: -400)
        shot("card-full", state)
        drag(handle, by: 900)
        shot("card-collapsed-again", state)
    }

    private func walkSheets(_ app: XCUIApplication, state: String) {
        let saved = app.buttons["control.savedFaces"]
        if saved.waitForExistence(timeout: 3), saved.isHittable {
            saved.tap()
            sleep(2)
            shot("sheet-on-board-faces", state)
            let close = app.buttons.matching(NSPredicate(format: "label IN %@", ["完成", "关闭", "Done", "Close"])).firstMatch
            if close.exists { close.tap() } else { app.swipeDown() }
            sleep(1)
        }
        let save = app.buttons["control.save"]
        if save.waitForExistence(timeout: 3), save.isHittable, save.isEnabled {
            save.tap()
            sleep(2)
            shot("sheet-save", state)
            let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel"])).firstMatch
            if cancel.exists { cancel.tap() } else { app.swipeDown() }
            sleep(1)
        }
    }

    /// The facts the audit found by eye, per state.
    private func assertPhoneChrome(_ app: XCUIApplication, state: String) {
        let screen = app.windows.firstMatch.frame
        let board = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "board.preview")).firstMatch
        XCTAssertTrue(board.waitForExistence(timeout: 5), "board preview, \(state)")
        XCTAssertLessThanOrEqual(board.frame.height, screen.height * 0.34, "preview height, \(state)")
        let handle = app.buttons["controlCenter.card.handle"]
        let send = app.buttons["control.send"]
        XCTAssertTrue(handle.exists, "card handle, \(state)")
        // A long page builds its rows lazily: the chip row exists once scrolled to.
        var found = 0
        while !send.exists && found < 6 { app.swipeUp(velocity: .slow); found += 1 }
        XCTAssertTrue(send.exists, "send chip, \(state)")
        guard handle.exists, send.exists else { return }
        // Chips are full-size targets.
        for id in ["control.send", "control.sync", "control.savedFaces", "control.save"] {
            let chip = app.buttons[id]
            if chip.exists { XCTAssertGreaterThanOrEqual(chip.frame.height, 43.5, "\(id) height, \(state)") }
        }
        // The primary action can be scrolled clear of the card: a long banner
        // may push it below the fold at rest, but scrolling brings it fully
        // above the card, never stuck under the card or the tab bar.
        var swipes = 0
        while !(send.isHittable && send.frame.maxY <= handle.frame.minY + 1) && swipes < 8 {
            app.swipeUp(velocity: .slow)
            swipes += 1
        }
        XCTAssertTrue(send.isHittable, "control.send cannot be reached, \(state)")
        XCTAssertLessThanOrEqual(send.frame.maxY, handle.frame.minY + 1, "control.send under the card, \(state)")
        shot("control-send-reachable", state)
        // The end of the page scrolls clear of the card: shot for the audit.
        app.swipeUp(velocity: .fast)
        app.swipeUp(velocity: .fast)
        sleep(1)
        shot("control-scrolled-to-end", state)
        app.swipeDown(velocity: .fast)
        app.swipeDown(velocity: .fast)
    }
}
#endif
