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

    func testPickerHeadsThisBoardGroupAndOpensTheBoardList() {
        launch(initialTab: "settings")
        let picker = app.buttons["settings.configBoardPicker"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        // A row of the group, above its first page.
        let boardInfo = app.buttons["settings.category.board"].firstMatch
        XCTAssertTrue(boardInfo.exists)
        XCTAssertLessThan(picker.frame.minY, boardInfo.frame.minY)
        XCTAssertTrue(picker.label.contains("正在设置"))

        picker.tap()
        let add = app.buttons["settings.configBoardPicker.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["这里只决定设置页显示哪一块璃奈板的设置，不改变其他页面控制的对象。"].exists)

        add.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.detail.addBoard"].waitForExistence(timeout: 5))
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
            XCTAssertTrue(page.buttons["settings.configBoardPicker"].waitForExistence(timeout: 5),
                          "\(category) does not say which board it is about")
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
