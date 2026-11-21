import XCTest

/// Settings has its own board choice, the "config board" (settings revamp
/// step 2b): a picker row at the head of "此璃奈板" and of each of that
/// group's pages. These run without a board, so they pin where the picker is
/// and that the per-board pages hold no Control Center control; that the
/// choice and the controlled board never write to each other is pinned by
/// `SettingsBoardStoreTests`.
final class SettingsConfigBoardUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launch(initialTab: String) {
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-initialTab", initialTab, "-disableStarAnimation", "YES"]
        app.launch()
        for label in ["页面加载中", "页面加载完成"] {
            let overlay = app.descendants(matching: .any)[label]
            if overlay.exists { _ = overlay.waitForNonExistence(timeout: 15) }
        }
    }

    private var isSplit: Bool { app.descendants(matching: .any)["settings.sidebar"].exists }

    private func scrollTo(_ element: XCUIElement) {
        for _ in 0..<6 where !element.isHittable { app.swipeUp() }
    }

    func testBoardRowHeadsThisBoardGroupAndOpensTheBoardPage() {
        launch(initialTab: "settings")
        let row = app.buttons["settings.category.configBoard"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        // A row of the group, above its first page.
        let boardInfo = app.buttons["settings.category.board"].firstMatch
        XCTAssertTrue(boardInfo.exists)
        XCTAssertLessThan(row.frame.minY, boardInfo.frame.minY)
        XCTAssertTrue(row.label.contains("正在设置"))

        // A page like the others, not a pop-up menu.
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.detail.configBoard"].waitForExistence(timeout: 5))
        let add = app.buttons["settings.configBoardPicker.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["这里只决定设置页显示哪一块璃奈板的设置，不改变其他页面控制的对象。"].exists)

        // Adding a board is a sheet over Settings, not a page of its own.
        add.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.addBoard"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["bluetooth.deviceFilter"].exists)
        app.buttons["settings.addBoard.done"].tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["settings.category.addBoard"].exists)
    }

    func testConnectionPageListsBoardsAndAddsOneFromItsLastRow() {
        launch(initialTab: "connect")
        let page = app.descendants(matching: .any)["settings.detail.connection"]
        XCTAssertTrue(page.waitForExistence(timeout: 10))
        // The carrier choice and the one board's link moved to 连接方式与网络.
        XCTAssertFalse(page.descendants(matching: .any)["connection.transport"].exists)
        XCTAssertFalse(page.descendants(matching: .any)["connection.currentBoard"].exists)

        let add = app.buttons["connection.addBoard"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.addBoard"].waitForExistence(timeout: 5))
        app.buttons["settings.addBoard.done"].tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertTrue(page.exists)
    }

    func testAddBoardLaunchArgumentOpensConnectionWithTheAddSheet() {
        launch(initialTab: "add-board")
        XCTAssertTrue(app.descendants(matching: .any)["settings.addBoard"].waitForExistence(timeout: 10))
        app.buttons["settings.addBoard.done"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.detail.connection"].waitForExistence(timeout: 5))
    }

    func testNetworkPageHoldsTheBoardLink() {
        launch(initialTab: "settings")
        let row = app.buttons["settings.category.network"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        scrollTo(row)
        row.tap()
        let page = app.descendants(matching: .any)["settings.detail.network"]
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        // The link's state, above the board's Wi-Fi settings.
        let link = page.descendants(matching: .any)["connection.currentBoard"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        XCTAssertLessThan(link.frame.minY, app.descendants(matching: .any)["network.mode"].frame.minY)
    }

    func testPerBoardPagesCarryThePickerAndNoControlCenterControl() {
        launch(initialTab: "settings")
        for category in ["board", "network", "debug"] {
            let row = app.buttons["settings.category.\(category)"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), category)
            scrollTo(row)
            row.tap()
            let page = app.descendants(matching: .any)["settings.detail.\(category)"]
            XCTAssertTrue(page.waitForExistence(timeout: 5), category)
            // Side by side the sidebar's row is the only one; stacked, the
            // page carries its own.
            let sidebar = app.descendants(matching: .any)["settings.sidebar"]
            if sidebar.exists {
                XCTAssertTrue(sidebar.buttons["settings.category.configBoard"].waitForExistence(timeout: 5),
                              "the sidebar does not say which board Settings is about")
                XCTAssertFalse(page.buttons["settings.configBoardPicker"].exists,
                               "\(category) repeats the sidebar's board row")
            } else {
                XCTAssertTrue(page.buttons["settings.configBoardPicker"].waitForExistence(timeout: 5),
                              "\(category) does not say which board it is about")
            }
            // Brightness, colour and the auto interval are functions: they
            // live in the Control Center only.
            XCTAssertEqual(page.sliders.count, 0, "\(category) has a slider")
            XCTAssertEqual(page.colorWells.count, 0, "\(category) has a colour control")
            let controlCenter = page.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'controlCenter.'"))
            XCTAssertEqual(controlCenter.count, 0, "\(category) holds a Control Center control")
            if !isSplit { app.navigationBars.buttons.firstMatch.tap() }
        }
    }
}
