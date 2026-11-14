import XCTest
import RinaCore
@testable import RinaBoard

/// F1: which group a board is labelled with, and how the label reads.
final class BoardGroupLabelTests: XCTestCase {
    private func group(_ name: String, _ ids: [String], mode: BoardGroup.Mode = .stitched) -> BoardGroup {
        BoardGroup(name: name, members: ids.map { .init(physicalBoardID: $0, displayName: $0) }, mode: mode)
    }

    func testTheTargetedGroupWinsOverAnEngagedOne() {
        let target = group("舞台", ["A", "B"]), engaged = group("大厅", ["A", "C"])
        let label = BoardGroupLabel.membership(ofBoard: "A", target: target, engaged: [engaged])
        XCTAssertEqual(label?.groupName, "舞台")
    }

    func testAnEngagedGroupLabelsABoardWhenNothingIsTargeted() {
        let label = BoardGroupLabel.membership(ofBoard: "C", target: nil, engaged: [group("大厅", ["A", "C"])])
        XCTAssertEqual(label?.groupName, "大厅")
        XCTAssertEqual(label?.slot, 2)
        XCTAssertEqual(label?.size, 2)
    }

    func testABoardInNeitherGroupHasNoLabel() {
        XCTAssertNil(BoardGroupLabel.membership(ofBoard: "Z", target: group("舞台", ["A"]), engaged: [group("大厅", ["B"])]))
    }

    func testABoardInTwoEngagedGroupsTakesTheFirst() {
        let label = BoardGroupLabel.membership(ofBoard: "A", target: nil, engaged: [group("一", ["A"]), group("二", ["A"])])
        XCTAssertEqual(label?.groupName, "一")
    }

    func testIdentityMatchIgnoresCase() {
        XCTAssertNotNil(BoardGroupLabel.membership(ofBoard: "aa", target: group("舞台", ["AA"]), engaged: []))
    }

    func testAStitchReadsWithPlaceAndSize() {
        let label = BoardGroupLabel(groupName: "Living room", slot: 1, size: 2, isStitched: true)
        XCTAssertEqual(label.text(boardName: "RinaBoard-48E09"), "RinaBoard-48E09 · Living room 1/2")
    }

    func testAMirrorReadsWithTheGroupOnly() {
        let label = BoardGroupLabel.membership(ofBoard: "A", target: group("Echo", ["A", "B"], mode: .mirror), engaged: [])
        XCTAssertEqual(label?.text(boardName: "Rina"), "Rina · Echo")
    }

    /// Settings places a board by its identity rules and hands over the slot.
    func testAMirrorGroupIsLabelledBySlotLookup() {
        let mirror = group("Echo", ["A", "B"], mode: .mirror), stitch = group("舞台", ["A"])
        let label = BoardGroupLabel.membership(groups: [mirror, stitch]) { $0.name == "Echo" ? 1 : nil }
        XCTAssertEqual(label?.text(boardName: "B"), "B · Echo")
        XCTAssertNil(BoardGroupLabel.membership(groups: [stitch]) { _ in nil })
    }
}
