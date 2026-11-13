import XCTest
import RinaCore
@testable import RinaBoard

/// M11 of the independent review: what the performance, video and lip sync
/// pages say about playing, and which of their buttons work, follows the
/// boards in scope and not the one model they all share (design 3.10).
@MainActor
final class PlaysInScopeTests: XCTestCase {
    private var rig: PageRig!

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    private func makeRig() async throws -> PageRig {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ["AAAA", "BBBB"] { await rig.boards.connect(id) }
        rig.look(at: "AAAA")
        return rig
    }

    func testVideoPlaysOnTheBoardItStartedOnAndNotOnAnother() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection("AAAA"), b = rig.boards.connection("BBBB")
        rig.video.beginBoardOutputForTesting(connection: a)
        XCTAssertTrue(rig.video.playsInScope(of: a))

        rig.look(at: "BBBB")
        XCTAssertFalse(rig.video.playsInScope(of: b), "B gets nothing of it")
    }

    func testPerformancePlaysOnTheBoardItStartedOnAndNotOnAnother() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection("AAAA"), b = rig.boards.connection("BBBB")
        rig.performance.beginBoardOutputForTesting(connection: a)
        XCTAssertTrue(rig.performance.playsInScope(of: a))

        rig.look(at: "BBBB")
        XCTAssertFalse(rig.performance.playsInScope(of: b))
    }

    func testLipSyncPlaysOnTheBoardItStartedOnAndNotOnAnother() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection("AAAA"), b = rig.boards.connection("BBBB")
        await rig.lipSync.start(connection: a)
        XCTAssertTrue(rig.lipSync.isRunning)
        XCTAssertTrue(rig.lipSync.playsInScope(of: a))

        rig.look(at: "BBBB")
        XCTAssertFalse(rig.lipSync.playsInScope(of: b), "停止同步 on B's page must not act on A's lip sync")
        rig.lipSync.stop()
    }

    func testThePlaybackOfTheGroupIsHereWhicheverBoardThePageIsBoundTo() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ["AAAA", "BBBB", "CCCC"] { await rig.boards.connect(id) }
        try rig.boards.target(["BBBB", "CCCC"], mode: .mirror)
        rig.look(at: "AAAA")
        let a = rig.boards.connection("AAAA")
        rig.video.beginBoardOutputForTesting(connection: a)

        XCTAssertTrue(rig.video.playsInScope(of: a), "the page shows the group, which is where it plays")
    }

    func testAPlaybackWithNoBoardOutputYetIsHereAndOneThatLostItsBoardIsNotAnotherBoards() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection("AAAA"), b = rig.boards.connection("BBBB")
        XCTAssertTrue(rig.video.playsInScope(of: b), "nothing has been played on any board")

        rig.video.beginBoardOutputForTesting(connection: a)
        rig.boards.drop("AAAA")
        await rig.settle()
        XCTAssertTrue(rig.video.playsInScope(of: a), "it still belongs to A, whose link dropped")
        rig.look(at: "BBBB")
        XCTAssertFalse(rig.video.playsInScope(of: b))
    }
}
