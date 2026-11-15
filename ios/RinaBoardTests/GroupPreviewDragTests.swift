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
}
