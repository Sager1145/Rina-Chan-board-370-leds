import XCTest
@testable import RinaCore

/// The four states the old `controlTarget.groupID` key can be in
/// (design 4.3), plus the value shadow-written back for a downgrade.
final class SelectionMigrationTests: XCTestCase {
    private let stitched = SelectionMigration.LegacyGroup(id: UUID(), isStitched: true, memberIDs: ["A", "B"])
    private let mirror = SelectionMigration.LegacyGroup(id: UUID(), isStitched: false, memberIDs: ["B", "C", "A"])
    private var groups: [SelectionMigration.LegacyGroup] { [stitched, mirror] }

    func testStitchedGroupTargetBecomesAnEngagedStitchSelectedAsOneUnit() {
        let result = SelectionMigration.migrate(
            legacyTarget: stitched.id.uuidString, groups: groups, lastBoardID: "A"
        )
        XCTAssertEqual(result.engagedStitchIDs, [stitched.id])
        XCTAssertEqual(result.selection.units, [.stitch(stitched.id)])
        let stitch = EngagedStitch(id: stitched.id, memberIDs: stitched.memberIDs)
        XCTAssertEqual(result.selection.expand(stitches: [stitch]), ["A", "B"])
    }

    func testMirrorGroupTargetSelectsItsMembersInSlotOrderAndEngagesNothing() {
        let result = SelectionMigration.migrate(
            legacyTarget: mirror.id.uuidString, groups: groups, lastBoardID: "A"
        )
        XCTAssertEqual(result.engagedStitchIDs, [])
        XCTAssertEqual(result.selection.units, [.board("B"), .board("C"), .board("A")])
    }

    func testEmptyTargetSelectsTheLastCurrentBoard() {
        let result = SelectionMigration.migrate(legacyTarget: "", groups: groups, lastBoardID: "C")
        XCTAssertEqual(result.engagedStitchIDs, [])
        XCTAssertEqual(result.selection.units, [.board("C")])
    }

    func testTargetNamingADeletedGroupSelectsTheLastCurrentBoard() {
        let result = SelectionMigration.migrate(
            legacyTarget: UUID().uuidString, groups: groups, lastBoardID: "C"
        )
        XCTAssertEqual(result.engagedStitchIDs, [])
        XCTAssertEqual(result.selection.units, [.board("C")])
    }

    func testNoGroupTargetAndNoLastBoardSelectsNothing() {
        for target in ["", UUID().uuidString, "not-a-uuid"] {
            let result = SelectionMigration.migrate(legacyTarget: target, groups: groups, lastBoardID: nil)
            XCTAssertEqual(result, .init(selection: .empty, engagedStitchIDs: []))
        }
    }

    func testMigratingIsRepeatable() {
        for target in [stitched.id.uuidString, mirror.id.uuidString, ""] {
            XCTAssertEqual(
                SelectionMigration.migrate(legacyTarget: target, groups: groups, lastBoardID: "A"),
                SelectionMigration.migrate(legacyTarget: target, groups: groups, lastBoardID: "A")
            )
        }
    }

    /// The old key keeps being written so a downgrade lands somewhere
    /// sensible: a single stitch round-trips, anything else reads as
    /// "single board".
    func testShadowWrittenLegacyTarget() {
        let fromStitched = SelectionMigration.migrate(
            legacyTarget: stitched.id.uuidString, groups: groups, lastBoardID: nil
        )
        XCTAssertEqual(SelectionMigration.legacyTarget(for: fromStitched.selection), stitched.id.uuidString)

        let fromMirror = SelectionMigration.migrate(
            legacyTarget: mirror.id.uuidString, groups: groups, lastBoardID: nil
        )
        XCTAssertEqual(SelectionMigration.legacyTarget(for: fromMirror.selection), "")
        XCTAssertEqual(SelectionMigration.legacyTarget(for: .empty), "")

        let stitch = EngagedStitch(id: stitched.id, memberIDs: stitched.memberIDs)
        let mixed = BoardSelection(units: [.stitch(stitched.id), .board("C")], stitches: [stitch])
        XCTAssertEqual(SelectionMigration.legacyTarget(for: mixed), "")
    }
}
