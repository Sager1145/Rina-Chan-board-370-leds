import XCTest

/// Acceptance assertions independent of whether a tab renders a navigation title.
@MainActor
final class SnapshotAcceptanceUITests: XCTestCase {
    private var app = XCUIApplication()

    override func setUpWithError() throws { continueAfterFailure = false }

    override func tearDownWithError() throws {
        for attachment in [XCTAttachment(screenshot: app.screenshot()), XCTAttachment(string: app.debugDescription)] {
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    private func launch(_ tab: String) {
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-initialTab", tab, "-disableStarAnimation", "YES"]
        app.launch()
        // Duo exposes native sidebar tabs without an XCUI TabBar container.
        let navigationReady = NSPredicate { [app] _, _ in
            app.tabBars.firstMatch.exists || app.buttons["设置"].firstMatch.exists
                || app.buttons["Settings"].firstMatch.exists
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: navigationReady, object: app)],
                                     timeout: 15), .completed)
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 10))
    }

    // `file`/`line` default to the call site so a failure here is attributed
    // to the caller, not always to this line — previously every `reach()`
    // failure was reported at this function's own `XCTAssertTrue`, regardless
    // of which test called it.
    private func reach(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<12 {
            if element.exists && element.isHittable && element.frame.midY < app.frame.maxY - 150 && element.frame.midY > 90 { return }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.67))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.37))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(element.isHittable, file: file, line: line)
    }

    /// No accessibility hook exposes the boot loader overlay's state, so we
    /// wait for the tab bar to become hittable and give the outro a further
    /// margin to finish before capturing the reference frame.
    /// Screenshot artifact for human review; starfield rendering behavior
    /// is asserted in RinaStarfieldTests, not inferred from this attachment.
    func testCaptureRinaBackgroundStarReferenceFrameForReview() {
        launch("control")
        let tabBar = app.tabBars.firstMatch
        var isHittable = false
        for _ in 0..<20 {
            if tabBar.isHittable { isHittable = true; break }
            Thread.sleep(forTimeInterval: 0.2)
        }
        XCTAssertTrue(isHittable, "Tab bar should become hittable once the boot loader clears")
        Thread.sleep(forTimeInterval: 3)
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 5))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "RinaBackgroundStarReferenceFrame"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testOfflineSaveRemainsAvailable() {
        launch("control")
        let save = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "保存")).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertTrue(save.isEnabled, "Offline editing must offer local save without requiring a panel")
    }

    func testLocalLibraryLocationRemainsAvailableOffline() {
        launch("control")
        // "管理表情" was removed from BoardControlCenterView in 6658c34
        // (2026-09-12); the face library is now reached from the Control
        // tab's own「保存列表」chip instead of the control center.
        XCTAssertTrue(FaceLibraryUITestPath.openFaceLibrary(in: app),
                      "The face library was not reachable from the Control tab")
        // The location picker is a segmented control (`FaceLibraryLocation`
        // titles as its segments), so its labels surface as buttons under
        // `segmentedControls`, not as bare `staticTexts`.
        let localSegment = app.segmentedControls.buttons["本机"]
        XCTAssertTrue(localSegment.waitForExistence(timeout: 3),
                      "The local ('本机') library location must be offered when no board is connected")
        XCTAssertTrue(localSegment.isSelected,
                      "Offline, the picker must default to the local library, not the (empty) board one")
        // Preset captions are Text children of the row HStack.
        let presetRow = app.staticTexts["预设"].firstMatch
        XCTAssertTrue(presetRow.waitForExistence(timeout: 3),
                      "Bundled preset faces must be available offline")
        XCTAssertFalse(app.staticTexts["暂无"].exists,
                       "Library must provide its own local content even without a connected board")
    }

    /// Covers the picker itself (DEF-07's wider two-library UI): switching
    /// to 当前面板 while offline must actually change the list, not just the
    /// segmented control's selection state — the (unloaded, disconnected)
    /// board document is empty, so "暂无" must appear and the preset row
    /// must disappear.
    func testFaceLibraryPickerSwitchesBetweenLocalAndBoardLists() {
        launch("control")
        XCTAssertTrue(FaceLibraryUITestPath.openFaceLibrary(in: app),
                      "The face library was not reachable from the Control tab")
        let presetRow = app.staticTexts["预设"].firstMatch
        XCTAssertTrue(presetRow.waitForExistence(timeout: 3),
                      "Local presets should be showing by default while offline")

        let boardSegment = app.segmentedControls.buttons["当前面板"]
        XCTAssertTrue(boardSegment.exists, "The board location must also be offered by the picker")
        boardSegment.tap()
        XCTAssertTrue(boardSegment.isSelected)
        XCTAssertTrue(app.staticTexts["暂无"].waitForExistence(timeout: 3),
                      "A disconnected board's library has never been loaded and must show as empty")
        XCTAssertFalse(presetRow.exists,
                       "Switching to the board location must stop showing the local presets")

        let localSegment = app.segmentedControls.buttons["本机"]
        localSegment.tap()
        XCTAssertTrue(localSegment.isSelected)
        XCTAssertTrue(presetRow.waitForExistence(timeout: 3),
                      "Switching back to 本机 must restore the local presets")
    }

    /// Cross-library copy (`FaceLibraryModel.copy(_:from:to:)`) exists and is
    /// unit-tested; this only checks the row action is actually wired up.
    /// A full round-trip (copy from 本机 to 当前面板 and confirm it landed)
    /// needs a connected board, which this offline UI suite cannot provide —
    /// not exercised here.
    func testFaceLibraryContextMenuOffersCopyToTheOtherLocation() {
        launch("control")
        XCTAssertTrue(FaceLibraryUITestPath.openFaceLibrary(in: app),
                      "The face library was not reachable from the Control tab")
        let presetRow = app.staticTexts["预设"].firstMatch
        XCTAssertTrue(presetRow.waitForExistence(timeout: 3))
        presetRow.press(forDuration: 0.6)
        let copyAction = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "复制到")).firstMatch
        XCTAssertTrue(copyAction.waitForExistence(timeout: 3),
                      "A row's context menu must offer copying it to the other library")
    }

    func testTextDraftRestoresAfterBackgroundAndRelaunch() {
        launch("text")
        let editor = app.textViews["滚动文字内容"]
        reach(editor)
        editor.tap()
        let marker = "验收-a1-\(UUID().uuidString.prefix(6))-Hello-日本語-😀\n多行"
        editor.typeText(marker)
        let expected = editor.value as? String
        XCTAssertTrue(expected?.contains(marker) == true)
        XCUIDevice.shared.press(.home)
        app.activate()
        app.terminate()
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 10))
        reach(editor)
        XCTAssertEqual(editor.value as? String, expected)
    }

    func testFiveTabsAndOfflineSendGate() {
        launch("control")
        for label in ["文字滚动", "口型识别", "演出", "设置", "表情显示"] {
            let tab = app.tabBars.buttons[label]
            tab.tap()
            XCTAssertTrue(tab.isSelected)
        }
        // The standalone "发送到面板" button was deliberately removed from the
        // tab-bar accessory in 9d9cdb1 (2026-09-12, BoardControlCenterAccessory.swift):
        // sending the editor's draft now lives on the Control tab itself. The
        // loop above already leaves the Control tab ("表情显示") selected, so
        // the offline send gate is checked on its own "发送" chip
        // (ControlView.swift), which stays disabled without a connected
        // board. `CommandChip` combines its icon and title into one
        // accessibility label, which SwiftUI then doubles (e.g. "发送、发送"),
        // hence `CONTAINS` rather than an exact label match.
        let send = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "发送")).firstMatch
        reach(send)
        XCTAssertTrue(send.exists)
        XCTAssertFalse(send.isEnabled, "Sending must stay gated while offline")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.tabBars.buttons["表情显示"].isSelected)
    }

    /// Maintenance has one home, 璃奈板信息, and acts on a connected board;
    /// the app-only boot replay is under 通用. Neither is among the debug
    /// tools any more (settings revamp steps 4 and 6).
    func testMaintenanceLivesOnTheBoardPageAndBootReplayUnderGeneral() {
        launch("settings")
        let debug = app.buttons["settings.category.debug"]
        reach(debug); debug.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.detail.debug"].waitForExistence(timeout: 5))
        app.segmentedControls["debug.workspace"].buttons["测试"].tap()
        let retired = ["危险操作", "清空用户表情", "重启此面板", "App 工具", "重新播放启动动画"]
        let assertRetired = { [app] (place: String) in
            for title in retired {
                XCTAssertFalse(app.descendants(matching: .any)[title].exists,
                               "\(title) is still among the debug tools (\(place))")
            }
        }
        reach(app.buttons["发送当前预览"])
        assertRetired("first section")
        // The list is lazy: rows below the fold are not in the tree, and the
        // retired groups used to close the page. Its last row is the footer
        // of the last section.
        reach(app.staticTexts["ADC 模拟只在本机计算，不读取或修改面板。"])
        app.swipeUp()
        assertRetired("end of the page")

        openCategory("board")
        for title in ["重启此面板", "清空此面板的用户表情"] {
            let action = app.buttons[title]
            reach(action)
            XCTAssertFalse(action.isEnabled, "\(title) must stay gated while offline")
        }

        openCategory("application")
        let replay = app.buttons["重新播放启动动画"]
        reach(replay); replay.tap()
        // The boot replay is not a UIKit alert — it is `BootLoaderOverlay`,
        // a full-screen ZStack overlay (RootTabView.swift) marked
        // `.accessibilityAddTraits(.isModal)` (BootLoaderOverlay.swift),
        // which older toolchains surfaced as an alert but this one does not.
        // Wait on the overlay's own label instead, which flips from "页面
        // 加载中" to "页面加载完成" when its outro starts
        // (BootLoaderOverlay.swift).
        let bootOverlay = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ OR label == %@", "页面加载中", "页面加载完成"))
            .firstMatch
        XCTAssertTrue(bootOverlay.waitForExistence(timeout: 3))
        XCTAssertTrue(bootOverlay.waitForNonExistence(timeout: 12))
        XCTAssertTrue(app.descendants(matching: .any)["settings.detail.application"].exists)
    }

    /// Opens another Settings page: beside the page in two columns, behind
    /// the back button in one.
    private func openCategory(_ rawValue: String) {
        let row = app.buttons["settings.category.\(rawValue)"]
        if !row.exists {
            let duoReturn = app.buttons["settings.returnToMenu"]
            (duoReturn.exists ? duoReturn : app.navigationBars.buttons.firstMatch).tap()
        }
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        reach(row); row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.detail.\(rawValue)"].waitForExistence(timeout: 5))
    }
}
