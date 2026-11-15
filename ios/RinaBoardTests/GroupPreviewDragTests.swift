import SwiftUI
import UIKit
import XCTest
import RinaCore
@testable import RinaBoard

/// B6/B7 on the mounted preview: each board carries the native drag handle
/// on every platform (Mac included), a drop commits once through `onMove`,
/// and a locked layout lets the board follow but springs it back with the
/// inline note.
@MainActor
final class GroupPreviewDragTests: XCTestCase {
    private var rig: PageRig!
    private var moves: [[String]] = []

    override func setUp() async throws {
        BoardStatusProbe.reset()
        GroupDragTrace.shared.reset()
        moves = []
    }

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    private func mountPreview(_ ids: [String] = ["AAAA", "BBBB"]) async throws -> BoardGroup {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ids { await rig.boards.connect(id) }
        rig.look(at: ids[0])
        let group = try rig.boards.target(ids, mode: .stitched)
        rig.scope.refresh()
        try rig.mount(GroupScrollPreview(group: group, onMove: { [weak self] source, target in
            guard let self else { return }
            moves.append([source, target])
            try self.rig.boards.coordinator.moveMember(group: group, from: source, to: target)
        }))
        await rig.settle()
        return group
    }

    /// The handles on screen, left to right.
    private func handles() throws -> [BoardReorderHandleView] {
        let root = try XCTUnwrap(rig.hostController?.view)
        func collect(_ view: UIView) -> [BoardReorderHandleView] {
            (view as? BoardReorderHandleView).map { [$0] } ?? view.subviews.flatMap(collect)
        }
        return collect(root).sorted {
            $0.convert($0.bounds, to: nil).midX < $1.convert($1.bounds, to: nil).midX
        }
    }

    private func pitch(_ handles: [BoardReorderHandleView]) -> CGFloat {
        handles[1].convert(handles[1].bounds, to: nil).midX - handles[0].convert(handles[0].bounds, to: nil).midX
    }

    private func order(_ group: BoardGroup) -> [String] {
        rig.boards.groups.groups.first { $0.id == group.id }!.members.map(\.physicalBoardID)
    }

    /// Mac included: the board is dragged by a native recognizer, never by
    /// the SwiftUI long-press sequence that did nothing under a mouse.
    func testEveryBoardCarriesTheNativeDragHandle() async throws {
        _ = try await mountPreview()
        let handles = try handles()
        XCTAssertEqual(handles.count, 2)
        for handle in handles {
            XCTAssertTrue(handle.gestureRecognizers?.contains { $0 === handle.reorderRecognizer } == true)
            XCTAssertFalse(handle.isAccessibilityElement)
            XCTAssertTrue(handle.accessibilityElementsHidden, "the handle must not split the board's VoiceOver element")
            XCTAssertTrue(handle.canBecomeFirstResponder, "Escape reaches the handle during a drag")
        }
    }

    func testDraggingOntoTheNeighbourLiftsSlidesAndCommitsTheOrderOnce() async throws {
        let group = try await mountPreview()
        let writes = rig.writes("AAAA") + rig.writes("BBBB")
        let handles = try handles()
        let distance = pitch(handles)
        XCTAssertGreaterThan(distance, 50)

        handles[0].deliver(.began)
        XCTAssertEqual(GroupDragTrace.shared.lifts, 1, "the board lifts at once")
        // Three quarters of the way: past the midpoint and its hysteresis.
        handles[0].deliver(.changed(CGSize(width: distance * 0.75, height: 4)))
        XCTAssertEqual(GroupDragTrace.shared.slotChanges, 1, "the neighbour makes room while the pointer is down")
        XCTAssertEqual(GroupDragTrace.shared.maxFollow, distance * 0.75, accuracy: 0.5)
        handles[0].deliver(.ended(CGSize(width: distance, height: 4)))
        await rig.settle()

        XCTAssertEqual(moves, [["AAAA", "BBBB"]])
        XCTAssertEqual(order(group), ["BBBB", "AAAA"])
        XCTAssertEqual(GroupDragTrace.shared.outcome, "commit")
        XCTAssertEqual(rig.writes("AAAA") + rig.writes("BBBB"), writes, "the drag itself sends nothing to any board")
    }

