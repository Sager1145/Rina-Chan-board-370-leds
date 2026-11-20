import XCTest
import UIKit

#if targetEnvironment(simulator)
/// Drives the phone's pull-up control centre through its three stops and its
/// board-switch list, with simulated boards, and saves a screenshot at each
/// step for the audit by eye.
///
/// Opt-in: it does nothing unless `TEST_RUNNER_SHEET_SHOT_DIR` names a
/// directory. It needs local protocol emulators (as
/// `tools/run_simulator_group_boards.py` starts them) on the port
/// `TEST_RUNNER_SHEET_BOARD_PORT` gives (default 15370).
/// `TEST_RUNNER_SHEET_LANG` is `en` or `zh` (default), and
/// `TEST_RUNNER_SHEET_TAG` prefixes every file name.
@MainActor
final class ControlCenterSheetUITests: XCTestCase {
    private var directory: String?
    private var tag = "sheet"
    private var language = "zh"
    private var port = "15370"
    private var step = 0
    /// One letter per test, so the files of a run sort by test, then step.
    private var series = "a"

    private var collapsed: String { language == "en" ? "Collapsed" : "已收起" }
    private var half: String { language == "en" ? "Half screen" : "半屏" }
    private var full: String { language == "en" ? "Full screen" : "全屏" }

    override func setUpWithError() throws {
        continueAfterFailure = true
        let environment = ProcessInfo.processInfo.environment
        directory = environment["SHEET_SHOT_DIR"]
        try XCTSkipIf(directory == nil, "Opt-in: set TEST_RUNNER_SHEET_SHOT_DIR")
        try FileManager.default.createDirectory(atPath: directory!, withIntermediateDirectories: true)
        tag = environment["SHEET_TAG"] ?? "sheet"
        language = environment["SHEET_LANG"] ?? "zh"
        port = environment["SHEET_BOARD_PORT"] ?? "15370"
        step = 0
    }

