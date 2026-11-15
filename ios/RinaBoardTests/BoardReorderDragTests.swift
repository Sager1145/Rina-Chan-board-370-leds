import CoreGraphics
import UIKit
import XCTest
@testable import RinaBoard

/// B6/B7: the reorder drag of the group preview, without SwiftUI: where the
/// dragged board would go, what a drop does, and what a locked layout refuses.
@MainActor
final class BoardReorderDragTests: XCTestCase {
    /// Boards 100 pt wide, laid out left to right with `gaps` after each slot.
    private func frames(_ ids: [String], gaps: [CGFloat] = []) -> [String: CGRect] {
        var x: CGFloat = 0
        var result: [String: CGRect] = [:]
        for (index, id) in ids.enumerated() {
            result[id] = CGRect(x: x, y: 0, width: 100, height: 60)
            x += 100 + (index < gaps.count ? gaps[index] : 10)
        }
        return result
    }

    private func drag(_ source: String, _ ids: [String], gaps: [CGFloat] = [], locked: Bool = false) throws -> BoardReorderDrag {
        try XCTUnwrap(BoardReorderDrag(sourceID: source, ids: ids, frames: frames(ids, gaps: gaps), locked: locked))
    }

    func testDraggingRightSlidesTheNeighboursLeftAndTheDropCommitsOnce() throws {
        var drag = try drag("A", ["A", "B", "C"])
        drag.move(to: CGSize(width: 110, height: 0))
        XCTAssertEqual(drag.previewIDs, ["B", "A", "C"])
        drag.move(to: CGSize(width: 220, height: 0))
        XCTAssertEqual(drag.previewIDs, ["B", "C", "A"])
        XCTAssertEqual(drag.translation, CGSize(width: 220, height: 0), "the board follows the pointer directly")
        XCTAssertEqual(drag.end(), .commit(sourceID: "A", targetID: "C"))
    }

    func testDraggingLeftSlidesTheNeighboursRight() throws {
        var drag = try drag("C", ["A", "B", "C"])
        drag.move(to: CGSize(width: -220, height: 0))
        XCTAssertEqual(drag.previewIDs, ["C", "A", "B"])
        XCTAssertEqual(drag.end(), .commit(sourceID: "C", targetID: "A"))
    }

    func testUnequalGapsUseTheMeasuredSlots() throws {
        // Slot centres 50, 150, 390: a wide gap after the second board.
        var drag = try drag("A", ["A", "B", "C"], gaps: [0, 140])
        drag.move(to: CGSize(width: 200, height: 0))
        XCTAssertEqual(drag.previewIDs, ["B", "A", "C"], "250 is still nearer the second slot (150) than the third (390)")
        drag.move(to: CGSize(width: 300, height: 0))
        XCTAssertEqual(drag.previewIDs, ["B", "C", "A"])
    }

    func testTheInsertionPointDoesNotFlipFlopAtTheMidpoint() throws {
        var drag = try drag("A", ["A", "B"])
        drag.move(to: CGSize(width: 57, height: 0))
        XCTAssertEqual(drag.previewIDs, ["A", "B"], "2 pt past the midpoint is not yet a new slot")
        drag.move(to: CGSize(width: 65, height: 0))
        XCTAssertEqual(drag.previewIDs, ["B", "A"])
        drag.move(to: CGSize(width: 53, height: 0))
        XCTAssertEqual(drag.previewIDs, ["B", "A"], "2 pt back over the midpoint keeps the new slot")
        drag.move(to: CGSize(width: 45, height: 0))
        XCTAssertEqual(drag.previewIDs, ["A", "B"])
    }

    func testDraggingPastEitherEndClampsAndVerticalMovementIsIgnored() throws {
        var drag = try drag("B", ["A", "B", "C"])
        drag.move(to: CGSize(width: 10_000, height: 0))
        XCTAssertEqual(drag.previewIDs, ["A", "C", "B"])
        drag.move(to: CGSize(width: -10_000, height: 0))
        XCTAssertEqual(drag.previewIDs, ["B", "A", "C"])
        drag.move(to: CGSize(width: 0, height: 400))
        XCTAssertEqual(drag.previewIDs, ["A", "B", "C"])
        XCTAssertEqual(drag.translation, CGSize(width: 0, height: 400))
    }

    func testReleasingInTheStartSlotMovesNothing() throws {
        var drag = try drag("A", ["A", "B", "C"])
        drag.move(to: CGSize(width: 30, height: 12))
        XCTAssertEqual(drag.end(), .springBack(.noMove))
    }

    /// B6: while the text scrolls the board still follows the pointer one to
    /// one, but nobody makes room and the drop springs back.
    func testALockedDragFollowsThePointerButNeverReorders() throws {
        var drag = try drag("A", ["A", "B", "C"], locked: true)
        drag.move(to: CGSize(width: 220, height: 5))
        XCTAssertEqual(drag.translation, CGSize(width: 220, height: 5), "no rubber band")
        XCTAssertEqual(drag.previewIDs, ["A", "B", "C"])
        XCTAssertEqual(drag.end(), .springBack(.locked))
    }

