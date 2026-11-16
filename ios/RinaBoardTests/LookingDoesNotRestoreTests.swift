import XCTest
import RinaCore
@testable import RinaBoard

/// M7 and M9 of the independent review. Restoring what a board was playing
/// when its link dropped belongs to that board's own reconnect; looking at a
/// board later restores nothing. Looking at another board pauses nothing
/// that plays on the phone after its own board dropped.
@MainActor
final class LookingDoesNotRestoreTests: XCTestCase {
    private var rig: PageRig!

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    private func makeRig() async throws -> PageRig {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        await rig.boards.connect("BBBB")
        rig.look(at: "AAAA")
        return rig
    }

    // MARK: M7

    /// Lip sync on A. The pages look at B. A drops and reconnects in the
    /// background (nothing follows A then). Looking at A afterwards must not
    /// open the microphone.
    func testLookingAtABoardThatReconnectedInTheBackgroundRestoresNothing() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection("AAAA")
        try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.scope.refresh()
        await rig.synchronize(a)
        rig.router.selectedTab = .lipSync
        // The person chose "only the boards already in this mode".
        await BoardOutputContext.$memberLimit.withValue([FakeBoardIdentity.uuid("AAAA")]) { await rig.lipSync.start(connection: a) }
        XCTAssertTrue(rig.lipSync.isRunning)
        let streamID = try XCTUnwrap(rig.defaults.string(forKey: "lipSyncStreamID"))

        await rig.lookAndSync(at: "BBBB")
        rig.boards.drop("AAAA")
        await waitUntilTrue("lip sync never ended with its only board") { !rig.lipSync.isRunning }
        let wire = await rig.boards.bringBack("AAAA")
        wire.rendererFields = ["outputMode": "lipsync", "outputStreamID": streamID, "playback": "idle"]
        let before = rig.writes("AAAA")

        await rig.lookAndSync(at: "AAAA")

        XCTAssertFalse(rig.lipSync.isRunning, "a look is not a reconnect")
        XCTAssertNil(rig.boards.connection("AAAA").output.source)
        XCTAssertEqual(rig.writes("AAAA"), before)
        // The entry was consumed: looking away and back still restores nothing.
        await rig.lookAndSync(at: "BBBB")
        await rig.lookAndSync(at: "AAAA")
        XCTAssertFalse(rig.lipSync.isRunning)
    }

    /// The same board, followed by the sync while it drops and returns, does
    /// get its lip sync back (R9).
    func testTheBoardTheSyncFollowsGetsItsActivityBackWhenItsLinkReturns() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection("AAAA")
        await rig.synchronize(a)
        rig.router.selectedTab = .lipSync
        await rig.lipSync.start(connection: a)
        let streamID = try XCTUnwrap(rig.defaults.string(forKey: "lipSyncStreamID"))

        rig.boards.drop("AAAA")
        await waitUntilTrue("lip sync never ended with its only board") { !rig.lipSync.isRunning }
        await rig.synchronize(a)
        let wire = await rig.boards.bringBack("AAAA")
        wire.rendererFields = ["outputMode": "lipsync", "outputStreamID": streamID, "playback": "idle"]
        await rig.synchronize(a)

        XCTAssertTrue(rig.lipSync.isRunning)
        rig.lipSync.stop()
    }

    /// A's reconnect run is cut short (the scope moves to B before the board
    /// answered). The reconnect belongs to that run alone: looking back at A
    /// later is a look, not a reconnect.
    func testAReconnectRunCutShortByALookElsewhereLeavesNothingToRestore() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection("AAAA")
        await rig.synchronize(a)
        rig.router.selectedTab = .lipSync
        await rig.lipSync.start(connection: a)
        let streamID = try XCTUnwrap(rig.defaults.string(forKey: "lipSyncStreamID"))

        rig.boards.drop("AAAA")
        await waitUntilTrue("lip sync never ended with its only board") { !rig.lipSync.isRunning }
        await rig.synchronize(a)
        let wire = await rig.boards.bringBack("AAAA")
        wire.rendererFields = ["outputMode": "lipsync", "outputStreamID": streamID, "playback": "idle"]
        // The reconnect run starts and is cancelled by the scope change.
        let cutShort = Task { await rig.synchronize(a) }
        cutShort.cancel()
        await cutShort.value
        let before = rig.writes("AAAA")

        await rig.lookAndSync(at: "BBBB")
        await rig.lookAndSync(at: "AAAA")

        XCTAssertFalse(rig.lipSync.isRunning, "looking back is not a reconnect")
        XCTAssertEqual(rig.writes("AAAA"), before)
    }

    // MARK: M9

    /// A video plays on A's behalf; A's link drops (the video goes on on the
    /// phone). What B reports must not decide it, and what A reports does.
    func testAVideoPlayingOnAfterItsBoardDroppedIsNotAnotherBoardsToPause() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection("AAAA"), b = rig.boards.connection("BBBB")
        rig.video.beginBoardOutputForTesting(connection: a)
        XCTAssertFalse(rig.video.playsElsewhere(than: a))
        XCTAssertTrue(rig.video.playsElsewhere(than: b))

        rig.boards.drop("AAAA")
        await rig.settle()

        XCTAssertTrue(rig.video.playsElsewhere(than: b), "B's report must not pause what played on A")
        XCTAssertFalse(rig.video.playsElsewhere(than: a), "A's own report still decides it")
        await rig.lookAndSync(at: "BBBB")
        XCTAssertTrue(rig.video.playsElsewhere(than: b))
    }
}
