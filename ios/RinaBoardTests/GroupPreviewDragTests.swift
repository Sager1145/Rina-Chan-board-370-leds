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

    /// A committing drop hands its order on once the board has settled
    /// (O5): the drop spring plus the commit's own update.
    private func settleDrop() async {
        try? await Task.sleep(for: .milliseconds(800))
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
        await settleDrop()

        XCTAssertEqual(moves, [["AAAA", "BBBB"].map(FakeBoardIdentity.uuid)])
        XCTAssertEqual(order(group), ["BBBB", "AAAA"].map(FakeBoardIdentity.uuid))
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
        XCTAssertEqual(order(group), ["AAAA", "BBBB"].map(FakeBoardIdentity.uuid))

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
        XCTAssertEqual(order(group), ["AAAA", "BBBB"].map(FakeBoardIdentity.uuid))
        XCTAssertEqual(BoardStatusProbe.count("groupLockedNote"), 1)
    }

    /// O4: after a refused drag the note goes by itself about 3 s after the
    /// drag ended, and at once on Stop; it coming and going never changes
    /// the preview's size or moves a board.
    func testTheLockedNoteGoesByItselfAndNeverResizesThePreview() async throws {
        _ = try await mountPreview()
        // The hosting view sizes its SwiftUI content.
        let root = try XCTUnwrap(rig.hostController?.view)
        func size() -> CGSize {
            root.sizeThatFits(CGSize(width: root.bounds.width, height: .greatestFiniteMagnitude))
        }
        func frames() throws -> [CGRect] { try handles().map { $0.convert($0.bounds, to: nil) } }
        func lock(_ scrolling: Bool) async throws {
            rig.boards.transport("AAAA").rendererFields = ["firmwareScrollActive": scrolling]
            _ = try await rig.boards.connection("AAAA").getStatus()
            await rig.settle()
        }
        func refusedDrag() async throws {
            let handles = try handles()
            handles[0].deliver(.began)
            handles[0].deliver(.changed(CGSize(width: pitch(handles), height: 0)))
            handles[0].deliver(.ended(CGSize(width: pitch(handles), height: 0)))
            // The spring back, so the boards are home again.
            try await Task.sleep(for: .milliseconds(700))
        }
        try await lock(true)
        let sizeBefore = size(), framesBefore = try frames()

        try await refusedDrag()
        XCTAssertEqual(GroupDragTrace.shared.outcome, "locked")
        XCTAssertEqual(BoardStatusProbe.count("groupLockedNote"), 1, "the note says why after the refused drop")
        XCTAssertEqual(size(), sizeBefore, "the note never resizes the preview")
        for (after, before) in zip(try frames(), framesBefore) {
            XCTAssertEqual(after.minY, before.minY, accuracy: 0.5, "the note never moves a board")
            XCTAssertEqual(after.height, before.height, accuracy: 0.5)
        }
        // About 3 s after the drag ended (0.7 s of it already waited above),
        // never before 2.5 s; its fade-out is part of the wait.
        let ended = Date().addingTimeInterval(-0.7)
        let deadline = ended.addingTimeInterval(4.5)
        while BoardStatusProbe.count("groupLockedNote") > 0, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let shownFor = Date().timeIntervalSince(ended)
        XCTAssertEqual(BoardStatusProbe.count("groupLockedNote"), 0, "the note goes by itself")
        XCTAssertGreaterThan(shownFor, 2.5, "the note stays long enough to read")
        XCTAssertEqual(size(), sizeBefore)

        // Stop: the note goes at once, well before its countdown.
        try await refusedDrag()
        XCTAssertEqual(BoardStatusProbe.count("groupLockedNote"), 1)
        try await lock(false)
        XCTAssertEqual(BoardStatusProbe.count("groupLockedNote"), 0, "Stop takes the note away at once")
        XCTAssertEqual(size(), sizeBefore)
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
        await settleDrop()
        XCTAssertEqual(moves, [["AAAA", "BBBB"].map(FakeBoardIdentity.uuid)], "the first finger's drop commits")
        XCTAssertEqual(order(group), ["BBBB", "AAAA"].map(FakeBoardIdentity.uuid))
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
    private func mountTextPage(split: Bool, scrollingOn textBoard: String? = nil,
                               ids: [String] = ["AAAA", "BBBB"]) async throws -> BoardGroup {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ids { await rig.boards.connect(id) }
        rig.look(at: ids[0])
        let group = try rig.boards.target(ids, mode: .stitched)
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
            await settleDrop()

            XCTAssertEqual(Array(states.prefix(2)), [.began, .changed], "split: \(split)")
            XCTAssertEqual(states.last, .ended, "split: \(split)")
            XCTAssertEqual(GroupDragTrace.shared.outcome, "commit", "split: \(split)")
            XCTAssertEqual(order(group), ["BBBB", "AAAA"].map(FakeBoardIdentity.uuid), "split: \(split)")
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
        XCTAssertEqual(order(group), ["AAAA", "BBBB"].map(FakeBoardIdentity.uuid))
        XCTAssertEqual(moves, [])
        XCTAssertFalse(recognizer.isActive)

        let next = FakeTouch(at: start, in: window, type: pressType)
        recognizer.touchesBegan([next], with: UIEvent())
        try await lift(next, recognizer)
        XCTAssertEqual(GroupDragTrace.shared.lifts, 1, "a new drag starts after a cancelled one")
        recognizer.touchesCancelled([next], with: UIEvent())
        await rig.settle()
        XCTAssertEqual(order(group), ["AAAA", "BBBB"].map(FakeBoardIdentity.uuid))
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
        XCTAssertEqual(order(group), ["AAAA", "BBBB"].map(FakeBoardIdentity.uuid))
        #endif
    }
    // MARK: - J14b: the drop, measured frame by frame

    /// J14b (owner, 2026-11-15): "如果拖的很远依然会弹一下，把另一块板子弹开。"
    /// A far drag, released, must glide into its slot like a Home Screen
    /// widget: the dragged board never passes its slot or jumps, and no
    /// other board moves after the release. Real recognizer, animations on;
    /// every board's picture layer (so the lift's scale and the drag offset
    /// count) and its drag handle (the layout slot) are sampled in window
    /// space on each display tick for 1.2 s after the release.
    func testAFarDropGlidesIntoItsSlotAndNoNeighbourMoves() async throws {
        struct Case { let name: String; let ids: [String]; let host: DropHost; let path: [CGVector] }
        let two = ["AAAA", "BBBB"], three = ["AAAA", "BBBB", "CCCC"]
        // Units of the slot pitch, from the dragged board's own centre.
        let right = [CGVector(dx: 2.5, dy: 0)], down = [CGVector(dx: 2.5, dy: 1.0)]
        let home = [CGVector(dx: 2.5, dy: 0), CGVector(dx: 0.05, dy: 0)]
        let cases = [
            Case(name: "Text page, 2 boards, 2.5 pitch right", ids: two, host: .textPage, path: right),
            Case(name: "Text page, 2 boards, 2.5 right 1.0 down", ids: two, host: .textPage, path: down),
            Case(name: "Text page, 2 boards, 2.5 right then back home", ids: two, host: .textPage, path: home),
            Case(name: "Text page, 3 boards, first 2.5 pitch right", ids: three, host: .textPage, path: right),
            Case(name: "Text page, 3 boards, first 2.5 right 1.0 down", ids: three, host: .textPage, path: down),
            Case(name: "Text page split, 2 boards, 2.5 pitch right", ids: two, host: .textPageSplit, path: right),
            // Deterministic: the reordered group reaches the preview one
            // update after the store changed, as the Text page often does.
            Case(name: "Group handed on one update late, 2 boards, 2.5 right", ids: two, host: .storeFollowingLagged, path: right),
            Case(name: "Group handed on one update late, 3 boards, 2.5 right", ids: three, host: .storeFollowingLagged, path: right),
            Case(name: "Group handed on one update late, 2 boards, far and back home", ids: two, host: .storeFollowingLagged, path: home),
            // The group arriving with the drop's own update: always smooth.
            Case(name: "Store preview, commit at once, 3 boards, 2.5 right", ids: three, host: .storeFollowing(commitDelay: 0), path: right),
            Case(name: "Store preview, reorder in the release's turn, 2 boards, 2.5 right", ids: two, host: .storeFollowingSameTurn, path: right),
            Case(name: "Store preview, commit +0.6 s, 2 boards, 2.5 right", ids: two, host: .storeFollowing(commitDelay: 0.6), path: right),
            Case(name: "List row store preview, 2 boards, 2.5 right", ids: two, host: .storeFollowingInList, path: right),
        ]
        var report: [String] = []
        for item in cases {
            GroupDragTrace.shared.reset()
            let measured = try await measureDrop(ids: item.ids, host: item.host, path: item.path)
            report.append("== \(item.name)\n" + measured.summary)
            XCTAssertLessThanOrEqual(measured.draggedOvershoot, 1, "\(item.name): the board passes its slot")
            XCTAssertLessThanOrEqual(measured.draggedRecoil, 1, "\(item.name): the board jumps away from its slot")
            // No frame moves the board further than the drop spring can in
            // that frame's time; the bug moved whole pitches at once.
            XCTAssertLessThanOrEqual(measured.worstStepExcess, 1, "\(item.name): a board jumps further than the spring steps")
            XCTAssertLessThanOrEqual(measured.neighbourMoveAfterRelease, 1, "\(item.name): a neighbour moves after the release")
            // Z1: the drop glides. A drop that lost its animation drew the
            // board in its slot on the first frame after the release.
            XCTAssertGreaterThanOrEqual(measured.glideTicks, Self.minimumGlideTicks,
                                        "\(item.name): the board snaps into its slot instead of gliding")
            XCTAssertLessThanOrEqual(measured.trackingError, 1, "\(item.name): the board leaves the pointer")
            // O6: a layer that left the window is a board the samples could
            // not see, so its motion is unchecked; and the 1.4 s after the
            // release must be sampled at a real frame rate (60 Hz gives about
            // 84; a loaded simulator still gives 30 or more; under 20 is about 14 fps), or a stall hides in the gaps.
            XCTAssertEqual(measured.lostTicks, 0, "\(item.name): a board's picture layer left the window")
            XCTAssertGreaterThanOrEqual(measured.postReleaseSamples, 20, "\(item.name): too few samples after the release")
            rig.unmount()
            rig = nil
        }
        let text = report.joined(separator: "\n")
        print("J14B-REPORT-BEGIN\n\(text)\nJ14B-REPORT-END")
    }

    private enum DropHost {
        /// The real Text page (its `onMove` reorders the store at once).
        case textPage
        /// The preview alone, following the store like the page does, its
        /// commit held back by `commitDelay` seconds.
        case storeFollowing(commitDelay: Double)
        /// The preview alone; the store reorders in the same main-thread
        /// turn as the release (the recognizer's own action), before SwiftUI
        /// updates: what the Text page does when its commit Task runs first.
        case storeFollowingSameTurn
        /// The store-following preview as a `List` row, as on the one-list
        /// Text page, committing at once (no delay) from `onMove`.
        case storeFollowingInList
        /// The real Text page, pinned preview column (iPad, wide Mac).
        case textPageSplit
        /// The store-following preview, but the reordered group reaches it
        /// one update after the store changed (handed on from `onChange`):
        /// `drag = nil` then lands while the row still has the old order.
        case storeFollowingLagged
    }

    private struct DropMeasurement {
        var summary = ""
        var pitch: CGFloat = 0
        var draggedOvershoot: CGFloat = 0
        var draggedRecoil: CGFloat = 0
        var largestJump: CGFloat = 0
        /// The most a single frame of the dragged board went past the
        /// furthest the drop spring can travel in that frame's time.
        var worstStepExcess: CGFloat = 0
        var neighbourMoveAfterRelease: CGFloat = 0
        var trackingError: CGFloat = 0
        /// Ticks on which some board's picture layer had left the window.
        var lostTicks = 0
        /// Display ticks sampled in the 1.4 s after the release.
        var postReleaseSamples = 0
        var longestGapAfterRelease: Double = 0
        /// The longest frame gap while the dropped board was still more than
        /// 1 pt from its slot: a stall there is a visible freeze (O5).
        var longestGapWhileMoving: Double = 0
        /// Frames after the release on which the dropped board was still
        /// more than 1 pt from its slot: none when it snapped there (Z1).
        var glideTicks = 0
    }

    /// The drop spring runs about 0.4 s: even a loaded simulator draws a
    /// handful of frames of it. A snap draws none.
    private static let minimumGlideTicks = 3

    private func mountStoreFollowing(_ ids: [String], commitDelay: Double?,
                                     container: StoreFollowingPreview.Container = .bare) async throws -> BoardGroup {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ids { await rig.boards.connect(id) }
        rig.look(at: ids[0])
        let group = try rig.boards.target(ids, mode: .stitched)
        rig.scope.refresh()
        let coordinator = rig.boards.coordinator
        try rig.mount(StoreFollowingPreview(groupID: group.id, container: container) { source, target in
            // nil: the test reorders the store itself, in the release's turn.
            guard let commitDelay else { return }
            if commitDelay > 0 { try await Task.sleep(for: .seconds(commitDelay)) }
            let current = rig.boards.groups.groups.first { $0.id == group.id } ?? group
            try coordinator.moveMember(group: current, from: source, to: target)
        })
        await rig.settle()
        return group
    }

    private func measureDrop(ids: [String], host: DropHost, path: [CGVector]) async throws -> DropMeasurement {
        let group: BoardGroup
        switch host {
        case .textPage: group = try await mountTextPage(split: false, ids: ids)
        case .storeFollowing(let delay): group = try await mountStoreFollowing(ids, commitDelay: delay)
        case .storeFollowingSameTurn: group = try await mountStoreFollowing(ids, commitDelay: nil)
        case .storeFollowingInList: group = try await mountStoreFollowing(ids, commitDelay: 0, container: .list)
        case .storeFollowingLagged: group = try await mountStoreFollowing(ids, commitDelay: 0, container: .lagged)
        case .textPageSplit: group = try await mountTextPage(split: true, ids: ids)
        }
        let window = try window()
        let root = try XCTUnwrap(rig.hostController?.view)
        let handles = try handles()
        XCTAssertEqual(handles.count, ids.count)
        let slotPitch = pitch(handles)
        let start = center(of: handles[0])

        // Each board's picture: the largest layer SwiftUI draws (no UIView
        // behind it) inside the board's cell; the handle covers the cell.
        let cells = handles.map { $0.convert($0.bounds, to: nil) }
        let all = Self.layers(in: root.layer, window: window)
        var pictures: [CALayer] = []
        for cell in cells {
            let inside = all.filter {
                !($0.layer.delegate is UIView) && cell.insetBy(dx: -1, dy: -1).contains($0.frame) && $0.frame.width > cell.width * 0.6
            }
            let best = try XCTUnwrap(inside.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height },
                                     "no picture layer in cell \(cell)")
            pictures.append(best.layer)
        }
        let homes = pictures.map { $0.convert($0.bounds, to: window.layer) }
        let pictureKind = pictures.first.map { "\(type(of: $0))" } ?? "?"

        let ticker = FrameTicker(window: window, root: root.layer, pictures: pictures, handles: handles, pictureSize: homes[0].size)
        ticker.start()
        let recognizer = handles[0].reorderRecognizer
        var states: [UIGestureRecognizer.State] = []
        var sameTurnCommit = "none"
        let coordinator = rig.boards.coordinator
        let store = rig.boards.groups
        let observer = RecognizerStates { state in
            states.append(state)
            // Runs right after the handle's own action (added first), so
            // after finishDrag and before SwiftUI's next update.
            guard state == .ended, case .storeFollowingSameTurn = host else { return }
            let trace = GroupDragTrace.shared.outcome
            guard trace == "commit", let current = store.groups.first(where: { $0.id == group.id }) else {
                sameTurnCommit = "skipped (outcome \(trace))"
                return
            }
            let ids = current.members.map(\.physicalBoardID)
            try? coordinator.moveMember(group: current, from: ids[0], to: ids[ids.count - 1])
            sameTurnCommit = "store reordered inside the release's action"
        }
        recognizer.addTarget(observer, action: #selector(RecognizerStates.fire(_:)))
        let touch = FakeTouch(at: start, in: window, type: pressType)
        ticker.pointer = start
        recognizer.touchesBegan([touch], with: UIEvent())
        try await lift(touch, recognizer)
        // Let the lift's scale settle so tracking compares like with like.
        try await Task.sleep(for: .milliseconds(400))
        ticker.phase = "drag"

        // A hand-speed drag: 20 steps of about a frame per leg.
        var from = touch.point
        for leg in path {
            let to = CGPoint(x: start.x + leg.dx * slotPitch, y: start.y + leg.dy * slotPitch)
            for step in 1...20 {
                let f = CGFloat(step) / 20
                let p = CGPoint(x: from.x + (to.x - from.x) * f, y: from.y + (to.y - from.y) * f)
                touch.move(to: p)
                ticker.pointer = p
                recognizer.touchesMoved([touch], with: UIEvent())
                try await Task.sleep(for: .milliseconds(16))
            }
            from = to
        }
        // Hold still at the far point so the neighbours settle, then release.
        try await Task.sleep(for: .milliseconds(300))
        ticker.markRelease()
        let releaseTime = CACurrentMediaTime()
        let releasedOrder = order(group)
        recognizer.touchesEnded([touch], with: UIEvent())
        var events: [String] = []
        var outcomeSeen = false, orderSeen = false
        while CACurrentMediaTime() - releaseTime < 1.4 {
            let t = Int((CACurrentMediaTime() - releaseTime) * 1000)
            if !outcomeSeen, !GroupDragTrace.shared.outcome.isEmpty {
                outcomeSeen = true
                events.append("outcome \(GroupDragTrace.shared.outcome) seen +\(t) ms")
            }
            if !orderSeen, order(group) != releasedOrder {
                orderSeen = true
                events.append("store order \(order(group).joined(separator: ",")) seen +\(t) ms")
            }
            try await Task.sleep(for: .milliseconds(4))
        }
        ticker.stop()
        recognizer.removeTarget(observer, action: nil)
        events.append("recognizer states " + states.map { "\($0.rawValue)" }.joined(separator: ","))
        events.append("trace " + GroupDragTrace.shared.summary)
        events.append("same-turn commit: \(sameTurnCommit)")
        events.append("picture layer \(pictureKind) \(homes[0].size)")

        return Self.analyse(ticker: ticker, ids: ids, homes: homes, pitch: slotPitch, start: start, events: events)
    }

    private static func analyse(ticker: FrameTicker, ids: [String], homes: [CGRect], pitch: CGFloat, start: CGPoint,
                                events: [String]) -> DropMeasurement {
        var m = DropMeasurement()
        m.pitch = pitch
        var lines: [String] = []
        let ticks = ticker.ticks
        guard let releaseIndex = ticks.firstIndex(where: { $0.phase == "released" }) else {
            m.summary = "no release tick"
            m.draggedOvershoot = .infinity
            return m
        }
        let rt = ticks[releaseIndex].time
        let after = Array(ticks[releaseIndex...])
        let gaps = zip(after.dropFirst(), after).map { ($0.time - $1.time) * 1000 }
        // Where the main thread stalled: each gap over two frames, ending at +ms.
        let stalls = zip(after.dropFirst(), gaps).filter { $0.1 > 34 }
            .map { String(format: "%.0f ms ending +%.0f", $0.1, ($0.0.time - rt) * 1000) }
        m.longestGapAfterRelease = gaps.max() ?? 0
        m.postReleaseSamples = after.count - 1
        lines.append(String(format: "pitch %.1f; %d ticks after release; first frame after release +%.0f ms; longest frame gap after release %.0f ms; stalls: %@",
                            pitch, after.count - 1, gaps.first ?? .nan, m.longestGapAfterRelease,
                            stalls.isEmpty ? "none" : stalls.joined(separator: ", ")))
        lines.append(events.joined(separator: "; "))
        lines.append("home centres " + homes.map { String(format: "(%.1f,%.1f)", $0.midX, $0.midY) }.joined(separator: " "))
        let lost = ticks.indices.filter { ticks[$0].pictures.contains { $0 == nil } }
        m.lostTicks = lost.count
        let extras = after.map(\.pictureLikeCount).max() ?? 0
        lines.append("picture layers detached on \(lost.count) ticks; most picture-sized layers on one tick after release: \(extras) (boards: \(ids.count))")

        // Tracking at the far point, held still: the board under the pointer.
        // Measured from the lifted picture, so the lift's scale (about the
        // cell's centre, the picture being its upper part) is not counted.
        let lifted = ticks[..<releaseIndex].last(where: { $0.phase == "lift" })?.pictures[0] ?? homes[0]
        if let held = ticks[..<releaseIndex].last(where: { $0.phase == "drag" }), let b = held.pictures[0], let p = held.pointer {
            let board = CGPoint(x: b.midX - lifted.midX, y: b.midY - lifted.midY)
            m.trackingError = hypot(board.x - p.x + start.x, board.y - p.y + start.y)
            lines.append(String(format: "held at the far point: pointer moved (%.1f,%.1f), picture moved (%.1f,%.1f), gap %.1f pt; picture %.1fx%.1f = scale %.3f",
                                p.x - start.x, p.y - start.y, board.x, board.y, m.trackingError, b.width, b.height, b.width / homes[0].width))
        }
        var lagWorst: CGFloat = 0
        for tick in ticks where tick.phase == "drag" {
            guard let b = tick.pictures[0], let p = tick.pointer else { continue }
            lagWorst = max(lagWorst, hypot(b.midX - homes[0].midX - (p.x - start.x), b.midY - homes[0].midY - (p.y - start.y)))
        }
        lines.append(String(format: "while moving: worst picture-to-pointer gap %.1f pt (the pointer is logged before its move is delivered: up to one step, %.1f pt, is lag)",
                            lagWorst, hypot(2.5 * pitch / 20, 0)))

        for (index, id) in ids.enumerated() {
            let samples = after.compactMap { tick in tick.pictures[index].map { (tick.time - rt, CGPoint(x: $0.midX, y: $0.midY)) } }
            guard let first = samples.first?.1, let final = samples.last?.1 else { continue }
            let travel = hypot(final.x - first.x, final.y - first.y)
            let startGap = travel
            var overshoot: CGFloat = 0, recoil: CGFloat = 0, maxJump: (CGFloat, Double) = (0, 0), maxAway: (CGFloat, Double) = (0, 0)
            // The previous picture, and the tick before the one it first
            // showed on: it was made after that tick. A main-thread stall
            // repeats a picture and the next one carries the stalled time.
            var previous = (first, 0.0)
            var settled: Double?
            // `.smooth(duration: 0.32)`: critically damped, its fastest speed
            // is travel × ω / e.
            let peakSpeed = travel * (2 * .pi / 0.32) / CGFloat(M_E)
            var tickBefore = 0.0
            var last: (Double, CGPoint)?
            for (t, c) in samples {
                if index == 0, t > 0, hypot(c.x - final.x, c.y - final.y) > 1 { m.glideTicks += 1 }
                if index == 0, let last, hypot(last.1.x - final.x, last.1.y - final.y) > 1 {
                    m.longestGapWhileMoving = max(m.longestGapWhileMoving, (t - last.0) * 1000)
                }
                last = (t, c)
                let jump = hypot(c.x - previous.0.x, c.y - previous.0.y)
                if jump > maxJump.0 { maxJump = (jump, t) }
                if index == 0 {
                    m.worstStepExcess = max(m.worstStepExcess, jump - peakSpeed * CGFloat(t - previous.1))
                }
                if jump > 0.01 { previous = (c, tickBefore) }
                tickBefore = t
                let away = hypot(c.x - first.x, c.y - first.y)
                if away > maxAway.0 { maxAway = (away, t) }
                if travel > 1 {
                    let ux = (final.x - first.x) / travel, uy = (final.y - first.y) / travel
                    overshoot = max(overshoot, (c.x - final.x) * ux + (c.y - final.y) * uy)
                    recoil = max(recoil, hypot(c.x - final.x, c.y - final.y) - startGap)
                }
                if settled == nil, hypot(c.x - final.x, c.y - final.y) < 0.5 { settled = t }
            }
            let role = index == 0 ? "dragged" : "neighbour"
            lines.append(String(format: "%@ %@: release (%.1f,%.1f) final (%.1f,%.1f) travel %.1f | overshoot past slot %.1f | moved further from slot than at release by %.1f | largest single-frame jump %.1f at +%.0f ms | furthest from release point %.1f at +%.0f ms | settled +%@",
                                id, role, first.x, first.y, final.x, final.y, travel, overshoot, recoil, maxJump.0, maxJump.1 * 1000,
                                maxAway.0, maxAway.1 * 1000, settled.map { String(format: "%.0f ms", $0 * 1000) } ?? "never"))
            if index == 0 {
                lines.append(String(format: "  longest frame gap while the dropped board still moved: %.0f ms; frames still gliding after the release: %d",
                                    m.longestGapWhileMoving, m.glideTicks))
            }
            lines.append("  picture ms:dx,dy from final " + samples.prefix(45).map {
                String(format: "%.0f:%.1f,%.1f", $0.0 * 1000, $0.1.x - final.x, $0.1.y - final.y)
            }.joined(separator: " "))
            let slots = after.compactMap { tick in tick.handles[index].map { (tick.time - rt, $0.midX) } }
            lines.append("  slot (handle) ms:midX " + slots.prefix(30).map { String(format: "%.0f:%.1f", $0.0 * 1000, $0.1) }.joined(separator: " "))
            m.largestJump = max(m.largestJump, maxJump.0)
            if index == 0 {
                m.draggedOvershoot = overshoot
                m.draggedRecoil = recoil
            } else {
                m.neighbourMoveAfterRelease = max(m.neighbourMoveAfterRelease, maxAway.0)
            }
        }
        m.summary = lines.joined(separator: "\n")
        return m
    }

    /// Every visible layer under `root` outside the drag handles, with its
    /// window frame.
    fileprivate static func layers(in root: CALayer, window: UIWindow) -> [(layer: CALayer, frame: CGRect)] {
        var out: [(layer: CALayer, frame: CGRect)] = []
        func walk(_ layer: CALayer) {
            if layer.delegate is BoardReorderHandleView || layer.isHidden { return }
            out.append((layer, layer.convert(layer.bounds, to: window.layer)))
            layer.sublayers?.forEach(walk)
        }
        walk(root)
        return out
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

/// The preview alone, redrawn from the store like the Text page draws it.
private struct StoreFollowingPreview: View {
    enum Container { case bare, list, lagged }

    @Environment(BoardGroupStore.self) private var store
    let groupID: UUID
    var container: Container = .bare
    let onMove: (String, String) async throws -> Void
    /// `.lagged`: the group as last handed on, one update behind the store.
    @State private var handedOn: BoardGroup?

    var body: some View {
        switch container {
        case .bare: row(current)
        case .list: List { Section { row(current) } }
        case .lagged:
            row(handedOn ?? current)
                .onChange(of: current) { _, group in handedOn = group }
        }
    }

    private var current: BoardGroup? { store.groups.first { $0.id == groupID } }

    @ViewBuilder private func row(_ group: BoardGroup?) -> some View {
        if let group {
            GroupScrollPreview(group: group, onMove: onMove)
        }
    }
}

/// Samples every board's picture layer and drag handle in window space on
/// every display tick.
private final class FrameTicker: NSObject {
    struct Tick {
        let time: CFTimeInterval
        let phase: String
        let pointer: CGPoint?
        /// nil: the layer left the window (SwiftUI re-created it).
        let pictures: [CGRect?]
        let handles: [CGRect?]
        /// Layers drawn at a picture's size: more than the boards means a
        /// duplicate (a transition) is on screen.
        let pictureLikeCount: Int
    }

    private weak var window: UIWindow?
    private let root: CALayer
    private let pictures: [CALayer]
    private let handles: [UIView]
    private let pictureSize: CGSize
    private var link: CADisplayLink?
    var phase = "lift"
    var pointer: CGPoint?
    private(set) var ticks: [Tick] = []

    init(window: UIWindow, root: CALayer, pictures: [CALayer], handles: [UIView], pictureSize: CGSize) {
        self.window = window
        self.root = root
        self.pictures = pictures
        self.handles = handles
        self.pictureSize = pictureSize
    }

    func start() {
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    /// One sample now as the last of the drag, and one as the release.
    func markRelease() {
        record()
        phase = "released"
        record()
    }

    @objc private func tick() { record() }

    private func record() {
        guard let window else { return }
        let frames = pictures.map { layer -> CGRect? in
            attached(layer, to: window.layer) ? layer.convert(layer.bounds, to: window.layer) : nil
        }
        let handleFrames = handles.map { $0.window == nil ? nil : $0.convert($0.bounds, to: nil) }
        var count = 0
        func walk(_ layer: CALayer) {
            if layer.isHidden || layer.opacity < 0.01 { return }
            if !(layer.delegate is UIView) {
                let f = layer.convert(layer.bounds, to: window.layer)
                if abs(f.width - pictureSize.width) < pictureSize.width * 0.12,
                   abs(f.height - pictureSize.height) < pictureSize.height * 0.12 { count += 1 }
            }
            layer.sublayers?.forEach(walk)
        }
        walk(root)
        ticks.append(Tick(time: CACurrentMediaTime(), phase: phase, pointer: pointer, pictures: frames,
                          handles: handleFrames, pictureLikeCount: count))
    }

    private func attached(_ layer: CALayer, to top: CALayer) -> Bool {
        var current: CALayer? = layer
        while let c = current {
            if c === top { return true }
            if c.isHidden { return false }
            current = c.superlayer
        }
        return false
    }
}

