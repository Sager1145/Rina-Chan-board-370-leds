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

    /// Two boards of a stitch, each reporting a scroll position 271 of 347.
    private func makeGroup(scrolling: Bool) async throws -> BoardGroup {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ["AAAA", "BBBB"] {
            await rig.boards.connect(id)
            let wire = rig.boards.transport(id)
            wire.rendererMode = "auto"
            wire.rendererAutoIntervalMs = 3000
            wire.rendererFields = ["firmwareScrollActive": scrolling]
            wire.previewFields = ["frameIndex": 271, "frameCount": 347]
            _ = try await rig.boards.connection(id).getStatus()
            _ = try await rig.boards.connection(id).getPreviewSync()
        }
        rig.look(at: "AAAA")
        let group = try rig.boards.target(["AAAA", "BBBB"], mode: .stitched)
        rig.scope.refresh()
        return group
    }

    func testAStoppedGroupsNoteHasNoFrameCount() async throws {
        let group = try await makeGroup(scrolling: false)
        let connection = rig.boards.connection("AAAA")
        XCTAssertNotNil(OnBoardPlaceholderText.progress(of: connection), "the board still reports the old position")
        XCTAssertFalse(rig.boards.coordinator.hasOrphanedScroll(group: group))
        XCTAssertFalse(GroupPreviewDarkNote.showsFrameCount(groupTextRuns: rig.boards.coordinator.hasOrphanedScroll(group: group)))
        XCTAssertEqual(OnBoardPlaceholderText.compactCaption(headline: "Cycling", progress: nil), "Cycling")
        try rig.mount(GroupPreviewDarkNote(group: group))
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("groupDarkNote"), 1, "the note still says what the boards do")
    }

    func testAGroupWhoseTextStillScrollsKeepsTheFrameCount() async throws {
        let group = try await makeGroup(scrolling: true)
        let connection = rig.boards.connection("AAAA")
        let progress = try XCTUnwrap(OnBoardPlaceholderText.progress(of: connection))
        XCTAssertTrue(GroupPreviewDarkNote.showsFrameCount(groupTextRuns: rig.boards.coordinator.hasOrphanedScroll(group: group)))
        XCTAssertEqual(OnBoardPlaceholderText.compactCaption(headline: "Scrolling", progress: progress), "Scrolling · \(progress)")
    }
}
