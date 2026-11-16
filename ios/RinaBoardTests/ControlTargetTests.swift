import Foundation
import XCTest
import RinaCore
@testable import RinaBoard

/// The rows of the "控制对象" menu: saved records that reach the same board
/// share one row.
@MainActor
final class ControlTargetTests: XCTestCase {
    func testBoardRowsMergeRecordsResolvedToTheSameSessionAndPreferFirstRecord() {
        let sharedSessionID = UUID()
        let bluetooth = KnownBoard(id: "ble", name: "客厅板", preferredTransport: "bluetooth")
        let wifi = KnownBoard(id: "wifi", name: "客厅板 Wi-Fi", preferredTransport: "wifi")
        let bedroom = KnownBoard(id: "bedroom", name: "卧室板", preferredTransport: "bluetooth")

        let rows = ControlTargetBoardRows.make(boards: [bluetooth, wifi, bedroom]) { id in
            id == "ble" || id == "wifi" ? sharedSessionID : nil
        }

        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].id, bluetooth.id)
        XCTAssertEqual(rows[0].records.map(\.id), [bluetooth.id, wifi.id])
        XCTAssertEqual(rows[0].preferredBoard, bluetooth)
        XCTAssertEqual(rows[1].records, [bedroom])
    }

    func testDisconnectedActiveSessionKeepsItsSavedBoardRowSelected() {
        let activeSessionID = UUID()
        let first = KnownBoard(id: "ble", name: "客厅板", preferredTransport: "bluetooth")
        let alias = KnownBoard(id: "wifi", name: "客厅板 Wi-Fi", preferredTransport: "wifi")
        let rows = ControlTargetBoardRows.make(boards: [first, alias]) { _ in activeSessionID }

        let selected = ControlTargetBoardRows.selectedRowID(
            in: rows,
            activeSessionID: activeSessionID,
            currentBoardID: nil
        )

        XCTAssertEqual(selected, first.id)
    }

    func testLiveAliasSelectsMergedPreferredBoardRow() {
        let sharedSessionID = UUID()
        let first = KnownBoard(id: "ble", name: "客厅板", preferredTransport: "bluetooth")
        let alias = KnownBoard(id: "wifi", name: "客厅板 Wi-Fi", preferredTransport: "wifi")
        let rows = ControlTargetBoardRows.make(boards: [first, alias]) { _ in sharedSessionID }

        let selected = ControlTargetBoardRows.selectedRowID(
            in: rows,
            activeSessionID: nil,
            currentBoardID: alias.id
        )

        XCTAssertEqual(selected, first.id)
    }

    /// A connected board whose saved record has another id (here the physical
    /// board's) is that record's row, not an extra unsaved line.
    func testConnectedBoardWithASavedRecordOfTheSamePhysicalBoardIsNotListedTwice() async {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        await rig.boards.connect("AAAA")
        rig.look(at: "AAAA")
        XCTAssertEqual(rig.targetSwitcher.entries.filter { $0.choice == .currentSingle }.count, 1,
                       "an unsaved connected board is one line")

        rig.knownBoards.upsert(KnownBoard(id: "saved-a", name: "Saved A", preferredTransport: "wifi",
                                          physicalBoardID: FakeBoardIdentity.uuid("AAAA")))
        XCTAssertTrue(rig.targetSwitcher.entries.filter { $0.choice == .currentSingle }.isEmpty)
        XCTAssertEqual(rig.targetSwitcher.entries.filter { $0.title == "Saved A" }.count, 1)
    }
}
