import XCTest
@testable import RinaCore

final class BoardSelectionTests: XCTestCase {
    private let stage = EngagedStitch(id: UUID(), memberIDs: ["A", "B", "C"])
    private let wall = EngagedStitch(id: UUID(), memberIDs: ["X", "Y"])

    func testTickingAStitchMemberSelectsTheWholeStitchOnce() {
        let selection = BoardSelection(units: [.board("D"), .board("B"), .board("A")], stitches: [stage])
        XCTAssertEqual(selection.units, [.board("D"), .stitch(stage.id)])
    }

    func testDuplicateUnitsKeepTheirFirstPosition() {
        let selection = BoardSelection(
            units: [.stitch(wall.id), .board("D"), .board("X"), .board("D"), .stitch(wall.id)],
            stitches: [stage, wall]
        )
        XCTAssertEqual(selection.units, [.stitch(wall.id), .board("D")])
    }

    func testStitchThatIsNotEngagedIsDropped() {
        let selection = BoardSelection(units: [.stitch(stage.id), .board("D")], stitches: [wall])
        XCTAssertEqual(selection.units, [.board("D")])
    }

    func testExpandListsEachBoardOnceInUnitThenSlotOrder() {
        let selection = BoardSelection(units: [.board("D"), .stitch(stage.id), .board("E")], stitches: [stage])
        XCTAssertEqual(selection.expand(stitches: [stage]), ["D", "A", "B", "C", "E"])
        // The stitch was taken apart after the ticks were made.
        XCTAssertEqual(selection.expand(stitches: []), ["D", "E"])
        XCTAssertEqual(BoardSelection.empty.expand(stitches: [stage]), [])
    }

    func testReNormalisingFollowsStitchesFormedAndTakenApartLater() {
        let ticks = BoardSelection(units: [.board("X"), .board("D"), .board("Y")], stitches: [])
        XCTAssertEqual(ticks.units, [.board("X"), .board("D"), .board("Y")])

        let stitched = ticks.updated(from: [], to: [wall])
        XCTAssertEqual(stitched.units, [.stitch(wall.id), .board("D")])
        // Taken apart: the scope still covers the same boards.
        let apart = stitched.updated(from: [wall], to: [])
        XCTAssertEqual(apart.units, [.board("X"), .board("Y"), .board("D")])
        XCTAssertEqual(apart.expand(stitches: []), stitched.expand(stitches: [wall]))
    }

    func testTakingApartTheOnlySelectedStitchKeepsItsBoardsSelected() {
        let selection = BoardSelection(units: [.stitch(stage.id)], stitches: [stage, wall])
        XCTAssertEqual(selection.updated(from: [stage, wall], to: [wall]).units,
                       [.board("A"), .board("B"), .board("C")])
        // A member regrouped into another stitch follows it there.
        let regrouped = EngagedStitch(id: UUID(), memberIDs: ["C", "D"])
        XCTAssertEqual(selection.updated(from: [stage], to: [regrouped]).units,
                       [.board("A"), .board("B"), .stitch(regrouped.id)])
        // A stitch that only lost a member stays the selected unit.
        let smaller = EngagedStitch(id: stage.id, memberIDs: ["A", "C"])
        XCTAssertEqual(selection.updated(from: [stage], to: [smaller]).units, [.stitch(stage.id)])
    }

    func testStoredFormIsAUnitsArrayOfBoardOrStitchObjects() throws {
        let selection = BoardSelection(units: [.board("80B54EF48E09"), .stitch(stage.id)], stitches: [stage])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(selection)) as? [String: Any])
        let units = try XCTUnwrap(json["units"] as? [[String: String]])
        XCTAssertEqual(units, [["board": "80B54EF48E09"], ["stitch": stage.id.uuidString]])

        let stored = Data(#"{"units":[{"stitch":"\#(stage.id.uuidString)"},{"board":"D"}]}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(BoardSelection.self, from: stored).units,
                       [.stitch(stage.id), .board("D")])
    }

    func testUnknownStoredUnitFailsToDecodeInsteadOfBecomingSomethingElse() {
        let stored = Data(#"{"units":[{"group":"D"}]}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(BoardSelection.self, from: stored))
    }
}
