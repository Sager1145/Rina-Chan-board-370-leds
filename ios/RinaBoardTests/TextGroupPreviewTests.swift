import SwiftUI
import UIKit
import XCTest
import RinaCore
@testable import RinaBoard

/// The Text page with a group: a mirror group's one board is drawn in the
/// single-board row (N1 a), and the transport says when a resume is being
/// sent instead of offering "Resume" (S1 note).
@MainActor
final class TextGroupPreviewTests: XCTestCase {
    private var rig: PageRig!

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    // MARK: N1 a: board <-> mirror group keeps the preview's frame

    private struct PreviewFrames: Equatable, CustomStringConvertible {
        var picture: CGRect
        var sourceRow: CGRect
        var status: CGRect

        func matches(_ other: PreviewFrames) -> Bool {
            func same(_ a: CGRect, _ b: CGRect) -> Bool {
                abs(a.minX - b.minX) <= 0.5 && abs(a.minY - b.minY) <= 0.5
                    && abs(a.width - b.width) <= 0.5 && abs(a.height - b.height) <= 0.5
            }
            return same(picture, other.picture) && same(sourceRow, other.sourceRow) && same(status, other.status)
        }

        var description: String { "picture \(picture) switch row \(sourceRow) status \(status)" }
    }

    private func frames() -> PreviewFrames? {
        guard let picture = BoardLayoutProbe.frames["previewPicture"],
              let sourceRow = BoardLayoutProbe.frames["previewSourceRow"],
              let status = BoardLayoutProbe.frames["previewStatus"] else { return nil }
        return PreviewFrames(picture: picture, sourceRow: sourceRow, status: status)
    }

    /// One board, then a mirror group of it and another, idle and playing:
    /// the picture, the row under it and the
    /// status line keep their frames, and on a phone the picture stays
    /// within the screen's share (`PhonePreviewHeight`).
    func testAMirrorGroupIsDrawnInTheSingleBoardFrame() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        await rig.boards.connect("BBBB")
        rig.look(at: "AAAA")
        rig.text.text = "Rina-chan board"
        BoardLayoutProbe.reset()
        BoardStatusProbe.reset()
        try rig.mount(ScrollTextView())
        await rig.settle()
        let single = try XCTUnwrap(frames(), "the single-board preview is on screen")
        print("N1a single \(single)")
        #if !targetEnvironment(macCatalyst)
        if UIDevice.current.userInterfaceIdiom == .phone, let screen = rig.hostController?.view.window?.frame.height {
            XCTAssertLessThanOrEqual(single.picture.height, PhonePreviewHeight.cap(screenHeight: screen) + 0.5)
        }
        #endif

        let group = try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.scope.refresh()
        await rig.settle()
        XCTAssertEqual(rig.scope.previewKind(for: .text), .single)
        XCTAssertGreaterThan(BoardStatusProbe.count("previewGroupOneBoard"), 0, "the group's own preview is drawn")
        let idle = try XCTUnwrap(frames())
        print("N1a mirror group idle \(idle)")
        XCTAssertTrue(idle.matches(single), "mirror group idle: single \(single), group \(idle)")

