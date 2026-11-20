import XCTest
import RinaCore
@testable import RinaBoard

final class ControlCenterCardTests: XCTestCase {
    func testTheSheetHasACollapsedAHalfAndAFullStop() {
        let detents = ControlCenterCardStop.detents(availableHeight: 800)
        XCTAssertEqual(detents.distinctStops.map(ControlCenterCardStop.init), [.collapsed, .half, .full])
        XCTAssertEqual(ControlCenterCardStop.collapsed.height(in: 800), ControlCenterCardStop.collapsedHeight)
        XCTAssertEqual(ControlCenterCardStop.half.height(in: 800), 400)
        XCTAssertEqual(ControlCenterCardStop.full.height(in: 800), 800)
    }

    func testTheCollapsedSheetIsTheGrabberAndOneRowOfFullSizeButtons() {
        XCTAssertEqual(ControlCenterCardStop.collapsedHeight,
                       ControlCenterCardStop.grabberHeight + AppLayout.minimumTapTarget + 8)
        // The page's clearance reads the collapsed height without a page height.
        XCTAssertEqual(ControlCenterCardStop.collapsed.height(in: .infinity), ControlCenterCardStop.collapsedHeight)
    }

    func testResizingNeverLetsTheSheetExtendPastThePage() {
        for availableHeight in [CGFloat(60), 200, 600, 900] {
            for stop in ControlCenterCardStop.allCases {
                XCTAssertLessThanOrEqual(stop.height(in: availableHeight), availableHeight)
                XCTAssertGreaterThan(stop.height(in: availableHeight), 0)
            }
        }
    }

    func testStopsConvertBothWays() {
        for stop in ControlCenterCardStop.allCases {
            XCTAssertEqual(ControlCenterCardStop(stop.sheetStop), stop)
        }
    }

    // MARK: Board-switch list

    private func entry(_ choice: ControlTargetChoice, _ title: String, checked: Bool = false,
                       detail: String? = nil) -> ControlTargetEntry {
        ControlTargetEntry(choice: choice, title: title, isChecked: checked, shortcutNumber: nil, detail: detail)
    }

    func testTheListShowsBoardsThenGroupsWithTheMenuEntriesOwnTitles() {
        let group = UUID()
        let entries = [
            entry(.board("a"), "Rina A · Stage 1/2", checked: true),
            entry(.board("b"), "Rina B"),
            entry(.group(group), "Stage", detail: "Stitch")
        ]
        let rows = BoardSwitchList.rows(entries: entries) { $0 == "a" }
        XCTAssertEqual(rows.boards.map(\.title), ["Rina A · Stage 1/2", "Rina B"])
        XCTAssertEqual(rows.boards.map(\.isChecked), [true, false])
        XCTAssertEqual(rows.groups.map(\.title), ["Stage"])
        XCTAssertEqual(rows.groups.first?.runMode, "Stitch")
    }

    func testOnlySavedBoardsWithoutAConnectionAreMarkedOffline() {
        let group = UUID()
        let entries = [
            entry(.board("online"), "On"),
            entry(.board("offline"), "Off"),
            entry(.currentSingle, "Unsaved", checked: true),
            entry(.group(group), "Stage", detail: "Synced")
        ]
        let rows = BoardSwitchList.rows(entries: entries) { $0 == "online" }
        XCTAssertEqual(rows.boards.map(\.isOffline), [false, true, false])
        XCTAssertEqual(rows.groups.map(\.isOffline), [false])
        XCTAssertEqual(rows.boards.map(\.choice), [.board("online"), .board("offline"), .currentSingle])
    }

    func testALineNamesAGroupsRunModeAndMarksAnOfflineBoard() {
        let entries = [
            entry(.board("on"), "Rina A"),
            entry(.board("off"), "Rina B"),
            entry(.group(UUID()), "Stage", detail: "Stitch")
        ]
        let rows = BoardSwitchList.rows(entries: entries) { $0 == "on" }
        XCTAssertNil(rows.boards[0].subtitle)
        XCTAssertEqual(rows.boards[1].subtitle, String(localized: "未连接"))
        XCTAssertEqual(rows.groups[0].subtitle, "Stitch")
    }

    func testAnEmptyListHasNoLines() {
        let rows = BoardSwitchList.rows(entries: []) { _ in true }
        XCTAssertTrue(rows.boards.isEmpty)
        XCTAssertTrue(rows.groups.isEmpty)
    }
}
