import XCTest
import RinaCore
@testable import RinaBoard

/// M10 and M14 of the independent review. With a group as the control
/// target, what the pages show and what they send goes to the group's
/// boards, also when the board the pages are bound to is not one of them,
/// and the output controls work while one board of the scope is connected.
@MainActor
final class ScopeBeyondTheCurrentBoardTests: XCTestCase {
    private var rig: PageRig!

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    /// A is the board the pages are bound to; the target is the group {B, C}.
    private func makeRig() async throws -> PageRig {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ["AAAA", "BBBB", "CCCC"] { await rig.boards.connect(id) }
        try rig.boards.target(["BBBB", "CCCC"], mode: .mirror)
        rig.look(at: "AAAA")
        return rig
    }

    func testEveryPageShowsTheGroupWhenTheCurrentBoardIsNotInIt() async throws {
        let rig = try await makeRig()
        rig.scope.refresh()
        XCTAssertEqual(rig.scope.boards.map(\.id), ["BBBB", "CCCC"].map(FakeBoardIdentity.uuid))
        for page in [ContentPage.control, .text, .lipSync, .performance, .video] {
            XCTAssertEqual(rig.scope.relation(for: page).boards.map(\.id), ["BBBB", "CCCC"].map(FakeBoardIdentity.uuid), "\(page)")
        }
    }

    func testAPageStartedOutputGoesToTheGroupAndNotToTheCurrentBoard() async throws {
        let rig = try await makeRig()
        let a = rig.current
        rig.video.beginBoardOutputForTesting(connection: a)

        XCTAssertNil(a.output.source, "A is not in the scope")
        XCTAssertEqual(rig.boards.connection("BBBB").output.source, .video)
        XCTAssertEqual(rig.boards.connection("CCCC").output.source, .video)
        XCTAssertEqual(a.arbiter.peers(of: a).count, 2)
        XCTAssertFalse(a.arbiter.goesToThisBoardAlone(a))
    }

    func testABoardTheWatchPickedOutsideTheScopeStillGetsOutputAlone() async throws {
        let rig = try await makeRig()
        let b = rig.boards.connection("BBBB")
        let c = rig.boards.connection("CCCC")
        // B and C are in scope; A is the page's board. A third board that
        // is neither the page's board nor in the scope is asked of alone.
        await rig.boards.connect("DDDD")
        let d = rig.boards.connection("DDDD")
        let members = rig.boards.sessions.arbiter.members(around: d).compactMap { $0.connection() }
        XCTAssertEqual(members.count, 1)
        XCTAssertTrue(members.first === d)
        _ = (b, c)
    }

    // MARK: M14, the current board is down

    /// The group is {A, B}; A is the board the pages are bound to, and its
    /// link is down.
    private func makeRigWithTheCurrentBoardDown() async throws -> PageRig {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ["AAAA", "BBBB"] { await rig.boards.connect(id) }
        try await rig.boards.connection("BBBB").sendManualFrame(ledFrame(3), reason: "test")
        try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.look(at: "AAAA")
        rig.boards.drop("AAAA")
        await rig.settle()
        return rig
    }

    func testTheOutputControlsAreAvailableWhileOneBoardOfTheScopeIsUp() async throws {
        let rig = try await makeRigWithTheCurrentBoardDown()
        let a = rig.current
        XCTAssertNotEqual(a.connectionState, .connected)
        XCTAssertTrue(a.arbiter.anyConnected(around: a))

        rig.boards.drop("BBBB")
        XCTAssertFalse(a.arbiter.anyConnected(around: a), "both down: nothing to control")
    }

    func testLipSyncStartsOnTheBoardsThatAreUpWhenTheCurrentBoardIsDown() async throws {
        let rig = try await makeRigWithTheCurrentBoardDown()
        let a = rig.current, b = rig.boards.connection("BBBB")

        await rig.lipSync.start(connection: a)

        XCTAssertTrue(rig.lipSync.isRunning, "\(String(describing: rig.lipSync.errorMessage))")
        XCTAssertEqual(b.output.source, .lipSync)
        rig.lipSync.stop()
    }

    func testALivePreviewEditReachesTheBoardsThatAreUpWhenTheCurrentBoardIsDown() async throws {
        let rig = try await makeRigWithTheCurrentBoardDown()
        let a = rig.current
        XCTAssertTrue(rig.editor.isLivePreviewOn(connection: a))
        let before = rig.boards.frames("BBBB").count

        rig.editor.toggle(led: 10, connection: a)
        await waitUntilTrue("the live edit never reached B") { rig.boards.frames("BBBB").count > before }
    }
}
