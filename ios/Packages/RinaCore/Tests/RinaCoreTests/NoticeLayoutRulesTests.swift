import XCTest
@testable import RinaCore

final class NoticeLayoutRulesTests: XCTestCase {
    func testCompactWhenDraftNarrowOrShort() {
        XCTAssertTrue(NoticeLayoutRules.usesCompactLayout(overDraft: true, isCompactWidth: false, previewHeight: 500))
        XCTAssertTrue(NoticeLayoutRules.usesCompactLayout(overDraft: false, isCompactWidth: true, previewHeight: 500))
        XCTAssertTrue(NoticeLayoutRules.usesCompactLayout(overDraft: false, isCompactWidth: false, previewHeight: 239))
        XCTAssertFalse(NoticeLayoutRules.usesCompactLayout(overDraft: false, isCompactWidth: false, previewHeight: 240))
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
