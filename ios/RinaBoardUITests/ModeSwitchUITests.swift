import XCTest

#if targetEnvironment(simulator)
/// Step 6a of the global multi-board design, on the real app: the text page
/// looking at a board that shows a face says so, writes nothing, and sends
/// only once the mode switch is confirmed. With one known board the
/// labelled button is the confirmation.
///
/// The boards are the local protocol emulators
/// (`tools/run_simulator_group_boards.py`), which log every command and
/// frame they receive; "nothing was written" is read from those logs.
/// Skipped when they are not running.
@MainActor
final class ModeSwitchUITests: XCTestCase {
    private var logDirectory: String {
        ProcessInfo.processInfo.environment["RINA_EMU_LOG_DIR"] ?? "/tmp"
    }

    /// The commands and frames emulated board `index` has received that
    /// could change what it shows: everything but reads and the handshake.
    private func writes(board index: Int) throws -> [String] {
        let log = try String(contentsOfFile: "\(logDirectory)/rina-simulator-board-\(index).log", encoding: .utf8)
        let reads = ["get_", "subscribe", "clock_sample", "identify"]
        return log.split(separator: "\n").map(String.init).filter { line in
            if line.contains(" SET_FRAME ") { return true }
            guard line.contains(" CMD ") else { return false }
            return !reads.contains { line.contains("'cmd': '\($0)") }
        }
    }

    private func launch(boards: Int, tab: String = "text") throws -> XCUIApplication {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: "\(logDirectory)/rina-simulator-board-1.log"),
                          "Run tools/run_simulator_group_boards.py first")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-initialTab", tab,
            "-disableStarAnimation", "YES", "-seedTestGroups", "YES", "-connectTestBoards", "YES",
            "-testBoardPort", "15370", "-testBoardCount", "\(boards)", "-testControlTarget", "single",
            "-playTestGroup", "NO",
        ]
        app.launch()
        return app
    }

    func testTextPageOverABoardShowingAFaceSendsOnlyAfterTheConfirmation() throws {
        let app = try launch(boards: 2)
        defer { app.terminate() }
        let card = app.descendants(matching: .any)["board.stateCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 20), "the state card never appeared")
        let modeLine = app.descendants(matching: .any)["board.modeLine"]
        XCTAssertTrue(modeLine.exists, "the mode is always shown")
        let switchButton = app.buttons["board.stateCard.switch"]
        XCTAssertTrue(switchButton.label.hasSuffix("…"), "a confirmation follows: \(switchButton.label)")
        let before = try writes(board: 1)
        let otherBefore = try writes(board: 2)

        // Asking writes nothing; neither does declining.
        switchButton.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "the mode-switch confirmation never appeared")
        XCTAssertTrue(alert.label.contains("Test board 1"), alert.label)
        XCTAssertEqual(try writes(board: 1), before)
        alert.buttons["取消"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertTrue(card.exists, "declined: the board still shows its face")
        sleep(1)
        XCTAssertEqual(try writes(board: 1), before)

        // Confirmed: the text is sent, and the card goes with the old mode.
        switchButton.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["切换并发送"].tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 20), "the board never left the other mode")
        XCTAssertTrue(modeLine.exists, "the mode stays shown once the notice is gone")
        XCTAssertGreaterThan(try writes(board: 1).count, before.count)
        XCTAssertEqual(try writes(board: 2), otherBefore, "the board out of scope was written nothing")
    }

    /// R1: the mode of the selected board is on every page, with or without
    /// a notice (so the line is checked, not the card).
    func testEveryContentPageShowsTheSelectedBoardsMode() throws {
        for tab in ["control", "text", "lipSync", "presetLive"] {
            let app = try launch(boards: 1, tab: tab)
            let modeLine = app.descendants(matching: .any)["board.modeLine"]
            XCTAssertTrue(modeLine.waitForExistence(timeout: 20), "\(tab) shows no mode line")
            app.terminate()
        }
    }

    /// A1: the board's state is on every content page, in every state, not
    /// only while a board is in another mode. In one column it is the page's
    /// banner; beside the control centre (iPad, wide Mac window) the control
    /// centre states it, and the page's banner then shows only a notice.
    func testEveryContentPageShowsTheModeBanner() throws {
        for tab in ["control", "text", "lipSync", "presetLive"] {
            let app = try launch(boards: 1, tab: tab)
            let banner = app.descendants(matching: .any)["board.banner"]
            let modeLine = app.descendants(matching: .any)["board.modeLine"]
            let shown = banner.waitForExistence(timeout: 20) || modeLine.waitForExistence(timeout: 5)
            XCTAssertTrue(shown, "\(tab) shows neither the mode banner nor the control centre's mode line")
            app.terminate()
        }
    }

    /// A10: 同步 is in the first row of the expression page and only reads:
    /// neither emulated board is written anything.
    func testTheSyncButtonOnlyReadsFromTheBoards() throws {
        let app = try launch(boards: 2, tab: "control")
        defer { app.terminate() }
        let sync = app.buttons["control.sync"]
        XCTAssertTrue(sync.waitForExistence(timeout: 20), "no 同步 button")
        XCTAssertTrue(app.buttons["control.sync"].isHittable)
        let before = try [1, 2].map { try writes(board: $0) }
        sync.tap()
        sleep(2)
        XCTAssertEqual(try [1, 2].map { try writes(board: $0) }, before, "同步 wrote to a board")
    }

    func testWithOneConnectedBoardTheLabelledButtonSwitchesWithoutADialog() throws {
        let app = try launch(boards: 1)
        defer { app.terminate() }
        let card = app.descendants(matching: .any)["board.stateCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 20), "the state card never appeared")
        let switchButton = app.buttons["board.stateCard.switch"]
        XCTAssertFalse(switchButton.label.hasSuffix("…"), "one connected board: no dialog follows")

        switchButton.tap()
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2), "one connected board: no dialog")
        XCTAssertTrue(card.waitForNonExistence(timeout: 20), "the text was never sent")
    }
}
#endif
