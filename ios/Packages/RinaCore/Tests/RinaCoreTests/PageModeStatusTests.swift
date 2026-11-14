import XCTest
@testable import RinaCore

/// R1: every page shows the mode of the boards it looks at, and a notice
/// when this page's action would switch one of them.
final class PageModeStatusTests: XCTestCase {
    private typealias S = PageModeStatus

    private func board(_ id: String, _ mode: OutputArbitration.BoardMode) -> S.Board {
        S.Board(id: id, name: "Board \(id)", mode: mode)
    }

    func testOneBoardInAnotherModeExposesItsModeAndAMismatchOnEveryPage() {
        for page in ContentPage.allCases {
            let other: OutputArbitration.BoardMode = page == .control ? .textScroll : .manualFace
            let status = S.resolve(page: page, boards: [board("A", other)])
            XCTAssertEqual(status.summary, .single, "\(page)")
            XCTAssertEqual(status.units.map(\.mode), [other])
            XCTAssertTrue(status.mismatch, "\(page)")
            XCTAssertEqual(status.switching.map(\.name), ["Board A"])
        }
    }

    func testBoardInThePagesOwnModeShowsItsModeWithoutMismatch() {
        let status = S.resolve(page: .control, boards: [board("A", .auto)])
        XCTAssertEqual(status.units.map(\.mode), [.auto])
        XCTAssertFalse(status.mismatch)
        XCTAssertEqual(S.resolve(page: .text, boards: [board("A", .syncedText)]).mismatch, false)
    }

    func testOfflineAndUnreadBoardsAreShownButNotAMismatch() {
        XCTAssertFalse(S.resolve(page: .text, boards: [board("A", .offline)]).mismatch)
        XCTAssertFalse(S.resolve(page: .text, boards: [board("A", .unknown)]).mismatch)
        XCTAssertEqual(S.resolve(page: .text, boards: [board("A", .offline)]).units.map(\.mode), [.offline])
    }

    func testSeveralUnitsInOneModeAreSameAndInDifferentModesAreMixed() {
        let same = S.resolve(page: .text, boards: [board("A", .manualFace), board("B", .manualFace)])
        XCTAssertEqual(same.summary, .same)
        XCTAssertEqual(same.switching.count, 2)
        let mixed = S.resolve(page: .text, boards: [board("A", .manualFace), board("B", .textScroll)])
        XCTAssertEqual(mixed.summary, .mixed)
        XCTAssertEqual(mixed.units.map(\.mode), [.manualFace, .textScroll], "each unit's mode is exposed")
        XCTAssertEqual(mixed.switching.map(\.id), ["A"])
        XCTAssertEqual(S.resolve(page: .text, boards: []).summary, .empty)
    }

    func testAStitchedSetIsOneUnitNamedAfterTheSet() {
        let stitch = EngagedStitch(id: UUID(), memberIDs: ["A", "B", "C"])
        let boards = (0..<3).map { board(["A", "B", "C"][$0], .stitched(slot: $0, phase: .standby)) }
        let status = S.resolve(page: .text, boards: boards, stitches: [(stitch, "Stage")])
        XCTAssertEqual(status.summary, .single)
        XCTAssertEqual(status.units.count, 1)
        XCTAssertEqual(status.units[0].name, "Stage")
        XCTAssertEqual(status.units[0].boardIDs, ["A", "B", "C"])
        XCTAssertTrue(status.units[0].isStitch)
    }

    func testAStitchWhoseFirstMemberIsOfflineTakesItsModeFromTheLinkedMembers() {
        let stitch = EngagedStitch(id: UUID(), memberIDs: ["A", "B", "C"])
        let boards = [board("A", .offline),
                      board("B", .stitched(slot: 1, phase: .standby)),
                      board("C", .stitched(slot: 2, phase: .standby))]
        let status = S.resolve(page: .text, boards: boards, stitches: [(stitch, "Stage")])
        XCTAssertEqual(status.units.count, 1)
        XCTAssertEqual(status.units[0].mode, .stitched(slot: 0, phase: .standby))
        let linked = S.resolve(page: .text, boards: [boards[1]])
        XCTAssertEqual(status.mismatch, linked.mismatch)
        XCTAssertEqual(status.units[0].willSwitch, linked.units[0].willSwitch)
    }

    func testAStitchWithAMemberOutOfScopeIsNotGrouped() {
        let stitch = EngagedStitch(id: UUID(), memberIDs: ["A", "B"])
        let status = S.resolve(page: .control, boards: [board("A", .idle)], stitches: [(stitch, "Stage")])
        XCTAssertEqual(status.units.map(\.isStitch), [false])
    }
}

/// A7: a stitch whose members are not all doing the same thing is "mixed",
/// not the first member's mode.
final class PageModeStatusMixedStitchTests: XCTestCase {
    private typealias S = PageModeStatus

    func testAStitchWhoseMembersDifferIsMixed() {
        let stitch = EngagedStitch(id: UUID(), memberIDs: ["A", "B"])
        let boards = [
            S.Board(id: "A", name: "A", mode: .stitched(slot: 0, phase: .playing), stitchSize: 2),
            S.Board(id: "B", name: "B", mode: .auto, autoIntervalMs: 3000)
        ]
        let status = S.resolve(page: .control, boards: boards, stitches: [(stitch, "Stage")])
        XCTAssertEqual(status.units.count, 1)
        XCTAssertTrue(status.units[0].isMixed)
    }

    func testAStitchWhoseMembersAgreeIsNotMixed() {
        let stitch = EngagedStitch(id: UUID(), memberIDs: ["A", "B"])
        let boards = (0..<2).map {
            S.Board(id: ["A", "B"][$0], name: "n", mode: .stitched(slot: $0, phase: .playing), stitchSize: 2)
        }
        XCTAssertFalse(S.resolve(page: .text, boards: boards, stitches: [(stitch, "Stage")]).units[0].isMixed)
    }

    func testTheSyncedCycleIsNotTheFirmwaresAuto() {
        let stitch = EngagedStitch(id: UUID(), memberIDs: ["A", "B"])
        let boards = [
            S.Board(id: "A", name: "A", mode: .auto, isSyncedCycle: true),
            S.Board(id: "B", name: "B", mode: .auto)
        ]
        XCTAssertTrue(S.resolve(page: .control, boards: boards, stitches: [(stitch, "S")]).units[0].isMixed)
    }
}
