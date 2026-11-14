import XCTest
import SwiftUI
import UIKit
@testable import RinaBoard

@MainActor
final class GroupPreviewLayoutTests: XCTestCase {
    func testReorderStatusesDoNotChangePreviewRowHeight() {
        let statuses: [BoardGroupCoordinator.MemberStatus] = [
            .connected, .ready, .playing, .uploading(progress: 0), .uploading(progress: 1),
            .error(String(repeating: "Board connection interrupted while reordering. ", count: 5))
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

    /// The preview must draw every gap step, with the board photo on and off.
    func testSpacingGrowsWithTheGapWithPhotoOnAndOff() {
        for usePhoto in [true, false] {
            let fraction = LEDBoardLayout.columnWidthFraction(usePhoto: usePhoto)
            var previous: CGFloat = -1
            // 0 and 1 both mean "one column": boards never touch.
            for gap in [1, 2, 4, 10, 16, 22] {
                let spacing = BoardRowLayout.spacing(gapColumns: gap, boardWidth: 100, columnFraction: fraction)
                XCTAssertGreaterThan(spacing, previous, "gap \(gap) photo=\(usePhoto)")
                previous = spacing
            }
            XCTAssertGreaterThan(
                BoardRowLayout.spacing(gapColumns: 10, boardWidth: 100, columnFraction: fraction),
                BoardRowLayout.spacing(gapColumns: 0, boardWidth: 100, columnFraction: fraction) * 2
            )
        }
    }
}
