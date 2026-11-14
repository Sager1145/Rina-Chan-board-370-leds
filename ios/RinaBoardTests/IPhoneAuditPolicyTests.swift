import XCTest
import SwiftUI
@testable import RinaBoard

/// The pure decisions behind the iPhone audit fixes (spec section G).
final class IPhoneAuditPolicyTests: XCTestCase {
    /// G5: one term for the Settings tab and its page.
    func testSettingsTabAndPageShareOneSimplifiedChineseName() {
        var title = AppTab.settingsTitle
        title.locale = Locale(identifier: "zh-Hans")
        XCTAssertEqual(String(localized: title), "设置")
    }

    /// G6: the floating card is not drawn over Settings. `RootTabView` puts
    /// the card on a tab through `ControlCenterTabCard`, which asks this.
    func testTheCardIsHiddenOnSettingsOnly() {
        for tab in AppTab.allCases {
            XCTAssertEqual(tab.hasControlCenterCard, tab != .settings, "\(tab)")
        }
    }

    /// G1: the phone preview takes about 30% of the screen.
    func testPhonePreviewCapIsAboutThirtyPercentOfTheScreen() {
        XCTAssertEqual(PhonePreviewHeight.cap(screenHeight: 667), 200)
        XCTAssertEqual(PhonePreviewHeight.cap(screenHeight: 874), 262)
        XCTAssertEqual(PhonePreviewHeight.cap(screenHeight: 956), 287)
    }

    /// G1 on 文字: a group's row of boards obeys the cap, narrowing the
    /// boards and staying centred, instead of taking its full-width height.
    func testAGroupRowNarrowsToTheHeightCap() {
        func fitted(maxHeight: CGFloat) -> CGSize {
            let layout = BoardRowLayout(gapColumns: [], columnFraction: 0.02, minBoardWidth: 10, maxHeight: maxHeight)
            let row = layout {
                Color.red.aspectRatio(1, contentMode: .fit)
                Color.blue.aspectRatio(1, contentMode: .fit)
            }
            return UIHostingController(rootView: row).sizeThatFits(in: CGSize(width: 400, height: 2000))
        }
        let free = fitted(maxHeight: .infinity)
        let capped = fitted(maxHeight: 100)
        XCTAssertGreaterThan(free.height, 150)
        XCTAssertLessThanOrEqual(capped.height, 100.5)
        XCTAssertLessThan(capped.width, free.width)
    }

    /// G4: command chips wrap on a compact width instead of shrinking.
    func testChipRowsWrapOnACompactWidth() {
        XCTAssertEqual(ChipRowPolicy.columns(chipCount: 4, isCompactWidth: false, isLargeType: false), 4)
        XCTAssertEqual(ChipRowPolicy.columns(chipCount: 5, isCompactWidth: false, isLargeType: false), 5)
        XCTAssertEqual(ChipRowPolicy.columns(chipCount: 4, isCompactWidth: true, isLargeType: false), 2)
        XCTAssertEqual(ChipRowPolicy.columns(chipCount: 5, isCompactWidth: true, isLargeType: false), 3)
        XCTAssertEqual(ChipRowPolicy.columns(chipCount: 5, isCompactWidth: true, isLargeType: true), 2)
        XCTAssertEqual(ChipRowPolicy.columns(chipCount: 1, isCompactWidth: true, isLargeType: true), 1)
    }
}
