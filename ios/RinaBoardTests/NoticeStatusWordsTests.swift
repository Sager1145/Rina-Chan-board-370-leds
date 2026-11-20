import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// The words of the notice, the status line under a preview and the boards'
/// lines (fix pass Y1): one word for one state, a disabled action never
/// promised, a group's output described in words a user understands.
@MainActor
final class NoticeStatusWordsTests: XCTestCase {
    private var rig: PageRig!

    override func setUp() async throws { BoardStatusProbe.reset() }

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    // MARK: Disabled action

    func testWhyEachPageActionIsOffIsWordedAndNothingIsSaidWhileItCanRun() {
        XCTAssertNil(NoticeActionText.text(for: nil, page: .performance))
        for page in [ContentPage.performance, .video, .lipSync] {
            for block: PageActionBlock in [.running, .noSong, .noAudio, .noScript, .noVideo, .loadingVideo, .notConnected,
                                           .starting, .calibrating, .noFaceLibrary] {
                let text = NoticeActionText.text(for: block, page: page)
                XCTAssertFalse(text?.isEmpty ?? true, "\(page) \(block)")
            }
        }
        XCTAssertNotNil(NoticeActionText.text(for: .unavailable))
        XCTAssertNil(NoticeActionText.text(for: .consequence))
        XCTAssertEqual(NoticeActionText.text(for: .reason("x")), "x")
    }

    // MARK: Group of boards: what they do

    func testAStitchingGroupIsNamedByWhatTheBoardsDoNotByTheOutputSource() {
        let board = PageScope.Board(id: "A", name: "A", mode: .stitched(slot: 0, phase: .playing), stitchSize: 3)
        let text = BoardOwnerStatus<EmptyView>.groupActivityText(boards: [board])
        XCTAssertEqual(text, ModeSwitchText.sentence(.stitched(slot: 0, size: nil, phase: .playing)))
        XCTAssertNotEqual(text, BoardOutputSource.group.title)
    }

    func testTheFirstBoardThatHasSaidWhatItDoesDecidesTheLine() {
        let away = PageScope.Board(id: "A", name: "A", mode: .offline)
        let unread = PageScope.Board(id: "B", name: "B", mode: .unknown)
        let text = PageScope.Board(id: "C", name: "C", mode: .textScroll)
        XCTAssertEqual(BoardOwnerStatus<EmptyView>.groupActivityText(boards: [away, unread, text]),
                       ModeSwitchText.sentence(.textScroll))
        XCTAssertNil(BoardOwnerStatus<EmptyView>.groupActivityText(boards: [away, unread]),
                     "nothing known: the source's own name stands in")
        XCTAssertNil(BoardOwnerStatus<EmptyView>.groupActivityText(boards: []))
    }

    // MARK: One word for one state

    func testAnOfflineBoardHasOneWordEverywhereTheGroupsShowIt() {
        let word = String(localized: "未连接")
        XCTAssertEqual(BoardGroupStatusFormatting.text(.offline), word)
        XCTAssertEqual(ModeSwitchText.chip(.offline), word)
        XCTAssertEqual(ModeSwitchText.sentence(.offline), word)
    }

    // MARK: Boards' lines are packed the same way, and their count follows the boards

    func testBoardsInOneModeAreListedOneLineEachJustLikeBoardsInDifferentModes() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ["AAAA", "BBBB"] { await rig.boards.connect(id) }
        rig.look(at: "AAAA")
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        try await rig.boards.connection("BBBB").sendManualFrame(ledFrame(3), reason: "test")
        try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.scope.refresh()
        XCTAssertTrue(rig.scope.banner(for: .control).listsEachBoard)
        try rig.mount(List { BoardStateCard(page: .control, action: {}) })
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("boardLine"), 2)
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 0)
    }
}
