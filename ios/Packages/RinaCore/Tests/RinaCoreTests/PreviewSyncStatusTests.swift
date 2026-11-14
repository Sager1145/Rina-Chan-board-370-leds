import XCTest
@testable import RinaCore

/// C7/A10: the line under the expression preview only says "synced" when
/// the picture is what the board last reported, after a real send.
final class PreviewSyncStatusTests: XCTestCase {
    private func lit(_ n: Int) -> PackedFrame {
        var frame = PackedFrame()
        for led in 0..<n { frame.set(led) }
        return frame
    }
    private let read = Date(timeIntervalSince1970: 1_000)

    func testAnUnsentDraftIsUnsentWhateverTheBoardShows() {
        let status = PreviewSyncStatus.forDraft(hasUnsentChanges: true, isConnected: true, wasSent: true, isFromBoard: false, boardShowsFace: true,
                                                draft: lit(3), boardFrame: lit(3), readAt: read)
        XCTAssertEqual(status.state, .unsent)
    }

    func testNothingSentYetIsNeverSyncedEvenWhenTheFramesAreEqual() {
        let status = PreviewSyncStatus.forDraft(hasUnsentChanges: false, isConnected: true, wasSent: false, isFromBoard: false, boardShowsFace: true,
                                                draft: lit(3), boardFrame: lit(3), readAt: read)
        XCTAssertEqual(status.state, .notSynced)
        XCTAssertEqual(status.readAt, read)
    }

    func testAnEmptyDraftIsNeverSynced() {
        let status = PreviewSyncStatus.forDraft(hasUnsentChanges: false, isConnected: true, wasSent: true, isFromBoard: false, boardShowsFace: true,
                                                draft: PackedFrame(), boardFrame: PackedFrame(), readAt: nil)
        XCTAssertEqual(status.state, .notSynced)
    }

    func testSentAndEqualToWhatTheBoardReportedIsSynced() {
        let status = PreviewSyncStatus.forDraft(hasUnsentChanges: false, isConnected: true, wasSent: true, isFromBoard: false, boardShowsFace: true,
                                                draft: lit(3), boardFrame: lit(3), readAt: read)
        XCTAssertEqual(status.state, .synced)
    }

    func testSentButTheBoardShowsSomethingElseIsNotSynced() {
        let status = PreviewSyncStatus.forDraft(hasUnsentChanges: false, isConnected: true, wasSent: true, isFromBoard: false, boardShowsFace: true,
                                                draft: lit(3), boardFrame: lit(4), readAt: read)
        XCTAssertEqual(status.state, .notSynced)
    }

    func testNotConnectedIsNotConnected() {
        let status = PreviewSyncStatus.forDraft(hasUnsentChanges: false, isConnected: false, wasSent: true, isFromBoard: false, boardShowsFace: true,
                                                draft: lit(3), boardFrame: lit(3), readAt: read)
        XCTAssertEqual(status.state, .notConnected)
    }

    func testASentPictureGoesStaleWhenTheBoardStopsShowingAFace() {
        let status = PreviewSyncStatus.forDraft(hasUnsentChanges: false, isConnected: true, wasSent: true,
                                                isFromBoard: false, boardShowsFace: false,
                                                draft: lit(3), boardFrame: lit(3), readAt: read)
        XCTAssertEqual(status.state, .boardChanged)
    }

    func testADraftReadFromTheBoardIsFromTheBoardNeverSyncedAndGoesStaleToo() {
        func state(face: Bool) -> PreviewSyncStatus.State {
            PreviewSyncStatus.forDraft(hasUnsentChanges: false, isConnected: true, wasSent: false,
                                       isFromBoard: true, boardShowsFace: face,
                                       draft: lit(3), boardFrame: lit(3), readAt: read).state
        }
        XCTAssertEqual(state(face: true), .fromBoard)
        XCTAssertEqual(state(face: false), .boardChanged)
    }

    func testAnUnsentOrOfflineDraftIsNeverReportedStale() {
        func state(unsent: Bool, connected: Bool) -> PreviewSyncStatus.State {
            PreviewSyncStatus.forDraft(hasUnsentChanges: unsent, isConnected: connected, wasSent: true,
                                       isFromBoard: false, boardShowsFace: false,
                                       draft: lit(3), boardFrame: lit(3), readAt: read).state
        }
        XCTAssertEqual(state(unsent: true, connected: true), .unsent)
        XCTAssertEqual(state(unsent: false, connected: false), .notConnected)
    }

    func testABoardThatReportsNoVersionIsNeverSyncedOnce() {
        XCTAssertEqual(PreviewSyncStatus.forBoard(isConnected: true, readVersion: nil, currentVersion: nil, readAt: read).state,
                       .notSynced, "nil equals nil only by accident")
    }

    func testTheBoardPictureIsSyncedWhileTheStatusVersionIsTheOneItWasReadAt() {
        XCTAssertEqual(PreviewSyncStatus.forBoard(isConnected: true, readVersion: 7, currentVersion: 7, readAt: read).state, .synced)
        XCTAssertEqual(PreviewSyncStatus.forBoard(isConnected: true, readVersion: 7, currentVersion: 8, readAt: read).state, .notSynced)
        XCTAssertEqual(PreviewSyncStatus.forBoard(isConnected: true, readVersion: nil, currentVersion: 8, readAt: nil).state, .notSynced,
                       "never read")
        XCTAssertEqual(PreviewSyncStatus.forBoard(isConnected: false, readVersion: 7, currentVersion: 7, readAt: read).state, .notConnected)
    }
}
