import XCTest
@testable import RinaCore

final class NoticeLayoutRulesTests: XCTestCase {
    func testStripFormFollowsWhatAQuarterOfThePreviewHolds() {
        XCTAssertEqual(NoticeLayoutRules.stripLayout(previewHeight: 500), .twoLine)
        XCTAssertEqual(NoticeLayoutRules.stripLayout(previewHeight: NoticeLayoutRules.twoLineStripHeight * 4), .twoLine)
        XCTAssertEqual(NoticeLayoutRules.stripLayout(previewHeight: NoticeLayoutRules.twoLineStripHeight * 4 - 1), .oneLine)
        XCTAssertEqual(NoticeLayoutRules.stripLayout(previewHeight: NoticeLayoutRules.oneLineStripHeight * 4), .oneLine)
        XCTAssertEqual(NoticeLayoutRules.stripLayout(previewHeight: NoticeLayoutRules.oneLineStripHeight * 4 - 1), .minimal)
        XCTAssertEqual(NoticeLayoutRules.stripLayout(previewHeight: 100), .minimal)
    }

    func testStripNeverTakesMoreThanAQuarterOfAPreviewThatHasRoom() {
        for height in [184.0, 200, 255, 400, 700] {
            XCTAssertLessThanOrEqual(NoticeLayoutRules.maxStripHeight(previewHeight: height),
                                     height * NoticeLayoutRules.maxStripFraction, "\(height)")
        }
    }

    func testAShortPreviewGetsTheMinimalRowNotAFullStrip() {
        for height in [60.0, 100, 150, 183] {
            XCTAssertEqual(NoticeLayoutRules.maxStripHeight(previewHeight: height), NoticeLayoutRules.minimalStripHeight, "\(height)")
        }
        XCTAssertLessThan(NoticeLayoutRules.minimalStripHeight, NoticeLayoutRules.oneLineStripHeight)
    }

    func testButtonTitleIsShortOnlyInCompact() {
        XCTAssertEqual(NoticeLayoutRules.buttonTitle(full: "Switch to Lip Sync and Start…", short: "Switch…", compact: true), "Switch…")
        XCTAssertEqual(NoticeLayoutRules.buttonTitle(full: "Switch to Lip Sync and Start…", short: "Switch…", compact: false),
                       "Switch to Lip Sync and Start…")
    }

    func testSwitchKindNamesTheConsequence() {
        XCTAssertEqual(NoticeLayoutRules.switchKind(asks: false, leavesStitch: false, takesOver: false), .switchesMode(asks: false))
        XCTAssertEqual(NoticeLayoutRules.switchKind(asks: true, leavesStitch: false, takesOver: false), .switchesMode(asks: true))
        XCTAssertEqual(NoticeLayoutRules.switchKind(asks: true, leavesStitch: true, takesOver: false), .leavesStitch)
        XCTAssertEqual(NoticeLayoutRules.switchKind(asks: true, leavesStitch: true, takesOver: true), .takesOver)
    }

    func testPageActionHiddenOnlyWhileNoticeOffersIt() {
        XCTAssertFalse(NoticeLayoutRules.showsPageOwnSwitchAction(noticeOnPreview: true, switchPending: true))
        XCTAssertTrue(NoticeLayoutRules.showsPageOwnSwitchAction(noticeOnPreview: true, switchPending: false))
        XCTAssertTrue(NoticeLayoutRules.showsPageOwnSwitchAction(noticeOnPreview: false, switchPending: true))
    }

    func testBottomInsetClearsTheCard() {
        XCTAssertEqual(NoticeLayoutRules.bottomInset(cardIsFloating: true, cardHeight: 84), 84 + NoticeLayoutRules.controlCenterCardGap)
        XCTAssertEqual(NoticeLayoutRules.bottomInset(cardIsFloating: false, cardHeight: 84), 0)
    }
}
