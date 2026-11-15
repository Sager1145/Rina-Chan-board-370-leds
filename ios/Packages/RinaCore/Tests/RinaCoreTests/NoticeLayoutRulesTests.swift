import XCTest
@testable import RinaCore

final class NoticeLayoutRulesTests: XCTestCase {
    func testStripShowsTheReasonLineOnlyWhenItFitsInAQuarter() {
        XCTAssertEqual(NoticeLayoutRules.stripLineCount(previewHeight: 500), 2)
        XCTAssertEqual(NoticeLayoutRules.stripLineCount(previewHeight: NoticeLayoutRules.twoLineStripHeight * 4), 2)
        XCTAssertEqual(NoticeLayoutRules.stripLineCount(previewHeight: NoticeLayoutRules.twoLineStripHeight * 4 - 1), 1)
        XCTAssertEqual(NoticeLayoutRules.stripLineCount(previewHeight: 150), 1)
    }

    func testStripNeverTakesMoreThanAQuarterOfAPreviewThatHasRoom() {
        for height in [200.0, 255, 400, 700] {
            let lines = NoticeLayoutRules.stripLineCount(previewHeight: height)
            let strip = lines == 2 ? NoticeLayoutRules.twoLineStripHeight : NoticeLayoutRules.oneLineStripHeight
            XCTAssertLessThanOrEqual(strip, NoticeLayoutRules.maxStripHeight(previewHeight: height), "\(height)")
            XCTAssertLessThanOrEqual(strip, height * NoticeLayoutRules.maxStripFraction, "\(height)")
        }
        XCTAssertEqual(NoticeLayoutRules.maxStripHeight(previewHeight: 100), NoticeLayoutRules.oneLineStripHeight,
                       "a tiny preview still gets its one line")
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
