import XCTest
@testable import RinaBoard

/// The pure decisions behind the iPhone audit fixes (spec section G).
final class IPhoneAuditPolicyTests: XCTestCase {
    /// G5: one term for the Settings tab and its page.
    func testSettingsTabAndPageShareOneSimplifiedChineseName() {
        var title = AppTab.settingsTitle
        title.locale = Locale(identifier: "zh-Hans")
        XCTAssertEqual(String(localized: title), "设置")
    }

    /// G6: the floating card is not drawn over Settings.
    func testTheCardIsHiddenOnSettingsOnly() {
        for tab in AppTab.allCases {
            XCTAssertEqual(ControlCenterPlacement.showsCard(on: tab, placement: .menuCard), tab != .settings)
            XCTAssertFalse(ControlCenterPlacement.showsCard(on: tab, placement: .previewColumn))
            XCTAssertFalse(ControlCenterPlacement.showsCard(on: tab, placement: .statusToolbar))
        }
    }

    /// G1: the phone preview takes about 30% of the screen.
    func testPhonePreviewCapIsAboutThirtyPercentOfTheScreen() {
        XCTAssertEqual(PhonePreviewHeight.cap(screenHeight: 667), 200)
        XCTAssertEqual(PhonePreviewHeight.cap(screenHeight: 874), 262)
        XCTAssertEqual(PhonePreviewHeight.cap(screenHeight: 956), 287)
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
