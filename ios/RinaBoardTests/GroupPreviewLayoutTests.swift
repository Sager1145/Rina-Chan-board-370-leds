import XCTest
import SwiftUI
import UIKit
import RinaCore
@testable import RinaBoard

@MainActor
final class GroupPreviewLayoutTests: XCTestCase {
    func testReorderStatusesDoNotChangePreviewRowHeight() {
        let statuses: [BoardGroupCoordinator.MemberStatus] = [
            .connected, .ready, .playing, .uploading(progress: 0), .uploading(progress: 1),
            .error(String(repeating: "Board connection interrupted while reordering. ", count: 5)),
            .playingInOtherSet(String(repeating: "Stage set ", count: 8))
        ]
        for typeSize in [DynamicTypeSize.large, .accessibility3] {
            for width: CGFloat in [70, 110, 220] {
                let heights = statuses.map { status in
                    UIHostingController(rootView: GroupPreviewMemberStatus(status: status)
                        .environment(\.dynamicTypeSize, typeSize))
                        .sizeThatFits(in: CGSize(width: width, height: 2000)).height
                }
                XCTAssertGreaterThan(heights[0], 0)
                for height in heights {
                    XCTAssertEqual(height, heights[0], accuracy: 0.5,
                                   "A longer upload/error status must not move a \(width)pt board preview at \(typeSize)")
                }
            }
        }
    }

    /// G3: under a board, only what differs for that board is written; the
    /// group's own line states a plain connected/ready/playing member.
    func testOnlyAMemberThatDiffersWritesItsOwnStatusUnderItsBoard() {
        for status: BoardGroupCoordinator.MemberStatus in [.connected, .ready, .playing] {
            XCTAssertTrue(GroupPreviewMemberStatus.isStatedByTheGroup(status), "\(status)")
        }
        for status: BoardGroupCoordinator.MemberStatus in [.offline, .unsupported, .uploading(progress: 0.4), .playingInOtherSet("S"), .error("x")] {
            XCTAssertFalse(GroupPreviewMemberStatus.isStatedByTheGroup(status), "\(status)")
        }
    }

    /// J1: the space between two boards is one LED column of the drawn
    /// board, whatever the saved gap is (the gap drives the content only).
    func testSpacingIsOneColumnWhateverTheGap() {
        for usePhoto in [true, false] {
            let fraction = LEDBoardLayout.columnWidthFraction(usePhoto: usePhoto)
            let layout = BoardRowLayout(columnFraction: fraction, minBoardWidth: 70)
            let size = UIHostingController(rootView: layout {
                Color.red.aspectRatio(1, contentMode: .fit)
                Color.blue.aspectRatio(1, contentMode: .fit)
            }).sizeThatFits(in: CGSize(width: 70 * 2 + 70 * fraction, height: 2000))
            XCTAssertEqual(size.width, 70 * 2 + 70 * fraction, accuracy: 0.5, "photo=\(usePhoto)")
            XCTAssertEqual(BoardRowLayout.spacing(boardWidth: 100, columnFraction: fraction), 100 * fraction, accuracy: 0.001)
        }
    }

    /// J1 placement: slots are one column apart for three boards.
    func testSlotsAreOneColumnApart() {
        let fraction = LEDBoardLayout.columnWidthFraction(usePhoto: false)
        let xs = BoardRowLayout.slotXs(boardWidth: 100, columnFraction: fraction, count: 3, startX: 5)
        XCTAssertEqual(xs.count, 3)
        XCTAssertEqual(xs[0], 5, accuracy: 0.001)
        XCTAssertEqual(xs[1] - xs[0], 100 * (1 + fraction), accuracy: 0.001)
        XCTAssertEqual(xs[2] - xs[1], 100 * (1 + fraction), accuracy: 0.001)
        let layout = BoardRowLayout(columnFraction: fraction, minBoardWidth: 70)
        let size = UIHostingController(rootView: layout {
            Color.red.aspectRatio(1, contentMode: .fit)
            Color.blue.aspectRatio(1, contentMode: .fit)
            Color.green.aspectRatio(1, contentMode: .fit)
        }).sizeThatFits(in: CGSize(width: 70 * 3 + 2 * 70 * fraction, height: 2000))
        XCTAssertEqual(size.width, 70 * 3 + 2 * 70 * fraction, accuracy: 0.5)
    }

    /// J9: only the paused member's tile holds its last frame.
    func testOnlyAPausedTileHoldsItsLastFrame() {
        var lit = PackedFrame()
        lit.set(0)
        let dark = PackedFrame()
        let holds = GroupTileHolds()
        XCTAssertEqual(holds.frame(for: "a", live: lit, isLive: true, paused: false), lit)
        XCTAssertEqual(holds.frame(for: "b", live: lit, isLive: true, paused: false), lit)
        // a pauses: it keeps `lit`; b keeps following the live frames.
        XCTAssertEqual(holds.frame(for: "a", live: dark, isLive: true, paused: true), lit)
        XCTAssertEqual(holds.frame(for: "b", live: dark, isLive: true, paused: false), dark)
        // a resumes by itself.
        XCTAssertEqual(holds.frame(for: "a", live: dark, isLive: true, paused: false), dark)
    }

    /// A blank from a not-live member is never held: live, then not live,
    /// then paused still shows the lit frame. A reset forgets it.
    func testBlankOfANotLiveMemberIsNotHeld() {
        var lit = PackedFrame()
        lit.set(0)
        let holds = GroupTileHolds()
        _ = holds.frame(for: "a", live: lit, isLive: true, paused: false)
        _ = holds.frame(for: "a", live: PackedFrame(), isLive: false, paused: false)
        XCTAssertEqual(holds.frame(for: "a", live: PackedFrame(), isLive: false, paused: true), lit)
        holds.reset()
        XCTAssertEqual(holds.frame(for: "a", live: PackedFrame(), isLive: false, paused: true), PackedFrame())
    }

    /// A new lift waits for the previous drop (drag still held) to finish.
    func testNoNewLiftWhileThePreviousDropIsCommitting() {
        XCTAssertTrue(GroupScrollPreview.mayLift(isStarting: false, dragReleased: nil))
        XCTAssertFalse(GroupScrollPreview.mayLift(isStarting: false, dragReleased: false))
        XCTAssertFalse(GroupScrollPreview.mayLift(isStarting: false, dragReleased: true))
        XCTAssertFalse(GroupScrollPreview.mayLift(isStarting: true, dragReleased: nil))
    }
}