        try await rig.boards.coordinator.play(group: group, text: "AB", fps: 10, loop: true)
        await rig.settle()
        let playing = try XCTUnwrap(frames())
        print("N1a mirror group playing \(playing)")
        XCTAssertTrue(playing.matches(single), "mirror group playing: single \(single), group \(playing)")
        XCTAssertGreaterThan(BoardStatusProbe.count("previewGroupOneBoard"), 0, "still the group's own preview")
        await rig.boards.coordinator.stop(group: group)
    }

    // MARK: R14 W-d: every row can rest above the collapsed sheet

    /// Static mode with a stitched group has the most rows (the gap switch
    /// last among the controls). Scrolled to the end, the page's last row
    /// rests above the collapsed control-centre sheet: the page keeps the
    /// clearance the other pages keep (`ControlCenterCardClearance`).
    func testEveryTextRowCanRestAboveTheCollapsedSheet() async throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The Mac has no sheet over the page.")
        #else
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("The sheet floats on a phone.") }
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        await rig.boards.connect("BBBB")
        rig.look(at: "AAAA")
        let mode = rig.text.displayMode
        defer { rig.text.displayMode = mode }
        rig.text.displayMode = .staticText
        rig.text.text = "Rina-chan board"
        _ = try rig.boards.target(["AAAA", "BBBB"], mode: .stitched)
        rig.scope.refresh()
        try rig.mount(ScrollTextView())
        await rig.settle()

        let window = try XCTUnwrap(rig.hostController?.view.window)
        let list = try XCTUnwrap(lists(in: window).max { $0.bounds.height < $1.bounds.height }, "the page's list")
        let clearance = CGFloat(NoticeLayoutRules.bottomInset(
            cardIsFloating: true, cardHeight: Double(ControlCenterCardStop.collapsed.height(in: .infinity))))
        XCTAssertGreaterThanOrEqual(list.adjustedContentInset.bottom, clearance - 0.5, "the page keeps room for the sheet")
        // Rows size themselves as they come on screen, so the content grows
        // after the first scroll (1118.7 -> 1177.7 pt with every branch
        // merged): scroll to the end again until its height holds.
        var measured: CGFloat = -1
        for _ in 0..<5 where list.contentSize.height != measured {
            measured = list.contentSize.height
            let end = max(-list.adjustedContentInset.top,
                          list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height)
            list.setContentOffset(CGPoint(x: 0, y: end), animated: false)
            list.layoutIfNeeded()
            await rig.settle()
        }
        let sheetTop = list.convert(list.bounds, to: nil).maxY - clearance
        let lastRow = try XCTUnwrap(list.visibleCells.map { $0.convert($0.bounds, to: nil) }.max { $0.maxY < $1.maxY })
        print("W-d sheet top \(sheetTop), last row \(lastRow), inset \(list.adjustedContentInset.bottom)")
        XCTAssertLessThanOrEqual(lastRow.maxY, sheetTop + 0.5, "the last row rests above the collapsed sheet")
        #endif
    }

    private func lists(in view: UIView) -> [UICollectionView] {
        ((view as? UICollectionView).map { [$0] } ?? []) + view.subviews.flatMap { lists(in: $0) }
    }

    // MARK: S1 note: a resume being sent shows as busy

    /// While the group is paused and a resume is sampling clocks and sending
    /// its starts, the engine says so; it reads false again once the group
    /// plays.
    func testTheEngineSaysWhileAResumeIsBeingSent() async throws {
        let rig = PeerOutputRig(defaults: makeIsolatedDefaults())
        await rig.connect("AAAA")
        await rig.connect("BBBB")
        let group = try rig.target(["AAAA", "BBBB"])
        let playback = rig.coordinator
        try await playback.play(group: group, text: "AB", fps: 10, loop: true)
        let engine = playback.engine(for: group.id)
        await until("the group plays") { engine.isPlaying }
        await playback.pause(group: group)
        await until("the group is paused") { engine.isPaused }
        XCTAssertTrue(engine.isPaused, "playing \(engine.isPlaying) error \(engine.lastPlayError ?? "none")")
        XCTAssertFalse(engine.isResuming)

        var sawResumingWhilePaused = false
        let resume = Task { await playback.resume(group: group) }
        let deadline = ContinuousClock.now + .seconds(5)
        while engine.isPaused, ContinuousClock.now < deadline {
            if engine.isResuming { sawResumingWhilePaused = true }
            await Task.yield()
        }
        await resume.value
        XCTAssertTrue(sawResumingWhilePaused, "the paused group reads as resuming while the resume is sent")
        XCTAssertTrue(engine.isPlaying)
        XCTAssertFalse(engine.isResuming)
        await playback.stop(group: group)
    }

    private func until(_ what: String, _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), what)
    }

    /// The first pill spins while a play-state change is sent over a scroll,
    /// and while an upload runs before anything scrolls; nothing else.
    func testTheFirstPillIsBusyOnlyWhileSomethingIsSent() {
        XCTAssertTrue(TextPlaybackControls.showsBusy(hasBoardScroll: true, isUploading: false, isSwitching: true))
        XCTAssertFalse(TextPlaybackControls.showsBusy(hasBoardScroll: true, isUploading: false, isSwitching: false))
        XCTAssertFalse(TextPlaybackControls.showsBusy(hasBoardScroll: true, isUploading: true, isSwitching: false))
        XCTAssertTrue(TextPlaybackControls.showsBusy(hasBoardScroll: false, isUploading: true, isSwitching: false))
        XCTAssertFalse(TextPlaybackControls.showsBusy(hasBoardScroll: false, isUploading: false, isSwitching: true))
    }
}