    func testReleasingInPlaceOrCancellingKeepsTheOrder() async throws {
        let group = try await mountPreview()
        var handles = try handles()
        handles[0].deliver(.began)
        handles[0].deliver(.ended(CGSize(width: 12, height: 0)))
        await rig.settle()
        XCTAssertEqual(GroupDragTrace.shared.outcome, "noMove")

        handles = try self.handles()
        handles[0].deliver(.began)
        handles[0].deliver(.changed(CGSize(width: pitch(handles), height: 0)))
        XCTAssertEqual(GroupDragTrace.shared.slotChanges, 1)
        handles[0].deliver(.cancelled)
        await rig.settle()
        XCTAssertEqual(GroupDragTrace.shared.outcome, "cancelled")
        XCTAssertEqual(moves, [])
        XCTAssertEqual(order(group), ["AAAA", "BBBB"])

        // A new drag starts after a cancelled one.
        handles = try self.handles()
        handles[0].deliver(.began)
        XCTAssertEqual(GroupDragTrace.shared.lifts, 1)
        handles[0].deliver(.cancelled)
    }

    /// B6: while the text scrolls the board still lifts and follows the
    /// pointer, the note shows at once, and the drop springs back unsent.
    func testALockedDragFollowsThePointerShowsTheNoteAndSpringsBack() async throws {
        let group = try await mountPreview()
        rig.boards.transport("AAAA").rendererFields = ["firmwareScrollActive": true]
        _ = try await rig.boards.connection("AAAA").getStatus()
        await rig.settle()
        XCTAssertTrue(rig.boards.coordinator.isLayoutLocked(group: group))
        XCTAssertEqual(BoardStatusProbe.count("groupLockedNote"), 0)

        let handles = try handles()
        let distance = pitch(handles)
        handles[0].deliver(.began)
        XCTAssertEqual(GroupDragTrace.shared.lifts, 1, "a locked drag is still allowed to start")
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("groupLockedNote"), 1, "the note says why as soon as the board lifts")
        handles[0].deliver(.changed(CGSize(width: distance, height: 0)))
        XCTAssertEqual(GroupDragTrace.shared.maxFollow, distance, accuracy: 0.5, "no rubber band: the board follows")
        XCTAssertEqual(GroupDragTrace.shared.slotChanges, 0, "nobody makes room")
        handles[0].deliver(.ended(CGSize(width: distance, height: 0)))
        await rig.settle()

