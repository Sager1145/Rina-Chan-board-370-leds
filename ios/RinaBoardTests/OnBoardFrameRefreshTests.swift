import XCTest
import RinaCore
@testable import RinaBoard

/// M12 of the independent review: the 板上 preview of a board in another
/// mode asks the board what it shows, read-only. It never goes through the
/// arbiter and sends nothing that changes a board.
@MainActor
final class OnBoardFrameRefreshTests: XCTestCase {
    private var rig: PageRig!

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    private func makeRig() async throws -> PageRig {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ["AAAA", "BBBB"] { await rig.boards.connect(id) }
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        rig.text.text = "Rina"
        try await rig.scrollText(on: "BBBB")
        try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.look(at: "AAAA")
        rig.scope.refresh()
        return rig
    }

    func testTheOnBoardPreviewReadsTheFrameOfEveryBoardAndTouchesNothing() async throws {
        let rig = try await makeRig()
        let before = ["AAAA", "BBBB"].map(rig.writes)
        let reads = ["AAAA", "BBBB"].map { rig.boards.transport($0).getFrameCount }
        let activities = Set(rig.boards.sessions.arbiter.activities.map(\.id))
        let leases = rig.leases(["AAAA", "BBBB"])

        let animated = await OnBoardFramePoll.refresh(scope: rig.scope)

        XCTAssertTrue(animated, "B scrolls, so the preview keeps asking")
        XCTAssertEqual(["AAAA", "BBBB"].map { rig.boards.transport($0).getFrameCount }, reads.map { $0 + 1 })
        XCTAssertEqual(["AAAA", "BBBB"].map(rig.writes), before, "a read changes nothing")
        XCTAssertEqual(Set(rig.boards.sessions.arbiter.activities.map(\.id)), activities)
        XCTAssertEqual(rig.leases(["AAAA", "BBBB"]), leases)
    }

    func testABoardThatShowsAStillFaceIsReadOnceAndNotPolled() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        rig.look(at: "AAAA")
        rig.scope.refresh()

        let animated = await OnBoardFramePoll.refresh(scope: rig.scope)

        XCTAssertFalse(animated)
    }
}
