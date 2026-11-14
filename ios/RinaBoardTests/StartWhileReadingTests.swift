import XCTest
import RinaCore
@testable import RinaBoard

/// M6 of the independent review: a main button that starts output waits
/// while a connected board in scope has not said what it is doing (design
/// 3.10, "读取中"). The board might be scrolling or in lip sync from another
/// device, so nothing can be asked about it yet.
@MainActor
final class StartWhileReadingTests: XCTestCase {
    private var rig: PageRig!

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    /// A shows a face; B is connected but its status read failed.
    private func makeRig() async throws -> PageRig {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        await rig.boards.connect("BBBB")
        // B comes back and its status read fails: it is known, but unread.
        rig.boards.drop("BBBB")
        await rig.boards.bringBack("BBBB") { $0.failsStatusRead = true }
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.look(at: "AAAA")
        return rig
    }

    func testEveryStartingPageActionWaitsWhileABoardInScopeIsBeingRead() async throws {
        let rig = try await makeRig()
        XCTAssertNil(rig.boards.connection("BBBB").status, "B's status is unknown")
        let before = ["AAAA", "BBBB"].map(rig.writes)

        for (content, page) in [(OutputArbitration.Content.text, ContentPage.text),
                                (.performance, .performance), (.video, .video),
                                (.lipSync, .lipSync), (.face, .control)] {
            XCTAssertTrue(rig.scope.isReading(for: page), "\(page) is reading")
            var ran = false
            rig.confirmations.perform(content, on: page) { ran = true }
            XCTAssertFalse(ran, "\(page): the action must wait for the board that is being read")
            XCTAssertNil(rig.confirmations.pending, "\(page): nothing to ask about yet")
        }
        XCTAssertEqual(["AAAA", "BBBB"].map(rig.writes), before)
    }

    /// A refused action says why, so the control is not simply dead.
    func testARefusedActionSaysItIsWaitingForTheBoard() async throws {
        let rig = try await makeRig()
        XCTAssertNil(rig.confirmations.notice)
        rig.confirmations.perform(.face, on: .control) {}
        XCTAssertNotNil(rig.confirmations.notice, "the person is told the board is being read")
    }

    /// Waiting is bounded (R11, about 2 s): a board whose status never comes
    /// does not lock the scope. It is read again, and once the time is up the
    /// action goes to the boards with it, as before it was ever waited for.
    func testABoardThatNeverReportsStopsLockingTheScopeAfterTheTimeout() async throws {
        let rig = try await makeRig()
        rig.scope.readingTimeout = 0.3
        rig.scope.refresh()
        XCTAssertTrue(rig.scope.isReading(for: .text))

        await waitUntilTrue("the wait is over") { !rig.scope.isReading(for: .text) }

        for page in [ContentPage.text, .performance, .video, .lipSync, .control] {
            XCTAssertFalse(rig.scope.isReading(for: page), "\(page)")
        }
        var ran = false
        rig.confirmations.perform(.face, on: .control) { ran = true }
        XCTAssertTrue(ran || rig.confirmations.pending != nil, "no longer refused silently")
    }

    func testTheActionRunsOnceTheBoardHasReported() async throws {
        let rig = try await makeRig()
        rig.boards.transport("BBBB").failsStatusRead = false
        _ = try await rig.boards.connection("BBBB").getStatus()
        rig.scope.refresh()
        var ran = false
        rig.confirmations.perform(.performance, on: .performance) { ran = true }
        // B is in auto mode, not performance: asked first, then it runs.
        XCTAssertNotNil(rig.confirmations.pending)
        XCTAssertFalse(ran)
    }
}