        XCTAssertEqual(GroupDragTrace.shared.outcome, "locked")
        XCTAssertEqual(moves, [], "nothing is committed")
        XCTAssertEqual(order(group), ["AAAA", "BBBB"])
        XCTAssertEqual(BoardStatusProbe.count("groupLockedNote"), 1)
    }

    /// iPhone and iPad: while one board is lifted, a second finger on
    /// another board neither moves it nor drops it, and its own recognizer
    /// gives up instead of holding a drag nobody sees.
    func testASecondFingerOnAnotherBoardCannotTakeOverTheLiftedBoard() async throws {
        let group = try await mountPreview()
        let handles = try handles()
        let distance = pitch(handles)
        handles[0].deliver(.began)
        handles[0].deliver(.changed(CGSize(width: distance * 0.3, height: 0)))

        XCTAssertFalse(handles[1].deliver(.began), "the second board's lift is refused")
        handles[1].deliver(.changed(CGSize(width: -distance * 2, height: 0)))
        XCTAssertEqual(GroupDragTrace.shared.maxFollow, distance * 0.3, accuracy: 0.5,
                       "the lifted board ignores the other finger")
        handles[1].deliver(.ended(CGSize(width: -distance * 2, height: 0)))
        handles[1].deliver(.cancelled)
        await rig.settle()
        XCTAssertEqual(GroupDragTrace.shared.outcome, "", "the first board is still lifted")
        XCTAssertEqual(moves, [])

        handles[0].deliver(.changed(CGSize(width: distance * 0.75, height: 0)))
        handles[0].deliver(.ended(CGSize(width: distance, height: 0)))
        await rig.settle()
        XCTAssertEqual(moves, [["AAAA", "BBBB"]], "the first finger's drop commits")
        XCTAssertEqual(order(group), ["BBBB", "AAAA"])
    }

    /// The refused lift through the second board's real recognizer: it
    /// ends at once instead of staying active.
    func testASecondBoardsRecognizerEndsWhenItsLiftIsRefused() async throws {
        _ = try await mountTextPage(split: false)
        let handles = try handles()
        let window = try window()
        handles[0].deliver(.began)
        let recognizer = handles[1].reorderRecognizer
        let touch = FakeTouch(at: center(of: handles[1]), in: window, type: pressType)
        recognizer.touchesBegan([touch], with: UIEvent())
        if BoardReorderPress.policy(for: touch.type) == .pointer {
            touch.move(to: CGPoint(x: touch.point.x + BoardReorderPress.pointerSlop, y: touch.point.y))
            recognizer.touchesMoved([touch], with: UIEvent())
        } else {
            try await Task.sleep(for: .seconds(BoardReorderPress.touchHold + 0.15))
        }
        await delivered { !recognizer.isActive }
        XCTAssertFalse(recognizer.isActive, "the refused board's recognizer gives up")
        XCTAssertFalse(handles[1].isFirstResponder, "the refused board never takes Escape from the lifted one")
        handles[0].deliver(.cancelled)
    }

    // MARK: - Real input on the real Text page

    /// The Text page with the two boards targeted as a stitched set, in the
    /// one-list layout (phone, narrow Mac window) or the pinned preview
    /// column (iPad, wide Mac window).
    private func mountTextPage(split: Bool, scrollingOn textBoard: String? = nil) async throws -> BoardGroup {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ["AAAA", "BBBB"] { await rig.boards.connect(id) }
        rig.look(at: "AAAA")
        let group = try rig.boards.target(["AAAA", "BBBB"], mode: .stitched)
        rig.scope.refresh()
        if let textBoard { try await rig.scrollText(on: textBoard) }
        let page = ScrollTextView()
        #if targetEnvironment(macCatalyst)
        try rig.mount(page.environment(\.macWindowWidth, split ? 1280 : 800))
        #else
        try rig.mount(page.environment(\.duoWorkspace, split))
        #endif
        await rig.settle()
        return group
    }

    private func window() throws -> UIWindow {
        try XCTUnwrap(rig.hostController?.view.window)
    }

    private func center(of view: UIView) -> CGPoint {
        view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    /// A press lands on the board's own handle: nothing in the List row or
    /// the pinned column sits in front of it or swallows it, the mode notice
    /// included (both idle boards are out of the text mode, so the whole
    /// preview carries it; it is a strip at the top edge, not a card over
    /// the boards' middle).
    func testAPressOnEachBoardHitsItsOwnHandleInBothLayouts() async throws {
        for split in [false, true] {
            BoardStatusProbe.reset()
            _ = try await mountTextPage(split: split)
            XCTAssertEqual(BoardStatusProbe.count("notice"), 1, "split: \(split): the notice is on the preview")
            let handles = try handles()
            XCTAssertEqual(handles.count, 2, "split: \(split)")
            // The page's own view: the fake boards cannot answer the saved
            // faces read the embedded Control Center makes, and the alert
            // that raises sits over the window, not over the page.
            let page = try XCTUnwrap(rig.hostController?.view)
            for handle in handles {
                let point = page.convert(center(of: handle), from: nil)
                XCTAssertTrue(page.hitTest(point, with: nil) === handle,
                              "split: \(split): the press must reach the board's drag handle")
                XCTAssertTrue(handle.reorderRecognizer.isEnabled, "split: \(split)")
            }
            rig.unmount()
            rig = nil
        }
    }

    /// J9: only some members out of the text mode: no whole-preview notice,
    /// the affected tile carries its own one-line notice, and a press still
    /// reaches every handle. All members out of mode: the whole-preview
    /// notice only.
    func testAPartialModeMixGivesOnlyTheAffectedTileANotice() async throws {
        for split in [false, true] {
            BoardStatusProbe.reset()
            _ = try await mountTextPage(split: split, scrollingOn: "AAAA")
            XCTAssertEqual(BoardStatusProbe.count("notice"), 0, "split: \(split): no notice over every tile")
            XCTAssertEqual(BoardStatusProbe.count("groupTilePaused"), 1, "split: \(split): only the board out of mode")
            let page = try XCTUnwrap(rig.hostController?.view)
            // The first board only: without the whole-preview notice the
            // pinned column's boards can be wider than the column and
            // scroll sideways, which clips the second one's middle.
            let handle = try XCTUnwrap(try handles().first)
            let point = page.convert(center(of: handle), from: nil)
            XCTAssertTrue(page.hitTest(point, with: nil) === handle, "split: \(split)")
            rig.unmount()
            rig = nil
        }
        BoardStatusProbe.reset()
        _ = try await mountTextPage(split: false)
        XCTAssertEqual(BoardStatusProbe.count("notice"), 1)
        XCTAssertEqual(BoardStatusProbe.count("groupTilePaused"), 0)
    }

    /// The notice strip is at the top edge: a press on the lower half of a
    /// board, below any strip, still reaches its handle.
    func testAPressBelowTheNoticeStripReachesTheHandle() async throws {
        for split in [false, true] {
            _ = try await mountTextPage(split: split)
            let page = try XCTUnwrap(rig.hostController?.view)
            for handle in try handles() {
                let frame = page.convert(handle.bounds, from: handle)
                let point = CGPoint(x: frame.midX, y: frame.minY + frame.height * 0.75)
                XCTAssertTrue(page.hitTest(point, with: nil) === handle, "split: \(split)")
            }
            rig.unmount()
            rig = nil
        }
    }

    /// The whole path a mouse or finger takes on the Text page: touches into
    /// the recognizer, its states, the target action, the window-to-board
    /// conversion, the lift, the neighbour making room, and the commit.
    func testRealTouchesThroughTheRecognizerLiftFollowAndCommit() async throws {
        for split in [false, true] {
            GroupDragTrace.shared.reset()
            let group = try await mountTextPage(split: split)
            let writes = rig.writes("AAAA") + rig.writes("BBBB")
            let handles = try handles()
            let window = try window()
            let start = center(of: handles[0])
            let distance = center(of: handles[1]).x - start.x
            XCTAssertGreaterThan(distance, 50, "split: \(split)")
            let recognizer = handles[0].reorderRecognizer
            var states: [UIGestureRecognizer.State] = []
            let observer = RecognizerStates { states.append($0) }
            recognizer.addTarget(observer, action: #selector(RecognizerStates.fire(_:)))

            let touch = FakeTouch(at: start, in: window, type: pressType)
            recognizer.touchesBegan([touch], with: UIEvent())
            try await lift(touch, recognizer)
            XCTAssertEqual(GroupDragTrace.shared.lifts, 1, "split: \(split): the board lifts")

            touch.move(to: CGPoint(x: start.x + distance * 0.75, y: start.y + 4))
            recognizer.touchesMoved([touch], with: UIEvent())
            await delivered { GroupDragTrace.shared.slotChanges > 0 }
            XCTAssertEqual(GroupDragTrace.shared.slotChanges, 1, "split: \(split): the neighbour makes room")
            XCTAssertEqual(GroupDragTrace.shared.maxFollow, distance * 0.75, accuracy: 1,
                           "split: \(split): the board follows the pointer one to one")

            touch.move(to: CGPoint(x: start.x + distance, y: start.y + 4))
            recognizer.touchesEnded([touch], with: UIEvent())
            await rig.settle()

            XCTAssertEqual(Array(states.prefix(2)), [.began, .changed], "split: \(split)")
            XCTAssertEqual(states.last, .ended, "split: \(split)")
            XCTAssertEqual(GroupDragTrace.shared.outcome, "commit", "split: \(split)")
            XCTAssertEqual(order(group), ["BBBB", "AAAA"], "split: \(split)")
            XCTAssertEqual(rig.writes("AAAA") + rig.writes("BBBB"), writes, "split: \(split): the drag sends nothing")
            recognizer.removeTarget(observer, action: nil)
            rig.unmount()
            rig = nil
        }
    }

    /// What Escape does mid-drag (`pressesBegan` calls `cancel()`): the
    /// recognizer ends as cancelled, the neighbour goes back, nothing commits,
    /// and the next press drags again.
    func testCancellingAnActiveRecognizerSettlesBackAndAllowsTheNextDrag() async throws {
        let group = try await mountTextPage(split: false)
        let handles = try handles()
        let window = try window()
        let recognizer = handles[0].reorderRecognizer
        let start = center(of: handles[0])
        let distance = center(of: handles[1]).x - start.x
        let touch = FakeTouch(at: start, in: window, type: pressType)
        recognizer.touchesBegan([touch], with: UIEvent())
        try await lift(touch, recognizer)
        touch.move(to: CGPoint(x: start.x + distance, y: start.y))
        recognizer.touchesMoved([touch], with: UIEvent())
        await delivered { GroupDragTrace.shared.slotChanges > 0 }
        XCTAssertEqual(GroupDragTrace.shared.slotChanges, 1)

        recognizer.cancel()
        await rig.settle()
        XCTAssertEqual(GroupDragTrace.shared.outcome, "cancelled")
        XCTAssertEqual(order(group), ["AAAA", "BBBB"])
        XCTAssertEqual(moves, [])
        XCTAssertFalse(recognizer.isActive)

        let next = FakeTouch(at: start, in: window, type: pressType)
        recognizer.touchesBegan([next], with: UIEvent())
        try await lift(next, recognizer)
        XCTAssertEqual(GroupDragTrace.shared.lifts, 1, "a new drag starts after a cancelled one")
        recognizer.touchesCancelled([next], with: UIEvent())
        await rig.settle()
        XCTAssertEqual(order(group), ["AAAA", "BBBB"])
    }

    /// Mac: every press is the mouse or trackpad. iPhone and iPad: a finger.
    private var pressType: UITouch.TouchType {
        #if targetEnvironment(macCatalyst)
        .indirectPointer
        #else
        .direct
        #endif
    }

    /// Mac: a small move lifts at once, with no hold. Touch: holding still
    /// for the long press lifts.
    private func lift(_ touch: FakeTouch, _ recognizer: BoardReorderGestureRecognizer) async throws {
        if BoardReorderPress.policy(for: touch.type) == .pointer {
            touch.move(to: CGPoint(x: touch.point.x + BoardReorderPress.pointerSlop, y: touch.point.y))
            recognizer.touchesMoved([touch], with: UIEvent())
        } else {
            XCTAssertEqual(recognizer.state, .possible, "no lift before the hold")
            try await Task.sleep(for: .seconds(BoardReorderPress.touchHold + 0.15))
        }
        XCTAssertEqual(recognizer.state, .began)
        await delivered { GroupDragTrace.shared.lifts > 0 }
    }

    /// The recognizer's action follows its state on a later run-loop turn
    /// (on the Mac at least) when the state is set outside UIKit's own event
    /// dispatch, as here: wait for what the action does, never longer than 2 s.
    private func delivered(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Touch only: a swipe that moves away before the hold is left to the
    /// scroll view and never lifts a board.
    func testAQuickTouchSwipeNeverLifts() async throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("every Mac press is the pointer")
        #else
        let group = try await mountTextPage(split: false)
        let handles = try handles()
        let window = try window()
        let recognizer = handles[0].reorderRecognizer
        let start = center(of: handles[0])
        let touch = FakeTouch(at: start, in: window, type: .direct)
        recognizer.touchesBegan([touch], with: UIEvent())
        touch.move(to: CGPoint(x: start.x + 40, y: start.y))
        recognizer.touchesMoved([touch], with: UIEvent())
        XCTAssertFalse(recognizer.isActive, "moving away before the hold is a swipe")
        try await Task.sleep(for: .seconds(BoardReorderPress.touchHold + 0.15))
        XCTAssertEqual(GroupDragTrace.shared.lifts, 0)
        XCTAssertEqual(order(group), ["AAAA", "BBBB"])
        #endif
    }
}

/// Collects a recognizer's states as its target action sees them.
private final class RecognizerStates: NSObject {
    let record: (UIGestureRecognizer.State) -> Void
    init(_ record: @escaping (UIGestureRecognizer.State) -> Void) { self.record = record }
    @objc func fire(_ recognizer: UIGestureRecognizer) { record(recognizer.state) }
}

/// A touch at a window point, as UIKit hands one to a recognizer.
private final class FakeTouch: UITouch {
    private(set) var point: CGPoint
    private var time: TimeInterval
    private weak var hostWindow: UIWindow?
    private let kind: UITouch.TouchType

    init(at point: CGPoint, in window: UIWindow, type: UITouch.TouchType) {
        self.point = point
        time = ProcessInfo.processInfo.systemUptime
        hostWindow = window
        kind = type
        super.init()
    }

    func move(to point: CGPoint) {
        self.point = point
        time = ProcessInfo.processInfo.systemUptime
    }

    override var type: UITouch.TouchType { kind }
    override var timestamp: TimeInterval { time }
    override var window: UIWindow? { hostWindow }
    override func location(in view: UIView?) -> CGPoint {
        guard let view else { return point }
        return view.convert(point, from: nil)
    }
}
