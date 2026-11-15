import SwiftUI
import XCTest
@testable import RinaBoard

/// O1 (J3): the note under the Text page's group row gives a frame count
/// only while the group's text plays or is paused on the boards. After Stop
/// the boards' last scroll report still carries "Frame 272 of 347".
@MainActor
final class GroupDarkNoteFrameCountTests: XCTestCase {
    private var rig: PageRig!

    override func setUp() async throws {
        BoardStatusProbe.reset()
    }

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    /// Two boards of a stitch, each reporting a scroll position 271 of 347;
    /// only the ids in `scrolling` still scroll.
    private func makeGroup(scrolling: Set<String>) async throws -> BoardGroup {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ["AAAA", "BBBB"] {
            await rig.boards.connect(id)
            let wire = rig.boards.transport(id)
            wire.rendererMode = "auto"
            wire.rendererAutoIntervalMs = 3000
            wire.rendererFields = ["firmwareScrollActive": scrolling.contains(id)]
            wire.previewFields = ["frameIndex": 271, "frameCount": 347]
            _ = try await rig.boards.connection(id).getStatus()
            _ = try await rig.boards.connection(id).getPreviewSync()
        }
        rig.look(at: "AAAA")
        let group = try rig.boards.target(["AAAA", "BBBB"], mode: .stitched)
        rig.scope.refresh()
        return group
    }

    func testAStoppedBoardHasNoFrameCount() async throws {
        let group = try await makeGroup(scrolling: [])
        XCTAssertNil(OnBoardPlaceholderText.progress(of: rig.boards.connection("AAAA")), "the old position is not shown")
        try rig.mount(GroupPreviewDarkNote(group: group))
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("groupDarkNote"), 1, "the note still says what the boards do")
    }

    func testAScrollingBoardKeepsTheFrameCount() async throws {
        _ = try await makeGroup(scrolling: ["AAAA", "BBBB"])
        let progress = try XCTUnwrap(OnBoardPlaceholderText.progress(of: rig.boards.connection("AAAA")))
        XCTAssertEqual(OnBoardPlaceholderText.compactCaption(headline: "Scrolling", progress: progress), "Scrolling · \(progress)")
    }

    /// The count follows the board it describes, not another member.
    func testAnotherMemberScrollingGivesNoCountForThisBoard() async throws {
        _ = try await makeGroup(scrolling: ["BBBB"])
        XCTAssertNil(OnBoardPlaceholderText.progress(of: rig.boards.connection("AAAA")))
        XCTAssertNotNil(OnBoardPlaceholderText.progress(of: rig.boards.connection("BBBB")))
    }
}
