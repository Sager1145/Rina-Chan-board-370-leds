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
        XCTAssertEqual(NoticeLayoutRules.buttonTitle(full: "Switch to Lip Sync and Start…", short: "Switch", compact: true), "Switch")
        XCTAssertEqual(NoticeLayoutRules.buttonTitle(full: "Switch to Lip Sync and Start…", short: "Switch", compact: false),
                       "Switch to Lip Sync and Start…")
        XCTAssertEqual(NoticeLayoutRules.buttonTitle(full: "接管…", short: nil, compact: true), "接管…")
    }

    func testPageActionHiddenOnlyWhileNoticeOffersIt() {
        XCTAssertFalse(NoticeLayoutRules.showsPageOwnSwitchAction(noticeOnPreview: true, switchPending: true))
        XCTAssertTrue(NoticeLayoutRules.showsPageOwnSwitchAction(noticeOnPreview: true, switchPending: false))
        XCTAssertTrue(NoticeLayoutRules.showsPageOwnSwitchAction(noticeOnPreview: false, switchPending: true))
    }

    func testBottomInsetClearsTheCard() {
        XCTAssertEqual(NoticeLayoutRules.bottomInset(cardIsFloating: false), 0)
        XCTAssertGreaterThanOrEqual(NoticeLayoutRules.bottomInset(cardIsFloating: true),
                                    NoticeLayoutRules.controlCenterCardRestingHeight)
    }
}