    private func launch(tab: String = "control", boards: Int = 5) -> XCUIApplication {
        let app = XCUIApplication()
        let locale = language == "en" ? ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
                                      : ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        // Every launch starts with no saved boards (the argument domain
        // overrides the stored list with the JSON `[]`), so the app's own
        // reconnect at launch never dials a test board ahead of the fixture.
        var arguments = locale + ["-initialTab", tab, "-disableStarAnimation", "YES",
                                  "-com.rinachan.board.knownBoards", "<5b5d>"]
        if boards > 0 {
            arguments += ["-seedTestGroups", "YES", "-connectTestBoards", "YES", "-testBoardPort", port,
                          "-testBoardCount", "\(boards)", "-playTestGroup", "NO", "-saveTestBoards", "YES"]
        }
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["app.content"].waitForExistence(timeout: 30), "no first page")
        let boot = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ OR label CONTAINS %@", "加载中", "oading")).firstMatch
        _ = boot.waitForNonExistence(timeout: 20)
        if boards > 0 {
            // The row's buttons come alive when the first test board answers.
            let mode = app.descendants(matching: .any)["controlCenter.toolbar.mode"].firstMatch
            let connected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: mode)
            XCTAssertEqual(XCTWaiter.wait(for: [connected], timeout: 60), .completed,
                           "no test board answered on port \(port)")
            sleep(4)
        } else {
            sleep(2)
        }
        return app
    }

    private func shot(_ name: String) {
        guard let directory else { return }
        step += 1
        let png = XCUIScreen.main.screenshot().pngRepresentation
        try? png.write(to: URL(fileURLWithPath: String(format: "%@/%@-%@%02d-%@.png", directory, tag, series, step, name)))
    }

    private func handle(_ app: XCUIApplication) -> XCUIElement { app.buttons["controlCenter.card.handle"] }
    private func switchButton(_ app: XCUIApplication) -> XCUIElement { app.buttons["controlCenter.boardSwitch"] }

    private func drag(_ element: XCUIElement, by distance: CGFloat, velocity: XCUIGestureVelocity = .slow, hold: TimeInterval = 0.3) {
        let start = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)),
                    withVelocity: velocity, thenHoldForDuration: hold)
        sleep(1)
    }

    private func expectStop(_ app: XCUIApplication, _ value: String, _ message: String) {
        let predicate = NSPredicate(format: "value == %@", value)
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: handle(app))], timeout: 5)
        XCTAssertEqual(result, .completed, "\(message): stop is \(handle(app).value as? String ?? "nil"), expected \(value)")
    }

    private func tabButton(_ app: XCUIApplication, _ index: Int) -> XCUIElement {
        app.tabBars.firstMatch.buttons.element(boundBy: index)
    }

    /// Opens the board list, saves it, and taps the line whose label contains `title`.
    private func pick(_ app: XCUIApplication, containing title: String, shotName: String) {
        let button = switchButton(app)
        XCTAssertTrue(button.isHittable, "board switch not hittable before \(shotName)")
        button.tap()
        let line = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 5), "no line for \(title)")
        sleep(1)
        shot(shotName)
        line.tap()
        sleep(2)
    }

    // MARK: Tests

    /// Collapsed, half and full by dragging; the list scrolls only at full
    /// and hands the drag back at its top; the grabber steps through the
    /// stops; the tab bar and the board switch work at every stop.
    func testThreeStopsBoardListAndTabBar() throws {
        let app = launch()
        defer { app.terminate() }
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "phone only")
        let card = app.otherElements["controlCenter.card"].firstMatch
        let handle = handle(app)
        XCTAssertTrue(handle.waitForExistence(timeout: 15), "no sheet")
        let screen = app.windows.firstMatch.frame
        let tabBar = app.tabBars.firstMatch

        // Collapsed: only the important buttons, the switch button trailing.
        expectStop(app, collapsed, "at launch")
        shot("collapsed")
        var ids = ["controlCenter.statusButton"]
        ids += ["mode", "previous", "next", "color"].map { "controlCenter.toolbar." + $0 }
        ids.append("controlCenter.boardSwitch")
        var lastMaxX: CGFloat = 0
        for id in ids {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.exists && button.isHittable, "\(id) at collapsed")
            XCTAssertGreaterThanOrEqual(button.frame.minX, lastMaxX - 0.5, "\(id) overlaps the control before it")
            // Every button of the row is the same full-size circle.
            XCTAssertEqual(button.frame.width, 44, accuracy: 0.5, "\(id) width")
            XCTAssertEqual(button.frame.height, 44, accuracy: 0.5, "\(id) height")
            XCTAssertEqual(button.frame.midY, switchButton(app).frame.midY, accuracy: 0.5, "\(id) on the row's line")
            XCTAssertLessThanOrEqual(button.frame.maxY, tabBar.frame.minY + 1, "\(id) under the tab bar")
            lastMaxX = button.frame.maxX
        }
        XCTAssertGreaterThan(switchButton(app).frame.midX, screen.width * 0.8, "switch button is trailing")
        XCTAssertFalse(app.buttons["controlCenter.controlTargetSelector"].exists, "control list hidden at collapsed")
        for index in 0..<5 { XCTAssertTrue(tabButton(app, index).isHittable, "tab \(index) at collapsed") }

        // The board list from the collapsed sheet: pick a group.
        pick(app, containing: "Test · 3 boards", shotName: "board-list-at-collapsed")
        XCTAssertEqual(switchButton(app).value as? String, "Test · 3 boards")
        expectStop(app, collapsed, "choosing a target does not move the sheet")
        shot("collapsed-group-target")

        // Half, by dragging the grabber.
        drag(handle, by: -screen.height * 0.3)
        expectStop(app, half, "drag up from collapsed")
        shot("half")
        XCTAssertEqual(card.frame.height, screen.height / 2, accuracy: screen.height * 0.12, "half height")
        XCTAssertTrue(app.buttons["controlCenter.controlTargetSelector"].waitForExistence(timeout: 3), "control list at half")
        for index in 0..<5 { XCTAssertTrue(tabButton(app, index).isHittable, "tab \(index) at half") }
        pick(app, containing: "Test board 2", shotName: "board-list-at-half")
        XCTAssertTrue((switchButton(app).value as? String ?? "").contains("Test board 2"))
        shot("half-board-target")

        // At half the list does not scroll: a drag on it takes the sheet to full.
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.exists, "control list")
        drag(list, by: -screen.height * 0.25)
        expectStop(app, full, "drag up on the list at half")
        shot("full")
        XCTAssertGreaterThan(card.frame.height, screen.height * 0.7, "full height")
        XCTAssertGreaterThanOrEqual(card.frame.minY, 20, "full stays under the status bar")
        for index in 0..<5 { XCTAssertTrue(tabButton(app, index).isHittable, "tab \(index) at full") }
        pick(app, containing: "Test · 3 mirrors", shotName: "board-list-at-full")
        XCTAssertEqual(switchButton(app).value as? String, "Test · 3 mirrors")

        // At full the list scrolls and the sheet stays.
        drag(list, by: -screen.height * 0.3)
        expectStop(app, full, "the list scrolls at full")
        shot("full-list-scrolled")
        XCTAssertFalse(app.buttons["controlCenter.controlTargetSelector"].isHittable, "the list scrolled")
        // Back to its top, then a pull down from the top lowers the sheet.
        drag(list, by: screen.height * 0.5)
        drag(list, by: screen.height * 0.5)
        if handle.value as? String == full { drag(list, by: screen.height * 0.3) }
        XCTAssertNotEqual(handle.value as? String, full, "a pull down from the list's top lowers the sheet")
        shot("pulled-down-from-list")

        // A long pull on the grabber collapses from anywhere.
        drag(handle, by: screen.height)
        expectStop(app, collapsed, "drag down to the bottom")
        XCTAssertEqual(card.frame.height, 72, accuracy: 16, "collapsed height")
        shot("collapsed-again")

        // A quick flick goes up at least one stop.
        drag(handle, by: -120, velocity: .fast, hold: 0)
        XCTAssertNotEqual(handle.value as? String, collapsed, "a flick up leaves collapsed")
        shot("after-flick-up")
        drag(handle, by: screen.height)
        expectStop(app, collapsed, "drag down after the flick")

        // Taps on the grabber step through the stops.
        handle.tap(); expectStop(app, half, "first tap"); sleep(1); shot("tap-half")
        handle.tap(); expectStop(app, full, "second tap"); sleep(1); shot("tap-full")

        // The tab bar works under the full sheet; Settings has no sheet.
        tabButton(app, 1).tap()
        sleep(1)
        expectStop(app, full, "the stop is shared by the tabs")
        shot("text-tab-under-full")
        tabButton(app, 4).tap()
        sleep(1)
        XCTAssertFalse(handle.exists, "no sheet over Settings")
        shot("settings-no-sheet")
        tabButton(app, 0).tap()
        sleep(1)
        handle.tap(); expectStop(app, collapsed, "third tap"); sleep(1); shot("tap-collapsed")
    }

    /// The end of every page scrolls clear of the collapsed sheet, and the
    /// keyboard, a page's own sheet and the row's menus work with it there.
    func testPagesRestAboveTheCollapsedSheet() throws {
        series = "b"
        let app = launch()
        defer { app.terminate() }
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "phone only")
        let handle = handle(app)
        XCTAssertTrue(handle.waitForExistence(timeout: 15), "no sheet")
        for (index, name) in ["control", "text", "lipSync", "presetLive"].enumerated() {
            tabButton(app, index).tap()
            sleep(2)
            shot("\(name)-top")
            for _ in 0..<5 { app.swipeUp(velocity: .fast) }
            sleep(1)
            shot("\(name)-end")
            // The last control of the page ends above the sheet.
            let controls = app.descendants(matching: .any).matching(NSPredicate(
                format: "(elementType == %d OR elementType == %d OR elementType == %d) AND NOT (identifier BEGINSWITH 'controlCenter')",
                XCUIElement.ElementType.button.rawValue, XCUIElement.ElementType.slider.rawValue,
                XCUIElement.ElementType.switch.rawValue))
            let top = handle.frame.minY
            let tabBarTop = app.tabBars.firstMatch.frame.minY
            for control in controls.allElementsBoundByIndex where control.exists {
                let frame = control.frame
                guard frame.height > 0, frame.minY < tabBarTop, frame.maxY > top + 1, frame.minY < top else { continue }
                XCTFail("\(name): \(control.identifier.isEmpty ? control.label : control.identifier) ends at \(frame.maxY), under the sheet's top \(top)")
            }
            for _ in 0..<5 { app.swipeDown(velocity: .fast) }
        }

        // A page's own sheet opens over everything, and closes.
        tabButton(app, 0).tap()
        sleep(1)
        let saved = app.buttons["control.savedFaces"]
        var swipes = 0
        // Scroll the page by the band between the board (a drag on it
        // draws) and the sheet (a drag on it moves the sheet).
        while !(saved.exists && saved.isHittable && saved.frame.maxY <= handle.frame.minY) && swipes < 6 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.68))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.52)))
            swipes += 1
        }
        expectStop(app, collapsed, "scrolling the page leaves the sheet collapsed")
        XCTAssertTrue(saved.exists && saved.isHittable, "the page's own button is reachable above the sheet")
        if saved.exists && saved.isHittable {
            saved.tap()
            sleep(2)
            XCTAssertFalse(handle.isHittable, "the page's sheet covers the control centre")
            shot("page-sheet-over-control-centre")
            let close = app.buttons.matching(NSPredicate(format: "label IN %@", ["完成", "关闭", "Done", "Close"])).firstMatch
            if close.exists { close.tap() } else { app.swipeDown(velocity: .fast) }
            sleep(1)
        }

        // The row's own menus still open.
        let color = app.descendants(matching: .any)["controlCenter.toolbar.color"].firstMatch
        if color.exists && color.isHittable {
            color.tap()
            sleep(1)
            shot("colour-menu")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
            sleep(1)
        }
        shot("collapsed-at-the-end")

        // The keyboard on the Text page.
        tabButton(app, 1).tap()
        sleep(1)
        let field = app.textViews.firstMatch
        if field.waitForExistence(timeout: 5) {
            field.tap()
            sleep(2)
            shot("text-keyboard")
            // The collapsed sheet steps aside for the keyboard: the field has the room.
            XCTAssertTrue(field.isHittable, "the text field stays visible with the keyboard")
            XCTAssertFalse(handle.exists && handle.isHittable, "the collapsed sheet hides while the page types")
            let done = app.buttons.matching(NSPredicate(format: "label IN %@", ["完成", "Done"])).firstMatch
            if done.exists && done.isHittable { done.tap() }
            sleep(2)
            if app.keyboards.firstMatch.exists {
                // No way to put the keyboard away from here: the return of
                // the sheet is not checked on this run.
                XCTContext.runActivity(named: "keyboard still up; sheet return not checked") { _ in }
                return
            }
            XCTAssertTrue(handle.waitForExistence(timeout: 5) && handle.isHittable, "the sheet returns with the keyboard gone")
            shot("text-keyboard-dismissed")
        }
    }

    /// With no boards at all the sheet and its list still stand.
    func testNoBoards() throws {
        series = "c"
        let app = launch(boards: 0)
        defer { app.terminate() }
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "phone only")
        XCTAssertTrue(handle(app).waitForExistence(timeout: 15), "no sheet")
        shot("no-boards-collapsed")
        switchButton(app).tap()
        sleep(1)
        shot("no-boards-list")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        sleep(1)
        handle(app).tap()
        expectStop(app, half, "tap with no boards")
        sleep(1)
        shot("no-boards-half")
    }
}
#endif