    func testLockingMidDragPutsTheNeighboursBackAndUnlockingResumes() throws {
        var drag = try drag("A", ["A", "B", "C"])
        drag.move(to: CGSize(width: 110, height: 0))
        XCTAssertEqual(drag.previewIDs, ["B", "A", "C"])
        drag.setLocked(true)
        XCTAssertEqual(drag.previewIDs, ["A", "B", "C"])
        XCTAssertEqual(drag.end(), .springBack(.locked))
        drag.setLocked(false)
        XCTAssertEqual(drag.previewIDs, ["B", "A", "C"])
        XCTAssertEqual(drag.end(), .commit(sourceID: "A", targetID: "B"))
    }

    func testADragNeedsEveryBoardsFrame() {
        var partial = frames(["A", "B"])
        partial["B"] = nil
        XCTAssertNil(BoardReorderDrag(sourceID: "A", ids: ["A", "B"], frames: partial, locked: false))
        XCTAssertNil(BoardReorderDrag(sourceID: "Z", ids: ["A", "B"], frames: frames(["A", "B"]), locked: false))
    }

    /// The drop commits through the group store's own insertion move: for
    /// every source and destination the store ends in the order the preview showed.
    func testEveryCommitGivesTheStoreTheOrderThePreviewShowed() throws {
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        for count in 2...5 {
            let ids = (0..<count).map { "M\($0)" }
            let centers = ids.map { frames(ids)[$0]!.midX }
            for source in ids.indices {
                for destination in ids.indices {
                    var drag = try drag(ids[source], ids)
                    drag.move(to: CGSize(width: centers[destination] - centers[source], height: 0))
                    switch drag.end() {
                    case .commit(let sourceID, let targetID):
                        let group = store.create(name: "Order \(count) \(source) \(destination)")
                        for id in ids { try store.addMember(groupID: group.id, member: .init(physicalBoardID: id, displayName: id)) }
                        store.moveMember(groupID: group.id, from: ids.firstIndex(of: sourceID)!, to: ids.firstIndex(of: targetID)!)
                        let after = store.groups.first { $0.id == group.id }!.members.map(\.physicalBoardID)
                        XCTAssertEqual(after, drag.previewIDs, "\(count) boards, \(source) → \(destination)")
                        store.remove(id: group.id)
                    case .springBack(let reason):
                        XCTAssertEqual(source, destination)
                        XCTAssertEqual(reason, .noMove)
                    }
                }
            }
        }
    }

    // MARK: - When a press becomes a drag

    /// Mac (mouse or trackpad): a plain click-and-drag starts at once after
    /// a small movement, with no hold.
    func testAPointerDragStartsAfterASmallMoveWithNoHold() {
        let press = BoardReorderPress(policy: .pointer, start: .zero, startTime: 10)
        XCTAssertEqual(press.decide(at: CGPoint(x: 3, y: 0), time: 10.01), .wait)
        XCTAssertEqual(press.decide(at: CGPoint(x: 4, y: 0), time: 10.01), .begin)
        XCTAssertEqual(press.decide(at: CGPoint(x: 0, y: 0), time: 15), .wait, "holding still is not a drag")
    }

    /// iPhone and iPad (touch): a long press lifts the board; a quick swipe
    /// moves too far first and is left to the scroll view.
    func testATouchDragNeedsALongPressAndASwipeFails() {
        let press = BoardReorderPress(policy: .touch, start: .zero, startTime: 10)
        XCTAssertEqual(press.decide(at: CGPoint(x: 2, y: 1), time: 10.1), .wait)
        XCTAssertEqual(press.decide(at: CGPoint(x: 2, y: 1), time: 10 + BoardReorderPress.touchHold), .begin)
        XCTAssertEqual(press.decide(at: CGPoint(x: 12, y: 0), time: 10.05), .fail)
    }

    func testThePolicyFollowsTheInputDevice() {
        #if targetEnvironment(macCatalyst)
        for type in [UITouch.TouchType.direct, .indirect, .pencil, .indirectPointer] {
            XCTAssertEqual(BoardReorderPress.policy(for: type), .pointer, "every Mac press is the mouse or trackpad")
        }
        #else
        XCTAssertEqual(BoardReorderPress.policy(for: .direct), .touch)
        XCTAssertEqual(BoardReorderPress.policy(for: .pencil), .touch)
        XCTAssertEqual(BoardReorderPress.policy(for: .indirectPointer), .pointer)
        #endif
    }

    func testTheRecognizerLeavesTouchesAndScrollWheelsAlone() {
        let recognizer = BoardReorderGestureRecognizer(target: nil, action: nil)
        XCTAssertFalse(recognizer.cancelsTouchesInView)
        XCTAssertFalse(recognizer.delaysTouchesBegan)
        let scroll = UIScrollView()
        XCTAssertFalse(recognizer.shouldBeRequiredToFail(by: scroll.panGestureRecognizer),
                       "with no press on a board, a scroll (wheel, trackpad) never waits for the drag")
        XCTAssertFalse(recognizer.shouldBeRequiredToFail(by: UITapGestureRecognizer()))
    }
}
