import XCTest
@testable import RinaCore

final class PreviewPauseTests: XCTestCase {
    private typealias B = PageModeStatus.Board

    private func banner(_ page: ContentPage, _ boards: [B]) -> ModeBanner {
        ModeBanner.resolve(page: page, boards: boards)
    }

    func testPausedExactlyWhenTheNoticeShows() {
        let boards: [[B]] = [
            [B(id: "A", name: "A", mode: .idle)],
            [B(id: "A", name: "A", mode: .textScroll)],
            [B(id: "A", name: "A", mode: .video)],
            [B(id: "A", name: "A", mode: .observedTimeline)],
            [B(id: "A", name: "A", mode: .offline)],
            [B(id: "A", name: "A", mode: .textScroll), B(id: "B", name: "B", mode: .video)]
        ]
        for page in ContentPage.allCases where page != .control {
            for set in boards {
                let b = banner(page, set)
                XCTAssertEqual(PreviewPause.isPaused(page: page, banner: b), b.showsNotice, "\(page) \(set.map(\.mode))")
            }
        }
    }

    func testBoardInAnotherModePausesAndBoardInTheRightModeDoesNot() {
        XCTAssertTrue(PreviewPause.isPaused(page: .video, banner: banner(.video, [B(id: "A", name: "A", mode: .textScroll)])))
        XCTAssertFalse(PreviewPause.isPaused(page: .video, banner: banner(.video, [B(id: "A", name: "A", mode: .video)])))
        XCTAssertTrue(PreviewPause.isPaused(page: .lipSync, banner: banner(.lipSync, [B(id: "A", name: "A", mode: .observedTimeline)])))
    }

    func testControlDraftNeverPauses() {
        XCTAssertFalse(PreviewPause.isPaused(page: .control, banner: banner(.control, [B(id: "A", name: "A", mode: .video)])))
    }

    func testOnlyTheMemberNotInTheRightModeIsPaused() {
        let b = banner(.text, [B(id: "A", name: "A", mode: .textScroll),
                               B(id: "B", name: "B", mode: .video),
                               B(id: "C", name: "C", mode: .textScroll)])
        XCTAssertFalse(PreviewPause.isMemberPaused(banner: b, boardID: "A"))
        XCTAssertTrue(PreviewPause.isMemberPaused(banner: b, boardID: "B"))
        XCTAssertFalse(PreviewPause.isMemberPaused(banner: b, boardID: "C"))
        XCTAssertFalse(PreviewPause.isMemberPaused(banner: b, boardID: "unknown"))
    }

    func testMemberResumesWhenBackInMode() {
        let b = banner(.text, [B(id: "A", name: "A", mode: .textScroll), B(id: "B", name: "B", mode: .textScroll)])
        XCTAssertFalse(PreviewPause.isMemberPaused(banner: b, boardID: "B"))
    }

    func testHoldKeepsLastLiveValueWhilePaused() {
        var hold = PausedHold<Int>()
        XCTAssertEqual(hold.resolve(live: 1, paused: false), 1)
        XCTAssertEqual(hold.resolve(live: 2, paused: false), 2)
        XCTAssertEqual(hold.resolve(live: 3, paused: true), 2)
        XCTAssertEqual(hold.resolve(live: 4, paused: true), 2)
        XCTAssertEqual(hold.resolve(live: 5, paused: false), 5)
        var fresh = PausedHold<Int>()
        XCTAssertEqual(fresh.resolve(live: 9, paused: true), 9)
    }
}
