import XCTest
import SwiftUI
import UIKit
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

    /// J9: only the paused member's tile holds its last frame.
    func testOnlyAPausedTileHoldsItsLastFrame() {
        var lit = PackedFrame()
        lit.set(0)
        let dark = PackedFrame()
        let holds = GroupTileHolds()
        XCTAssertEqual(holds.frame(for: "a", live: lit, paused: false), lit)
        XCTAssertEqual(holds.frame(for: "b", live: lit, paused: false), lit)
        // a pauses: it keeps `lit`; b keeps following the live frames.
        XCTAssertEqual(holds.frame(for: "a", live: dark, paused: true), lit)
        XCTAssertEqual(holds.frame(for: "b", live: dark, paused: false), dark)
        // a resumes by itself.
        XCTAssertEqual(holds.frame(for: "a", live: dark, paused: false), dark)
    }

    /// A new lift waits for the previous drop (drag still held) to finish.
    func testNoNewLiftWhileThePreviousDropIsCommitting() {
        XCTAssertFalse(GroupScrollPreview.mayLift(isStarting: false, hasDrag: true))
        XCTAssertFalse(GroupScrollPreview.mayLift(isStarting: true, hasDrag: false))
        XCTAssertTrue(GroupScrollPreview.mayLift(isStarting: false, hasDrag: false))
    }
}
