import XCTest
@testable import RinaCore

/// A1/A2/A8: the banner every page shows. Six pages (the five content
/// pages and the saved-face sheet, which is the control page's mode) times
/// the eleven states of the wording table.
final class ModeBannerTests: XCTestCase {
    private typealias B = PageModeStatus.Board

    /// One board per wording-table state.
    private let states: [(name: String, board: B)] = [
        ("idle", B(id: "A", name: "A", mode: .idle)),
        ("manual", B(id: "A", name: "A", mode: .manualFace)),
        ("firmware auto", B(id: "A", name: "A", mode: .auto, autoIntervalMs: 3000)),
        ("synced cycle", B(id: "A", name: "A", mode: .auto, isSyncedCycle: true)),
        ("text scroll", B(id: "A", name: "A", mode: .textScroll)),
        ("stitched", B(id: "A", name: "A", mode: .stitched(slot: 0, phase: .playing), stitchSize: 2)),
        ("lip sync", B(id: "A", name: "A", mode: .lipSync)),
        ("performance", B(id: "A", name: "A", mode: .performance)),
        ("video", B(id: "A", name: "A", mode: .video)),
        ("other device", B(id: "A", name: "A", mode: .observedTimeline)),
        ("offline", B(id: "A", name: "A", mode: .offline))
    ]

    private func expectedTone(page: ContentPage, board: B) -> ModeBanner.Tone {
        switch board.mode {
        case .offline: return .notConnected
        case .observedTimeline: return .lockedByOtherDevice
        default:
            return board.mode.modeGroup == page.modeGroup ? .neutral : .switchNeeded
        }
    }

    func testEveryPageTimesEveryStateHasAToneAndALine() {
        for page in ContentPage.allCases {
            for (name, board) in states {
                let banner = ModeBanner.resolve(page: page, boards: [board])
                XCTAssertEqual(banner.tone, expectedTone(page: page, board: board), "\(page) / \(name)")
                XCTAssertEqual(banner.lines.map(\.id), ["A"], "\(page) / \(name)")
                XCTAssertEqual(banner.lines.first?.activity,
                               BoardActivity(mode: board.mode, isSyncedCycle: board.isSyncedCycle,
                                             stitchSize: board.stitchSize, autoIntervalMs: board.autoIntervalMs))
            }
        }
    }

    func testTheSyncedCycleAndTheFirmwareAutoAreTwoActivities() {
        let synced = BoardActivity(mode: .auto, isSyncedCycle: true, stitchSize: nil, autoIntervalMs: 3000)
        let firmware = BoardActivity(mode: .auto, isSyncedCycle: false, stitchSize: nil, autoIntervalMs: 3000)
        XCTAssertEqual(synced, .syncedCycle(intervalMs: 3000))
        XCTAssertEqual(firmware, .firmwareAuto(intervalMs: 3000))
    }

    func testAnotherDevicesTimelineLocksEveryPageThatIsNotTheTextPage() {
        let banner = ModeBanner.resolve(page: .control, boards: [B(id: "A", name: "A", mode: .observedTimeline)])
        XCTAssertEqual(banner.tone, .lockedByOtherDevice)
        XCTAssertTrue(banner.takesOver)
        XCTAssertFalse(banner.leavesStitch)
    }

    func testOnTheTextPageAnotherDevicesTimelineIsLockedWithoutASwitchingLine() {
        let banner = ModeBanner.resolve(page: .text, boards: [B(id: "A", name: "A", mode: .observedTimeline)])
        XCTAssertEqual(banner.tone, .lockedByOtherDevice)
        XCTAssertFalse(banner.takesOver, "the text page has its own takeover control")
    }

    func testAStitchedBoardMeansTheSwitchLeavesTheStitch() {
        let banner = ModeBanner.resolve(page: .control, boards: [states[5].board])
        XCTAssertEqual(banner.tone, .switchNeeded)
        XCTAssertTrue(banner.leavesStitch)
        XCTAssertFalse(banner.takesOver)
    }

    func testBoardsInDifferentModesAreMixedWithOneLineEach() {
        let boards = [B(id: "A", name: "A", mode: .manualFace), B(id: "B", name: "B", mode: .textScroll)]
        let banner = ModeBanner.resolve(page: .control, boards: boards)
        XCTAssertEqual(banner.tone, .mixed)
        XCTAssertEqual(banner.lines.map(\.id), ["A", "B"])
        XCTAssertEqual(banner.lines.map(\.relation), [.own, .other])
        XCTAssertNil(banner.activity, "no one state describes the scope")
    }

    func testBoardsAllInThePagesModeStayNeutralEvenWhenTheirFaceStatesDiffer() {
        let boards = [B(id: "A", name: "A", mode: .idle), B(id: "B", name: "B", mode: .auto)]
        XCTAssertEqual(ModeBanner.resolve(page: .control, boards: boards).tone, .neutral)
    }

