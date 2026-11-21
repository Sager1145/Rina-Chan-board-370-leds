import XCTest

#if targetEnvironment(simulator)
/// Requires five local tools/rinalink_board_emulator.py processes on ports
/// 16370...16374, with board IDs EMU-127.0.0.1...EMU-127.0.0.5.
/// Uses the normal TCP handshake and actual save UI; never submits a save.
@MainActor
final class SaveDestinationsUITests: XCTestCase {
    override func record(_ issue: XCTIssue) {
        let app = XCUIApplication()
        if app.state == .runningForeground {
            attachHierarchy(app, name: "Save destination failure accessibility hierarchy")
        }
        super.record(issue)
    }

    func testSaveSheetListsConnectedBoardsInOnePresentation() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
            "-initialTab", "text", "-disableStarAnimation", "YES",
            "-seedTestGroups", "YES", "-connectTestBoards", "YES",
            "-testBoardPort", "16370", "-testGroupName", "Test · 5 boards",
            "-playTestGroup", "NO"
        ]
        app.launch()
        defer { app.terminate() }

        // Readiness comes from the connected production sessions, before the
        // first Save tap. Reopening the sheet must not be needed to hydrate it.
        let previews = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "group.preview.member."))
        let connected = NSPredicate { _, _ in
            let members = previews.allElementsBoundByIndex
            return members.count == 5 && members.allSatisfy {
                !$0.label.contains("Not connected") && !$0.label.contains("未连接")
            }
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: connected, object: nil)],
                                     timeout: 40), .completed,
                       "All five local TCP emulators must complete their real handshakes")
        for label in ["Page loading", "Page loaded", "页面加载中", "页面加载完成"] {
            let overlay = app.descendants(matching: .any)[label].firstMatch
            if overlay.exists { XCTAssertTrue(overlay.waitForNonExistence(timeout: 15)) }
        }
        let controlTab = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "tab.control", "表情显示")).firstMatch
        XCTAssertTrue(controlTab.waitForExistence(timeout: 10))
        controlTab.tap()

        // CommandChip exposes both its symbol and text in the button label.
        let save = app.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", "保存", "保存、保存")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertTrue(save.isEnabled)
        save.tap()

        // One sheet: the name and every connected board are in the first
        // presentation, with the current board selected.
        let name = app.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        attachHierarchy(app, name: "First save sheet accessibility hierarchy")
        let rows = (1...5).map { app.buttons["faces.save.board.board:EMU-127.0.0.\($0)"] }
        for row in rows { XCTAssertTrue(row.exists) }
        XCTAssertFalse(app.switches["faces.saveTargets.all"].exists, "the old master toggle is gone")
        XCTAssertFalse(app.navigationBars["保存到哪些面板"].exists)
        assertSelected(rows, indices: [0])
        let confirm = app.buttons["faces.save.confirm"]
        XCTAssertTrue(confirm.isEnabled)

        rows[1].tap(); rows[3].tap()
        assertSelected(rows, indices: [0, 1, 3])
        for index in [0, 1, 3] { rows[index].tap() }
        assertSelected(rows, indices: [])
        XCTAssertFalse(confirm.isEnabled)
        XCTAssertTrue(app.staticTexts["请至少选择一块面板"].exists, "the reason is shown inline")

        // Cancelling discards the selection; a new save starts from the
        // current board again.
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 10))
        save.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        assertSelected(rows, indices: [0])
        app.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 10))
    }

    private func attachHierarchy(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(string: app.debugDescription)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func assertSelected(_ rows: [XCUIElement], indices: Set<Int>,
                                file: StaticString = #filePath, line: UInt = #line) {
        for (index, row) in rows.enumerated() {
            XCTAssertEqual(row.isSelected, indices.contains(index),
                           "Unexpected board selection: \(row.identifier)", file: file, line: line)
        }
    }
}
#endif
