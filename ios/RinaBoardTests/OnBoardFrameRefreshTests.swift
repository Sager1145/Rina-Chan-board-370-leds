import XCTest
import RinaCore
@testable import RinaBoard

/// A10/C7: the 板上 preview asks the board what it shows, read-only: once
/// for each board when 同步 is pressed, again when the board reports a
/// change while it shows a face, and never while it scrolls. It never goes
/// through the arbiter and sends nothing that changes a board.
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

    func testSyncReadsEveryBoardInScopeOnceAndTouchesNothing() async throws {
        let rig = try await makeRig()
        let before = ["AAAA", "BBBB"].map(rig.writes)
        let reads = ["AAAA", "BBBB"].map { rig.boards.transport($0).getFrameCount }
        let activities = Set(rig.boards.sessions.arbiter.activities.map(\.id))
        let leases = rig.leases(["AAAA", "BBBB"])

        let outcome = await OnBoardFrameSync.refresh(scope: rig.scope)

        XCTAssertEqual(outcome, OnBoardFrameSync.Outcome(read: 2, failed: 0))
        XCTAssertEqual(["AAAA", "BBBB"].map { rig.boards.transport($0).getFrameCount }, reads.map { $0 + 1 })
        XCTAssertEqual(["AAAA", "BBBB"].map(rig.writes), before, "a read changes nothing")
        XCTAssertEqual(Set(rig.boards.sessions.arbiter.activities.map(\.id)), activities)
        XCTAssertEqual(rig.leases(["AAAA", "BBBB"]), leases)
    }

    func testSyncRecordsWhenAndAtWhichStatusVersionTheFrameWasRead() async throws {
        let rig = try await makeRig()
        rig.boards.transport("AAAA").statusVersion = 4
        _ = try await rig.boards.connection("AAAA").getStatus()
        _ = await OnBoardFrameSync.refresh(scope: rig.scope)
        let connection = rig.boards.connection("AAAA")
        XCTAssertNotNil(connection.currentFrameReadAt)
        XCTAssertEqual(connection.currentFrameStatusVersion, 4)
    }

    func testNoFrameIsReadWhileTheBoardScrolls() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        rig.text.text = "Rina"
        try await rig.scrollText(on: "AAAA")
        rig.look(at: "AAAA")
        rig.scope.refresh()
        let reads = rig.boards.transport("AAAA").getFrameCount

        OnBoardFrameSync.checkInterval = .milliseconds(30)
        defer { OnBoardFrameSync.checkInterval = .seconds(1) }
        let task = Task { await OnBoardFrameSync.run(scope: rig.scope, drawn: FakeBoardIdentity.uuid("AAAA")) }
        try await Task.sleep(for: .milliseconds(400))
        task.cancel()

        XCTAssertEqual(rig.boards.transport("AAAA").getFrameCount, reads, "scroll preview must not poll full frames")
    }

    func testABoardShowingAFaceIsReadOnEntryAndOnceMoreWhenItsStatusVersionChanges() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        rig.boards.transport("AAAA").statusVersion = 1
        _ = try await rig.boards.connection("AAAA").getStatus()
        rig.look(at: "AAAA")
        rig.scope.refresh()
        let wire = rig.boards.transport("AAAA")
        let reads = wire.getFrameCount
        let writtenBefore = rig.writes("AAAA")

        OnBoardFrameSync.checkInterval = .milliseconds(30)
        defer { OnBoardFrameSync.checkInterval = .seconds(1) }
        let task = Task { await OnBoardFrameSync.run(scope: rig.scope, drawn: FakeBoardIdentity.uuid("AAAA")) }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(wire.getFrameCount, reads + 1, "one read on entry, none while nothing changes")

        wire.statusVersion = 2
        _ = try await rig.boards.connection("AAAA").getStatus()
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        XCTAssertEqual(wire.getFrameCount, reads + 2, "one read for the version change")
        XCTAssertEqual(rig.writes("AAAA"), writtenBefore, "reading wrote nothing")
    }

    /// A board that reports no status version cannot be shown unchanged, so it
    /// is read every round instead of once.
    func testABoardWithoutAStatusVersionIsReadEveryRound() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        rig.boards.transport("AAAA").statusVersion = nil
        _ = try await rig.boards.connection("AAAA").getStatus()
        rig.look(at: "AAAA")
        rig.scope.refresh()
        let wire = rig.boards.transport("AAAA")
        let reads = wire.getFrameCount

        OnBoardFrameSync.checkInterval = .milliseconds(30)
        defer { OnBoardFrameSync.checkInterval = .seconds(1) }
        let task = Task { await OnBoardFrameSync.run(scope: rig.scope, drawn: FakeBoardIdentity.uuid("AAAA")) }
        try await Task.sleep(for: .milliseconds(400))
        task.cancel()
        XCTAssertGreaterThanOrEqual(wire.getFrameCount, reads + 3)
    }

    // MARK: A6

    func testAnEmptyDraftIsNotSent() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        rig.look(at: "AAAA")
        rig.editor.clear(connection: rig.current)
        XCTAssertFalse(rig.editor.canSend)
        let before = rig.writes("AAAA")
        let leases = rig.leases(["AAAA"])

        await rig.editor.send(connection: rig.current)

        XCTAssertEqual(rig.writes("AAAA"), before, "a blank face must never reach a board")
        XCTAssertEqual(rig.leases(["AAAA"]), leases, "no lease was taken for a blank face")
    }

    func testADraftWithSomethingOnItCanBeSent() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        rig.look(at: "AAAA")
        rig.editor.toggle(led: 5, connection: rig.current)
        XCTAssertTrue(rig.editor.canSend)
        await rig.editor.send(connection: rig.current)
        XCTAssertEqual(rig.writes("AAAA").filter { $0 == "SET_FRAME" }.count, 1)
    }

    // MARK: C7

    func testAFreshLaunchNeverClaimsToBeSynced() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        rig.look(at: "AAAA")
        let model = rig.editor
        XCTAssertFalse(model.hasUnsentChanges)
        XCTAssertFalse(model.wasSent(in: rig.current))
        XCTAssertEqual(model.syncStatus(connection: rig.current).state, .notSynced)
    }

    func testAfterARealSendTheDraftIsSyncedWithTheBoard() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        rig.look(at: "AAAA")
        rig.editor.toggle(led: 5, connection: rig.current)
        XCTAssertEqual(rig.editor.syncStatus(connection: rig.current).state, .unsent)
        await rig.editor.send(connection: rig.current)
        XCTAssertEqual(rig.editor.syncStatus(connection: rig.current).state, .synced)
    }

    func testAnEmptyRestoredDraftIsNotSynced() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        rig.look(at: "AAAA")
        rig.editor.clear(connection: rig.current)
        XCTAssertNotEqual(rig.editor.syncStatus(connection: rig.current).state, .synced)
    }

    /// D-i: a draft taken from the board's own read is "来自面板"; it was never
    /// sent, so it is not "已同步".
    func testADraftTakenFromTheBoardsOwnReadIsLabelledFromTheBoardNotSynced() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        rig.look(at: "AAAA")
        let connection = rig.current
        rig.editor.connectionChanged(generation: connection.connectionGeneration)
        XCTAssertFalse(rig.editor.wasSent(in: connection))
        rig.editor.adoptBoardFrameIfUntouched(ledFrame(3))
        XCTAssertEqual(rig.editor.draftFrame, ledFrame(3))
        XCTAssertFalse(rig.editor.wasSent(in: connection), "an adopted draft was not sent")
        XCTAssertEqual(rig.editor.syncStatus(connection: connection).state, .fromBoard)
    }

    /// D-i: once the board stops showing a face (a scroll started from another
    /// device), a sent draft's "已同步" goes stale.
    func testASentDraftGoesStaleWhenTheBoardStartsSomethingElse() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        rig.look(at: "AAAA")
        rig.editor.connectionChanged(generation: rig.current.connectionGeneration)
        rig.editor.toggle(led: 5, connection: rig.current)
        await rig.editor.send(connection: rig.current)
        XCTAssertEqual(rig.editor.syncStatus(connection: rig.current).state, .synced)

        rig.text.text = "Rina"
        try await rig.scrollText(on: "AAAA")
        rig.scope.refresh()
        XCTAssertEqual(rig.editor.syncStatus(connection: rig.current).state, .boardChanged)
    }
}
