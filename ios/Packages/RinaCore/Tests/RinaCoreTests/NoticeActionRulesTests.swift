import XCTest
@testable import RinaCore

final class NoticeActionRulesTests: XCTestCase {
    // MARK: Disabled action is never promised

    func testAnEnabledActionSaysWhatItWouldDo() {
        XCTAssertEqual(NoticeLayoutRules.actionLine(hasAction: true, isEnabled: true, isReading: false,
                                                    disabledReason: "ignored"), .consequence)
        XCTAssertTrue(NoticeLayoutRules.actionIsAvailable(hasAction: true, isEnabled: true, isReading: false))
    }

    func testADisabledActionShowsThePagesReasonNotThePromise() {
        let line = NoticeLayoutRules.actionLine(hasAction: true, isEnabled: false, isReading: false,
                                                disabledReason: "Nothing to play")
        XCTAssertEqual(line, .reason("Nothing to play"))
        XCTAssertFalse(NoticeLayoutRules.actionIsAvailable(hasAction: true, isEnabled: false, isReading: false))
    }

    func testADisabledActionWithNoReasonStillDoesNotPromiseTheAction() {
        for reason in [nil, ""] as [String?] {
            XCTAssertEqual(NoticeLayoutRules.actionLine(hasAction: true, isEnabled: false, isReading: false,
                                                        disabledReason: reason), .unavailable)
        }
    }

    func testWhileTheBoardsAreBeingReadTheActionIsOffAndSaysSo() {
        XCTAssertEqual(NoticeLayoutRules.actionLine(hasAction: true, isEnabled: true, isReading: true,
                                                    disabledReason: nil), .reading)
        XCTAssertFalse(NoticeLayoutRules.actionIsAvailable(hasAction: true, isEnabled: true, isReading: true))
    }

    func testAPageWithoutAnActionKeepsItsConsequenceLine() {
        XCTAssertEqual(NoticeLayoutRules.actionLine(hasAction: false, isEnabled: false, isReading: false,
                                                    disabledReason: "x"), .consequence)
    }

    // MARK: Details title

    func testDetailsTitleHasNoTrailingEllipsis() {
        XCTAssertEqual(NoticeLayoutRules.detailsTitle(headline: "让这些面板离开拼接并显示…"), "让这些面板离开拼接并显示")
        XCTAssertEqual(NoticeLayoutRules.detailsTitle(headline: "Reading... "), "Reading")
        XCTAssertEqual(NoticeLayoutRules.detailsTitle(headline: "所有面板：拼接 1/3"), "所有面板：拼接 1/3")
    }

    // MARK: Caption inside the On Board picture

    func testAStitchedBoardGetsACaptionOnlyWhenThePlaceholderTextIsNotDrawn() {
        let stitched = OutputArbitration.BoardMode.stitched(slot: 0, phase: .playing)
        XCTAssertEqual(NoticeLayoutRules.onBoardCaption(mode: stitched, placeholderTextShown: false), .stitchedText)
        XCTAssertEqual(NoticeLayoutRules.onBoardCaption(mode: stitched, placeholderTextShown: true), .none)
        XCTAssertEqual(NoticeLayoutRules.onBoardCaption(mode: .textScroll, placeholderTextShown: false), .none)
        XCTAssertEqual(NoticeLayoutRules.onBoardCaption(mode: .manualFace, placeholderTextShown: false), .none)
    }

    // MARK: Why a page's action is off

    func testPerformanceBlocks() {
        XCTAssertNil(PageActionBlock.performance(isPlaying: false, canPlay: true))
        XCTAssertEqual(PageActionBlock.performance(isPlaying: false, canPlay: false), .nothingToPlay)
        XCTAssertEqual(PageActionBlock.performance(isPlaying: true, canPlay: true), .running)
    }

    func testVideoBlocks() {
        XCTAssertNil(PageActionBlock.video(isPlaying: false, hasVideo: true, isLoading: false))
        XCTAssertEqual(PageActionBlock.video(isPlaying: false, hasVideo: false, isLoading: false), .noVideo)
        XCTAssertEqual(PageActionBlock.video(isPlaying: false, hasVideo: false, isLoading: true), .loadingVideo)
        XCTAssertEqual(PageActionBlock.video(isPlaying: true, hasVideo: true, isLoading: false), .running)
    }

    func testLipSyncBlocksInTheOrderTheyMatter() {
        func block(connected: Bool = true, running: Bool = false, calibrating: Bool = false,
                   starting: Bool = false, library: Bool = true) -> PageActionBlock? {
            PageActionBlock.lipSync(isConnected: connected, isRunning: running, isCalibrating: calibrating,
                                    isStarting: starting, hasLibrary: library)
        }
        XCTAssertNil(block())
        XCTAssertEqual(block(running: true), .running)
        XCTAssertEqual(block(connected: false), .notConnected)
        XCTAssertEqual(block(calibrating: true), .calibrating)
        XCTAssertEqual(block(starting: true), .starting)
        XCTAssertEqual(block(library: false), .noFaceLibrary)
    }
}