    func testBoardsInTheSamePageGroupThatDifferAreNeutralButEachListed() {
        let boards = [B(id: "A", name: "A", mode: .manualFace), B(id: "B", name: "B", mode: .auto)]
        let banner = ModeBanner.resolve(page: .control, boards: boards)
        XCTAssertEqual(banner.tone, .neutral)
        XCTAssertNil(banner.activity, "no board's state describes both")
        XCTAssertTrue(banner.listsEachBoard)
        let same = ModeBanner.resolve(page: .control, boards: [boards[0], B(id: "C", name: "C", mode: .manualFace)])
        XCTAssertEqual(same.activity, .manualFace)
        XCTAssertTrue(same.listsEachBoard, "several boards are listed whether or not they agree")
    }

    func testTwoBoardsInTheSameOtherModeAreNotMixed() {
        let boards = [B(id: "A", name: "A", mode: .textScroll), B(id: "B", name: "B", mode: .textScroll)]
        let banner = ModeBanner.resolve(page: .control, boards: boards)
        XCTAssertEqual(banner.tone, .switchNeeded)
        XCTAssertEqual(banner.activity, .textScroll)
        XCTAssertEqual(banner.switching.map(\.id), ["A", "B"])
    }

    func testAnOfflineMemberDoesNotMakeTheScopeMixed() {
        let boards = [B(id: "A", name: "A", mode: .textScroll), B(id: "B", name: "B", mode: .offline)]
        let banner = ModeBanner.resolve(page: .control, boards: boards)
        XCTAssertEqual(banner.tone, .switchNeeded)
        XCTAssertEqual(banner.lines.map(\.relation), [.other, .offline])
    }

    func testAConnectedBoardThatHasNotReportedIsReadingNotAMismatch() {
        XCTAssertEqual(ModeBanner.resolve(page: .text, boards: [B(id: "A", name: "A", mode: .unknown)]).tone, .reading)
    }

    func testNoBoardsIsNotConnected() {
        XCTAssertEqual(ModeBanner.resolve(page: .text, boards: []).tone, .notConnected)
    }

    func testTheRowsOfATargetDoNotChangeWhenABoardChangesMode() {
        typealias B = PageModeStatus.Board
        let modes: [OutputArbitration.BoardMode] = [.manualFace, .textScroll, .offline, .stitched(slot: 0, phase: .playing), .auto]
        for page in ContentPage.allCases {
            for mode in modes {
                let banner = ModeBanner.resolve(page: page, boards: [B(id: "A", name: "A", mode: .manualFace),
                                                                     B(id: "B", name: "B", mode: mode)])
                if banner.tone == .notConnected { continue }
                XCTAssertEqual(banner.lines.count, 2, "\(page) \(mode)")
                XCTAssertTrue(banner.listsEachBoard, "\(page) \(mode)")
            }
        }
    }

    func testEachBoardGetsALineWheneverSeveralAreInScopeWhateverTheirModes() {
        typealias B = PageModeStatus.Board
        let manual = B(id: "A", name: "A", mode: .manualFace)
        let manualB = B(id: "B", name: "B", mode: .manualFace)
        let text = B(id: "B", name: "B", mode: .textScroll)
        let away = B(id: "B", name: "B", mode: .offline)
        let stitched = B(id: "B", name: "B", mode: .stitched(slot: 1, phase: .playing), stitchSize: 2)
        XCTAssertFalse(ModeBanner.resolve(page: .control, boards: [manual]).listsEachBoard, "one board")
        XCTAssertTrue(ModeBanner.resolve(page: .control, boards: [manual, manualB]).listsEachBoard, "same mode")
        XCTAssertTrue(ModeBanner.resolve(page: .control, boards: [manual, text]).listsEachBoard, "mixed")
        XCTAssertTrue(ModeBanner.resolve(page: .control, boards: [manual, away]).listsEachBoard, "one away")
        XCTAssertTrue(ModeBanner.resolve(page: .control, boards: [manual, stitched]).listsEachBoard, "one stitched")
        XCTAssertFalse(ModeBanner.resolve(page: .control, boards: [away, away]).listsEachBoard, "none connected")
    }
}

/// A9: only the text page draws the boards of a group side by side.
final class PagePreviewKindTests: XCTestCase {
    func testOnlyTheTextPageWithAStitchedTargetIsSideBySide() {
        for page in ContentPage.allCases {
            XCTAssertEqual(PagePreviewKind.resolve(page: page, targetIsStitched: true),
                           page == .text ? .sideBySide : .single, "\(page), stitched target")
            XCTAssertEqual(PagePreviewKind.resolve(page: page, targetIsStitched: false), .single,
                           "\(page), single or mirror target")
        }
    }
}
