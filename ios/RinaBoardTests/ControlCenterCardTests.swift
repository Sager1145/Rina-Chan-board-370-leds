import SwiftUI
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

    // MARK: One line per board

    @MainActor
    func testABoardInAGroupIsOneLineOfNameWithTheGroupAndPlaceUnderIt() {
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let group = store.create(name: "Test")
        store.setMode(id: group.id, mode: .stitched)
        let p1 = FakeBoardIdentity.uuid("P1"), p2 = FakeBoardIdentity.uuid("P2")
        let p3 = FakeBoardIdentity.uuid("P3"), q9 = FakeBoardIdentity.uuid("Q9")
        for id in [p1, p2, p3] {
            XCTAssertNoThrow(try store.addMember(groupID: group.id, member: .init(physicalBoardID: id, displayName: id)))
        }
        let targeted = store.groups[0]
        let rows = [ControlTargetBoardRow(id: "a", records: [KnownBoard(id: "a", name: "Test board 1", physicalBoardID: p1)], sessionID: nil),
                    ControlTargetBoardRow(id: "b", records: [KnownBoard(id: "b", name: "Test board 2", physicalBoardID: p2)], sessionID: nil),
                    ControlTargetBoardRow(id: "z", records: [KnownBoard(id: "z", name: "Other", physicalBoardID: q9)], sessionID: nil)]
        let names = ["a": "Test board 1", "b": "Test board 2", "z": "Other"]
        let entries = ControlTargetSwitcher.entries(rows: rows, groups: [targeted], checked: .group(group.id),
                                                    labelGroups: [targeted])
        let list = BoardSwitchList.rows(entries: entries, isBoardOnline: { _ in true }, boardName: { names[$0] })
        // Every saved board is a line, its title only the name.
        XCTAssertEqual(list.boards.map(\.title), ["Test board 1", "Test board 2", "Other"])
        XCTAssertEqual(list.boards.map(\.membership), ["Test 1/3", "Test 2/3", nil])
        XCTAssertEqual(list.boards.map(\.subtitle), ["Test 1/3", "Test 2/3", nil])
        XCTAssertEqual(list.groups.map(\.title), ["Test"])
    }

    func testSplitKeepsATitleThatDoesNotStartWithTheName() {
        XCTAssertEqual(BoardSwitchList.split("A · G 1/2", name: "A").title, "A")
        XCTAssertEqual(BoardSwitchList.split("A · G 1/2", name: "A").membership, "G 1/2")
        XCTAssertEqual(BoardSwitchList.split("A", name: "A").membership, nil)
        XCTAssertEqual(BoardSwitchList.split("G · A", name: "A").title, "G · A")
        XCTAssertEqual(BoardSwitchList.split("A", name: nil).title, "A")
    }

    func testAnOfflineBoardInAGroupSaysBothUnderItsName() {
        let entries = [entry(.board("a"), "A · G 1/2")]
        let list = BoardSwitchList.rows(entries: entries, isBoardOnline: { _ in false }, boardName: { _ in "A" })
        XCTAssertEqual(list.boards[0].subtitle, "G 1/2 · " + String(localized: "未连接"))
    }

    // MARK: Row actions

    @MainActor
    private func height(of view: some View, width: CGFloat = 320) -> CGSize {
        let host = UIHostingController(rootView: view)
        return host.sizeThatFits(in: CGSize(width: width, height: .infinity))
    }

    func testARowActionsHitAreaIsAtLeastTheStandardTapTarget() {
        XCTAssertEqual(RowActionButton.minimumSize, AppLayout.minimumTapTarget)
        let small = RowActionButton.hitSize(for: CGSize(width: 28, height: 20))
        XCTAssertEqual(small, CGSize(width: AppLayout.minimumTapTarget, height: AppLayout.minimumTapTarget))
        let large = RowActionButton.hitSize(for: CGSize(width: 90, height: 60))
        XCTAssertEqual(large, CGSize(width: 90, height: 60))
    }

    /// Only the hit area is standard size: a row holding the button is as tall
    /// as the same row without it, so a row whose button comes and goes does
    /// not change height.
    @MainActor
    func testARowActionAddsNoHeightToItsRow() {
        let text = height(of: Text("连接").fixedSize())
        let button = height(of: RowActionButton("连接") {})
        XCTAssertEqual(button.height, text.height, accuracy: 0.5)
        XCTAssertLessThan(button.height, AppLayout.minimumTapTarget)
        func row(contentHeight: CGFloat, withButton: Bool) -> CGFloat {
            height(of: HStack(spacing: 8) {
                Color.clear.frame(height: contentHeight)
                if withButton { RowActionButton("连接") {} }
            }).height
        }
        // A row is never shorter than its own text: the label is 20 pt on the
        // phone and 21 pt in the Mac's text size.
        for content in [text.height, 60] {
            XCTAssertEqual(row(contentHeight: content, withButton: true),
                           row(contentHeight: content, withButton: false), accuracy: 0.5)
        }
    }
}
