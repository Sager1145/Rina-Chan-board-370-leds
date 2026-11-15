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
        for page in ContentPage.allCases {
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

    func testControlDraftNeverPausesButOnBoardPreviewDoes() {
        let b = banner(.control, [B(id: "A", name: "A", mode: .video)])
        XCTAssertTrue(b.showsNotice)
        XCTAssertFalse(PreviewPause.isDraftPaused(page: .control, banner: b))
        XCTAssertTrue(PreviewPause.isPaused(page: .control, banner: b))
        let v = banner(.video, [B(id: "A", name: "A", mode: .textScroll)])
        XCTAssertTrue(PreviewPause.isDraftPaused(page: .video, banner: v))
    }

    func testOtherDeviceRunPausesEveryMember() {
        let b = banner(.text, [B(id: "A", name: "A", mode: .observedTimeline), B(id: "B", name: "B", mode: .observedTimeline)])
        XCTAssertEqual(b.tone, .lockedByOtherDevice)
        XCTAssertTrue(PreviewPause.isMemberPaused(banner: b, boardID: "A"))
        XCTAssertTrue(PreviewPause.isMemberPaused(banner: b, boardID: "B"))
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

    func testSomeMembersOutOfModeGetOnlyTheirOwnTileNotice() {
        let b = banner(.text, [B(id: "A", name: "A", mode: .textScroll),
                               B(id: "B", name: "B", mode: .video),
                               B(id: "C", name: "C", mode: .offline)])
        XCTAssertEqual(GroupPreviewNotice.resolve(banner: b), .perTile)
        XCTAssertFalse(GroupPreviewNotice.showsTileNotice(banner: b, boardID: "A"))
        XCTAssertTrue(GroupPreviewNotice.showsTileNotice(banner: b, boardID: "B"))
        XCTAssertFalse(GroupPreviewNotice.showsTileNotice(banner: b, boardID: "C"))
    }

    func testAPreviewThatDrawsOneTileNeverUsesAPerTileNotice() {
        // Mirror group A+B: A in text mode, B in video; only A's tile is drawn.
        let b = banner(.text, [B(id: "A", name: "A", mode: .textScroll), B(id: "B", name: "B", mode: .video)])
        XCTAssertEqual(GroupPreviewNotice.resolve(banner: b), .perTile)
        XCTAssertEqual(GroupPreviewNotice.resolve(banner: b, drawsOneTile: true), .wholePreview)
        for id in ["A", "B"] {
            XCTAssertFalse(GroupPreviewNotice.showsTileNotice(banner: b, boardID: id, drawsOneTile: true))
        }
        let own = banner(.text, [B(id: "A", name: "A", mode: .textScroll), B(id: "B", name: "B", mode: .textScroll)])
        XCTAssertEqual(GroupPreviewNotice.resolve(banner: own, drawsOneTile: true), GroupPreviewNotice.none)
    }

    func testEveryConnectedMemberOutOfModeIsAWholePreviewNotice() {
        let same = banner(.text, [B(id: "A", name: "A", mode: .video), B(id: "B", name: "B", mode: .video),
                                  B(id: "C", name: "C", mode: .offline)])
        XCTAssertEqual(GroupPreviewNotice.resolve(banner: same), .wholePreview)
        let mixed = banner(.text, [B(id: "A", name: "A", mode: .video), B(id: "B", name: "B", mode: .lipSync)])
        XCTAssertEqual(GroupPreviewNotice.resolve(banner: mixed), .wholePreview)
        for id in ["A", "B"] {
            XCTAssertTrue(PreviewPause.isMemberPaused(banner: mixed, boardID: id))
            XCTAssertFalse(GroupPreviewNotice.showsTileNotice(banner: mixed, boardID: id), "the whole notice says it once")
        }
    }

    func testAnotherDevicesRunIsAWholePreviewNoticeAndInModeIsNone() {
        let locked = banner(.text, [B(id: "A", name: "A", mode: .observedTimeline), B(id: "B", name: "B", mode: .observedTimeline)])
        XCTAssertEqual(GroupPreviewNotice.resolve(banner: locked), .wholePreview)
        XCTAssertFalse(GroupPreviewNotice.showsTileNotice(banner: locked, boardID: "A"))
        let own = banner(.text, [B(id: "A", name: "A", mode: .textScroll), B(id: "B", name: "B", mode: .textScroll)])
        XCTAssertEqual(GroupPreviewNotice.resolve(banner: own), GroupPreviewNotice.none)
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
        XCTAssertEqual(fresh.resolve(live: 10, paused: true), 9)
    }
}
