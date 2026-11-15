import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// A4/A9/A10/C7 on mounted views: the line under the 表情 preview describes
/// the picture that is on screen, only the text page draws boards side by
/// side, and a dark side-by-side row says what the boards do.
@MainActor
final class PreviewConsistencyTests: XCTestCase {
    private var rig: PageRig!

    override func setUp() async throws {
        BoardStatusProbe.reset()
    }

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    private func makeRig(_ ids: [String] = ["AAAA"]) async throws -> PageRig {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ids { await rig.boards.connect(id) }
        rig.look(at: ids[0])
        rig.editor.livePreview = false
        return rig
    }

    // MARK: C7 / A10: the status line follows the picture on screen

    func testClearingADraftThatWasOpenedWithAFaceKeepsTheEditorAndItsDraftLine() async throws {
        let rig = try await makeRig()
        rig.editor.toggle(led: 5, connection: rig.current)
        try rig.mount(ControlView())
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("previewDraft"), 1)

        rig.editor.clear(connection: rig.current)
        await rig.settle()

        XCTAssertEqual(BoardStatusProbe.count("previewDraft"), 1, "the editor stays")
        XCTAssertEqual(BoardStatusProbe.count("previewBoard"), 0)
        XCTAssertEqual(BoardStatusProbe.count("controlStatusDraft"), 1, "the line describes the editor")
        XCTAssertEqual(BoardStatusProbe.count("controlStatusBoard"), 0, "an empty drawing is never labelled with the board's state")
    }

    func testDrawingOnAPageOpenedEmptyKeepsTheBoardPictureAndItsBoardLine() async throws {
        let rig = try await makeRig()
        rig.editor.clear(connection: rig.current)
        try rig.mount(ControlView())
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("previewBoard"), 1)

        rig.editor.toggle(led: 5, connection: rig.current)
        await rig.settle()

        XCTAssertEqual(BoardStatusProbe.count("previewBoard"), 1)
        XCTAssertEqual(BoardStatusProbe.count("controlStatusBoard"), 1, "the line describes the board picture")
        // None on screen is all that matters.
        XCTAssertLessThanOrEqual(BoardStatusProbe.count("controlStatusDraft"), 0)
    }

    // MARK: A9: single preview on every other page

    func testEveryPageButTextDrawsOneBoardForASingleSyncedOrStitchedScope() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        for scopeMode in [nil, BoardGroup.Mode.mirror, .stitched] {
            if let scopeMode { try rig.boards.target(["AAAA", "BBBB"], mode: scopeMode) }
            rig.scope.refresh()
            for page in ContentPage.allCases where page != .text {
                BoardStatusProbe.reset()
                try rig.mount(BoardPagePreview(page: page) { Color.clear.frame(height: 20) })
                await rig.settle()
                XCTAssertEqual(BoardStatusProbe.count("previewSideBySide"), 0, "\(page), \(String(describing: scopeMode))")
                XCTAssertEqual(BoardStatusProbe.count("previewDraft") + BoardStatusProbe.count("previewBoard"), 1,
                               "\(page), \(String(describing: scopeMode))")
                rig.unmount()
                await rig.settle()
            }
        }
    }

    /// The preview of the previous mount can go away after the next mount's
    /// reset (a Mac Catalyst window is torn down late). It must not count
    /// against the views on screen now: the page above read 0 instead of 1.
    func testAViewThatAppearedBeforeAResetDoesNotCountAgainstTheNextMount() {
        let earlier = BoardStatusProbe.appear("previewBoard")
        BoardStatusProbe.reset()
        let now = BoardStatusProbe.appear("previewDraft")
        BoardStatusProbe.disappear("previewBoard", appearedIn: earlier)
        XCTAssertEqual(BoardStatusProbe.count("previewBoard"), 0)
        XCTAssertEqual(BoardStatusProbe.count("previewDraft"), 1)
        BoardStatusProbe.disappear("previewDraft", appearedIn: now)
        XCTAssertEqual(BoardStatusProbe.count("previewDraft"), 0)
    }

    func testTheTextPageDrawsAGroupSideBySideAndOtherPagesNever() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        let group = try rig.boards.target(["AAAA", "BBBB"], mode: .stitched)
        rig.scope.refresh()
        XCTAssertEqual(rig.scope.previewKind(for: .text), .sideBySide)
        try rig.mount(GroupScrollPreview(group: group, onMove: { _, _ in }))
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("previewSideBySide"), 1)
    }

    /// D-a: a mirror group on the text page draws one board of the group's
    /// playback, not boards side by side.
    func testTheTextPageDrawsOneBoardForAMirrorGroup() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        let group = try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.scope.refresh()
        XCTAssertEqual(rig.scope.previewKind(for: .text), .single)
        try rig.mount(GroupScrollPreview(group: group, showsOneBoard: true, onMove: { _, _ in }))
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("previewGroupOneBoard"), 1)
        XCTAssertEqual(BoardStatusProbe.count("previewSideBySide"), 0)
    }

    // MARK: A4: a dark side-by-side row says what the boards do

    func testADarkGroupRowOverBoardsInAnotherModeNamesWhatTheyDo() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        let group = try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.scope.refresh()
        try rig.mount(GroupPreviewDarkNote(group: group))
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("groupDarkNote"), 1)
    }

    func testADarkGroupRowOverIdleBoardsHasNoNote() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        let group = try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.scope.refresh()
        try rig.mount(GroupPreviewDarkNote(group: group))
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("groupDarkNote"), 0)
    }

    /// The 板上/草稿 picker has one placement on every page: under the picture
    /// (K3), also on the editable grid page.
    func testThePickerSitsUnderThePictureOnTheEditablePage() async throws {
        let rig = try await makeRig()
        rig.editor.toggle(led: 5, connection: rig.current)
        try rig.mount(ControlView())
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("previewSourcePicker"), 1)
        XCTAssertEqual(BoardStatusProbe.count("previewPickerUnderBoard"), 1)
    }

    // MARK: A6: turning on 即时预览 never pushes a blank face

    func testLivePreviewOverAScrollingBoardWithAnEmptyDraftSendsNothing() async throws {
        let rig = try await makeRig()
        rig.text.text = "Rina"
        try await rig.scrollText(on: "AAAA")
        rig.scope.refresh()
        rig.editor.clear(connection: rig.current)
        let before = rig.writes("AAAA")
        let leases = rig.leases(["AAAA"])

        rig.editor.setLivePreview(true, connection: rig.current)

        XCTAssertFalse(rig.editor.livePreview, "the switch stays off")
        XCTAssertNil(rig.editor.errorMessage, "the page's own line gives the reason, not an alert")
        XCTAssertEqual(rig.writes("AAAA"), before)
        XCTAssertEqual(rig.leases(["AAAA"]), leases)
    }

    /// D-c: the question comes first only when there is something to send. An
    /// empty draft is refused before any dialog.
    func testTurningLivePreviewOnWithAnEmptyDraftAsksNothing() async throws {
        let rig = try await makeRig()
        rig.text.text = "Rina"
        try await rig.scrollText(on: "AAAA")
        rig.scope.refresh()
        rig.editor.clear(connection: rig.current)

        rig.editor.requestLivePreview(true, connection: rig.current, confirmations: rig.confirmations)

        XCTAssertNil(rig.confirmations.pending, "confirm-then-refuse")
        XCTAssertFalse(rig.editor.livePreview)
        XCTAssertNil(rig.editor.errorMessage)
        XCTAssertFalse(rig.editor.canSend, "the inline reason is the page's")
    }

    /// With the switch on over plain faces, clearing or erasing the last LED
    /// never writes a blank face; the last frame stays on the board.
    func testClearingOrErasingTheLastLEDUnderLivePreviewWritesNothing() async throws {
        let rig = try await makeRig()
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        rig.scope.refresh()
        rig.editor.toggle(led: 5, connection: rig.current)
        rig.editor.requestLivePreview(true, connection: rig.current, confirmations: rig.confirmations)
        rig.editor.toggle(led: 6, connection: rig.current)
        let wire = rig.boards.transport("AAAA")
        await waitUntilTrue("the live edit never reached the board") { wire.receivedFrameBytes.count == 2 }
        let before = rig.writes("AAAA")

        rig.editor.clear(connection: rig.current)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(rig.writes("AAAA"), before, "clear pushed a blank face")

        rig.editor.toggle(led: 9, connection: rig.current)
        await waitUntilTrue("the second live edit never reached the board") { wire.receivedFrameBytes.count == 3 }
        let afterOne = rig.writes("AAAA")
        XCTAssertGreaterThan(afterOne.count, before.count, "a non-empty edit is still pushed")
        rig.editor.toggle(led: 9, connection: rig.current)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(rig.writes("AAAA"), afterOne, "erasing the last LED pushed a blank face")
    }

    // MARK: A1 / A7: once per window

    func testBesideTheControlCenterANeutralBannerIsNotRepeated() async throws {
        let rig = try await makeRig()
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        rig.scope.refresh()
        XCTAssertEqual(rig.scope.banner(for: .control).tone, .neutral)
        try rig.mount(List { BoardStateCard(page: .control, action: {}) }
            .environment(\.boardStatusOwner, .controlCenter))
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("banner"), 0, "the control centre already says what the board shows")
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 0)
    }
}
