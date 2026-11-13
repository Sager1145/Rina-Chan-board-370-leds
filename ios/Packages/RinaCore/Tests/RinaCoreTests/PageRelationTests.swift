import XCTest
@testable import RinaCore

/// Section 3.10 of the global multi-board design: the mode groups, the
/// "page × what the board is doing" table (one test per row, every page in
/// it), and the summary of a whole scope.
final class PageRelationTests: XCTestCase {
    private typealias Mode = OutputArbitration.BoardMode
    private typealias Access = PageRelation.Access

    /// The table's columns, in its order.
    private let pages: [ContentPage] = [.control, .text, .lipSync, .performance, .video]

    /// One row of the table: what each page's main action is for a board in
    /// `mode`.
    private func assertRow(_ mode: Mode, _ expected: [Access], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(pages.map { PageRelation.access(to: mode, from: $0) }, expected, "\(mode)", file: file, line: line)
    }

    // MARK: Mode groups

    func testEveryOutputStateBelongsToOneModeGroup() {
        let groups: [(Mode, ModeGroup?)] = [
            (.idle, .face), (.manualFace, .face), (.auto, .face), (.liveStream, .face),
            (.textScroll, .text), (.syncedText, .text), (.observedTimeline, .text),
            (.stitched(slot: 0, phase: .preparing), .text), (.stitched(slot: 0, phase: .playing), .text),
            (.stitched(slot: 0, phase: .paused), .text),
            // A stitch that is not scrolling has no mode of its own.
            (.stitched(slot: 0, phase: .standby), .face), (.stitched(slot: 0, phase: .ended), .face),
            (.lipSync, .lipSync), (.performance, .performance), (.video, .video), (.debug, .debug),
            (.unknown, nil), (.offline, nil),
        ]
        for (mode, group) in groups {
            XCTAssertEqual(mode.modeGroup, group, "\(mode)")
        }
    }

    func testEachPagePutsBoardsIntoItsOwnModeGroup() {
        XCTAssertEqual(pages.map(\.modeGroup), [.face, .text, .lipSync, .performance, .video])
        let contents: [(OutputArbitration.Content, ModeGroup)] = [
            (.face, .face), (.faceStep, .face), (.auto, .face), (.liveStream, .face), (.text, .text),
            (.lipSync, .lipSync), (.performance, .performance), (.video, .video), (.debug, .debug),
        ]
        for (content, group) in contents {
            XCTAssertEqual(content.modeGroup, group, "\(content)")
        }
    }

    // MARK: Page × what the board is doing

    func testIdleOrManualFace() {
        assertRow(.idle, [.direct, .modeSwitch, .modeSwitch, .modeSwitch, .modeSwitch])
        assertRow(.manualFace, [.direct, .modeSwitch, .modeSwitch, .modeSwitch, .modeSwitch])
    }

    func testAutoCycle() {
        assertRow(.auto, [.direct, .modeSwitch, .modeSwitch, .modeSwitch, .modeSwitch])
    }

    func testLivePreview() {
        assertRow(.liveStream, [.direct, .modeSwitch, .modeSwitch, .modeSwitch, .modeSwitch])
    }

    func testSingleBoardOrSyncedText() {
        assertRow(.textScroll, [.modeSwitch, .direct, .modeSwitch, .modeSwitch, .modeSwitch])
        assertRow(.syncedText, [.modeSwitch, .direct, .modeSwitch, .modeSwitch, .modeSwitch])
    }

    func testStitchMemberPreparingPlayingOrPaused() {
        for phase in [OutputArbitration.StitchPhase.preparing, .playing, .paused] {
            // The stitch confirmation, never a mode-switch one on top.
            assertRow(.stitched(slot: 1, phase: phase),
                      [.stitchConfirm, .direct, .stitchConfirm, .stitchConfirm, .stitchConfirm])
        }
    }

    func testStitchStandingByOrEndedGoesByWhatItShows() {
        for phase in [OutputArbitration.StitchPhase.standby, .ended] {
            assertRow(.stitched(slot: 1, phase: phase), [.direct, .modeSwitch, .modeSwitch, .modeSwitch, .modeSwitch])
        }
    }

    func testLipSync() {
        assertRow(.lipSync, [.modeSwitch, .modeSwitch, .direct, .modeSwitch, .modeSwitch])
    }

    func testPerformance() {
        assertRow(.performance, [.modeSwitch, .modeSwitch, .modeSwitch, .direct, .modeSwitch])
    }

    func testVideo() {
        assertRow(.video, [.modeSwitch, .modeSwitch, .modeSwitch, .modeSwitch, .direct])
    }

    func testDrivenByAnotherDeviceFollowsTheRowOfItsMode() {
        // A scroll: the text page's own mode, protected everywhere else.
        assertRow(.observedTimeline, [.stitchConfirm, .direct, .stitchConfirm, .stitchConfirm, .stitchConfirm])
    }

    func testDebugOutputIsNoContentPagesMode() {
        assertRow(.debug, [.modeSwitch, .modeSwitch, .modeSwitch, .modeSwitch, .modeSwitch])
    }

    func testOffline() {
        assertRow(.offline, Array(repeating: .unavailable, count: 5))
    }

    func testStillReading() {
        assertRow(.unknown, Array(repeating: .unavailable, count: 5))
    }

    // MARK: Scope summary

    func testRelationOfEachBoardKeepsScopeOrderAndItsMode() {
        let resolved = PageRelation.resolve(page: .text, boards: [
            ("B", .manualFace), ("D", .lipSync), ("E", .textScroll), ("F", .offline), ("G", .unknown),
        ])
        XCTAssertEqual(resolved.boards.map(\.id), ["B", "D", "E", "F", "G"])
        XCTAssertEqual(resolved.boards.map(\.relation),
                       [.other(.manualFace), .other(.lipSync), .own, .offline, .unknown])
        XCTAssertEqual(resolved.own, ["E"])
        XCTAssertEqual(resolved.switching.map(\.id), ["B", "D"])
    }

    func testSummaryOfTheScope() {
        func summary(_ modes: [Mode], on page: ContentPage = .text) -> PageRelation.Summary {
            PageRelation.resolve(page: page, boards: modes.enumerated().map { ("\($0.offset)", $0.element) }).summary
        }
        XCTAssertEqual(summary([.textScroll, .syncedText]), .allOwn)
        XCTAssertEqual(summary([.manualFace, .lipSync]), .allOther)
        XCTAssertEqual(summary([.manualFace, .textScroll]), .mixed)
        XCTAssertEqual(summary([.offline, .offline]), .allOffline)
        XCTAssertEqual(summary([]), .allOffline)
        // A board that is away says nothing about the ones that are here.
        XCTAssertEqual(summary([.textScroll, .offline]), .allOwn)
        XCTAssertEqual(summary([.video, .offline]), .allOther)
        // Until every connected board has reported, nothing is concluded.
        XCTAssertEqual(summary([.textScroll, .unknown]), .reading)
        XCTAssertEqual(summary([.unknown, .offline]), .reading)
        // The same boards are another page's own.
        XCTAssertEqual(summary([.manualFace, .auto], on: .control), .allOwn)
    }
}
