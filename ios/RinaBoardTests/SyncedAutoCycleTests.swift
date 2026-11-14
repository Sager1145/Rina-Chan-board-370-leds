import XCTest
@testable import RinaBoard
@testable import RinaCore

/// Auto on several boards: one playlist snapshot, shown from the device
/// clock to every board as a peer.
@MainActor
final class SyncedAutoCycleTests: XCTestCase {
    /// A clock the test can move forward, on top of real time.
    @MainActor private final class Clock {
        var aheadUs: Int64 = 0
        var nowUs: Int64 { BoardGroupCoordinator.continuousNowUs() + aheadUs }
    }

    @MainActor private struct Harness {
        let rig: PeerOutputRig
        let library: FaceLibraryModel
        let clock: Clock
        let cycle: SyncedAutoCycle
    }

    /// Three faces, `order` 3/1/2 — the cycle must read back 1, 2, 3
    /// (`FaceDocument.sortedFaces`, matching the firmware's own auto order),
    /// not array order. Their frames light LED 0, 1, 2 in cycle order.
    private func faces() -> [SavedFace] {
        func bytes(_ led: Int) -> [Int] { ledFrame(led).bytes.map(Int.init) }
        return [
            SavedFace(id: "c", name: "C", type: .default, frameBytes: bytes(2), order: 3),
            SavedFace(id: "a", name: "A", type: .default, frameBytes: bytes(0), order: 1),
            SavedFace(id: "b", name: "B", type: .custom, frameBytes: bytes(1), order: 2),
        ]
    }

    private func harness(_ ids: [String], interval: @escaping () -> Double = { 60 }) async throws -> Harness {
        let rig = PeerOutputRig(defaults: makeIsolatedDefaults())
        for id in ids { await rig.connect(id) }
        if ids.count > 1 { try rig.target(ids) }
        let library = FaceLibraryModel()
        library.faceDocument = FaceDocument(faces: faces())
        let clock = Clock()
        let cycle = SyncedAutoCycle(faceLibrary: library, intervalProvider: interval, nowUs: { clock.nowUs })
        return Harness(rig: rig, library: library, clock: clock, cycle: cycle)
    }

    /// The LED lit in each frame board `id` was sent.
    private func shown(_ h: Harness, _ id: String) -> [Int] {
        h.rig.frames(id).map { bytes in (0..<3).first { ledFrame($0).bytes == bytes } ?? -1 }
    }

    private func settle() async {
        try? await Task.sleep(for: .milliseconds(200))
    }

    // MARK: - Running

    func testEveryBoardCyclesThroughTheSnapshotInFirmwareOrder() async throws {
        let h = try await harness(["AAAA", "BBBB", "CCCC"], interval: { 0.05 })
        let a = h.rig.connection("AAAA")

        XCTAssertTrue(h.cycle.start(by: .user, around: a))
        await waitUntilTrue { ["AAAA", "BBBB", "CCCC"].allSatisfy { self.shown(h, $0).count >= 4 } }
        h.cycle.stop()

        for id in ["AAAA", "BBBB", "CCCC"] {
            XCTAssertEqual(Array(shown(h, id).prefix(4)), [0, 1, 2, 0], id)
            XCTAssertFalse(h.rig.transport(id).receivedCmdNames.contains("set_mode"),
                           "the boards stay in manual mode: firmware auto would not keep them together")
        }
    }

    func testStartingTakesEveryBoardForTheUserAndStoppingGivesThemUp() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.rig.connection("AAAA"), b = h.rig.connection("BBBB")

        XCTAssertTrue(h.cycle.start(by: .user, around: b))
        XCTAssertTrue(h.cycle.isRunning)
        assertOutputGranted(.automatic, by: .user, on: a)
        assertOutputGranted(.automatic, by: .user, on: b)
        XCTAssertEqual(a.arbiter.activity(on: a)?.id, a.arbiter.activity(on: b)?.id)

        h.cycle.stop()
        XCTAssertFalse(h.cycle.isRunning)
        XCTAssertNil(a.output.source)
        XCTAssertNil(b.output.source)
    }

    func testThePlaylistIsTheLibraryAsItWasAtTheStart() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        XCTAssertTrue(h.cycle.start(by: .user, around: h.rig.connection("AAAA")))
        await waitUntilTrue { self.shown(h, "BBBB") == [0] }

        h.library.faceDocument = FaceDocument(faces: [])
        await h.cycle.step(direction: 1, around: h.rig.connection("AAAA"))

        await waitUntilTrue { self.shown(h, "AAAA") == [0, 1] && self.shown(h, "BBBB") == [0, 1] }
    }

    func testNothingStartsWithoutAFaceOrAConnectedBoard() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.rig.connection("AAAA")
        h.library.faceDocument = FaceDocument(faces: [])
        XCTAssertFalse(h.cycle.start(by: .user, around: a))
        XCTAssertFalse(h.cycle.isRunning)
        XCTAssertNil(a.output.source)

        h.library.faceDocument = FaceDocument(faces: faces())
        h.rig.drop("AAAA")
        h.rig.drop("BBBB")
        XCTAssertFalse(h.cycle.start(by: .user, around: a))
        XCTAssertFalse(h.cycle.isRunning)
    }

    func testOnlySeveralBoardsInScopeAreDrivenFromTheDevice() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let outsider = await h.rig.connect("CCCC").connection
        XCTAssertTrue(h.cycle.isSynced(around: h.rig.connection("AAAA")))
        XCTAssertFalse(h.cycle.isSynced(around: outsider), "a board outside the group uses its own firmware")

        h.rig.selection.target = .single
        XCTAssertFalse(h.cycle.isSynced(around: h.rig.connection("AAAA")))
    }

    // MARK: - Which boards cycle

    func testTheCycleKnowsWhichBoardsItRunsOnWhateverTheScopeIs() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.rig.connection("AAAA"), b = h.rig.connection("BBBB")
        let outsider = await h.rig.connect("CCCC").connection
        XCTAssertFalse(h.cycle.isCycling(a), "nothing runs yet")

        XCTAssertTrue(h.cycle.start(by: .user, around: a))
        h.rig.selection.target = .single

        XCTAssertTrue(h.cycle.isRunning, "choosing another target does not end the cycle")
        XCTAssertTrue(h.cycle.isCycling(a), "a board still in the cycle shows it, as a single board too")
        XCTAssertTrue(h.cycle.isCycling(b))
        XCTAssertFalse(h.cycle.isCycling(outsider))
        h.cycle.stop()
        XCTAssertFalse(h.cycle.isCycling(a))
    }

    /// Auto toggled over boards the cycle is not running on neither stops
    /// nor reports the cycle on other boards: with the boards the cycle
    /// runs on in scope the tap stops it, with others in scope it is an
    /// explicit start for them.
    func testTheAutoToggleActsOnTheBoardsItIsAskedAbout() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.rig.connection("AAAA"), b = h.rig.connection("BBBB")
        let outsider = await h.rig.connect("CCCC").connection
        let model = BoardControlCenterModel()
        XCTAssertTrue(h.cycle.start(by: .user, around: a))

        // One board outside the cycle: its own firmware, the cycle untouched.
        await model.toggleAutoMode(connection: outsider, groupSynced: false, cycler: h.cycle)
        XCTAssertTrue(h.cycle.isRunning)
        XCTAssertTrue(h.cycle.isCycling(a))
        XCTAssertFalse(h.cycle.isCycling(outsider))
        XCTAssertTrue(h.rig.transport("CCCC").receivedCmdNames.contains("set_mode"))

        // The scope the cycle runs on: the tap turns it off.
        await model.toggleAutoMode(connection: b, groupSynced: true, cycler: h.cycle)
        XCTAssertFalse(h.cycle.isRunning)
        XCTAssertNil(a.output.source)

        h.cycle.stop()
    }

    /// Auto turned off with fewer boards in scope than the cycle runs on
    /// takes only those boards out of it (table 3.4 row 30): the others keep
    /// cycling and keep their lease.
    func testAutoOffForOneBoardLeavesTheCycleOnTheOthers() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.rig.connection("AAAA"), b = h.rig.connection("BBBB")
        let model = BoardControlCenterModel()
        XCTAssertTrue(h.cycle.start(by: .user, around: a))
        h.rig.selection.target = .single
        XCTAssertFalse(h.cycle.isSynced(around: a))

        await model.applyAutoMode(false, connection: a, groupSynced: false, cycler: h.cycle)

        XCTAssertTrue(h.cycle.isRunning, "B is still cycling")
        XCTAssertTrue(h.cycle.isCycling(b))
        XCTAssertEqual(b.output.source, .automatic)
        XCTAssertFalse(h.cycle.isCycling(a))
        XCTAssertNotEqual(a.output.source, .automatic)

        // The tap on the control, with the rest in scope again, ends it.
        await model.toggleAutoMode(connection: b, groupSynced: false, cycler: h.cycle)
        XCTAssertFalse(h.cycle.isRunning, "the last board left")
        XCTAssertNotEqual(b.output.source, .automatic)
    }

    /// An explicit start over boards that include none of the ones cycling
    /// elsewhere would end that cycle on boards nobody asked about: refused.
    func testStartingOverOtherBoardsDoesNotEndTheCycleElsewhere() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.rig.connection("AAAA"), b = h.rig.connection("BBBB")
        let c = await h.rig.connect("CCCC").connection
        let model = BoardControlCenterModel()
        XCTAssertTrue(h.cycle.start(by: .user, around: a))

        XCTAssertFalse(h.cycle.start(by: .user, around: c), "refused")
        XCTAssertTrue(h.cycle.isCycling(a))
        XCTAssertTrue(h.cycle.isCycling(b))
        XCTAssertFalse(h.cycle.isCycling(c))
        XCTAssertNil(c.output.source)
        XCTAssertEqual(a.output.source, .automatic)

        await model.toggleAutoMode(connection: c, groupSynced: true, cycler: h.cycle)
        XCTAssertNotNil(model.errorMessage, "the person is told why nothing started")
        XCTAssertTrue(h.cycle.isCycling(a))
        h.cycle.stop()
    }

    /// The pages are bound to a board outside the targeted group (a restored
    /// target, a pick from Settings): the scope is still the group, so auto
    /// and prev/next act on it. The cycle runs on A and B; asking about C
    /// must see it, stop it, and move its timeline, not take A and B by hand.
    func testTheCycleIsSeenAndDrivenFromAPageBoundToABoardOutsideTheGroup() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.rig.connection("AAAA")
        let c = await h.rig.connect("CCCC").connection
        h.rig.sessions.select(h.rig.session("CCCC"))
        let model = BoardControlCenterModel()
        XCTAssertTrue(h.cycle.isSynced(around: c), "the scope around the page board is the group")
        XCTAssertFalse(h.cycle.isCycling(around: c))

        await model.toggleAutoMode(connection: c, groupSynced: true, cycler: h.cycle)
        XCTAssertTrue(h.cycle.isRunning)
        XCTAssertTrue(h.cycle.isCycling(around: c), "the pill reads the scope, not the page board's own lease")
        XCTAssertFalse(h.cycle.isCycling(c), "C itself is not in the cycle")

        await h.cycle.step(direction: 1, around: c)
        XCTAssertTrue(h.cycle.isRunning, "next moves the cycle's timeline, it does not take the boards")
        XCTAssertEqual(a.output.source, .automatic)

        await model.toggleAutoMode(connection: c, groupSynced: true, cycler: h.cycle)
        XCTAssertFalse(h.cycle.isRunning, "auto can be turned off from this page")
        XCTAssertNil(c.output.source)
    }

    // MARK: - The clock

    /// The cycle reads the interval where the Control Center keeps it.
    func testTheIntervalSliderRetimesTheRunningCycle() async throws {
        let controls = BoardControlCenterModel()
        controls.autoIntervalDraft = 60
        let h = try await harness(["AAAA", "BBBB"], interval: { controls.autoIntervalDraft })
        XCTAssertTrue(h.cycle.start(by: .user, around: h.rig.connection("AAAA")))
        await waitUntilTrue { self.shown(h, "BBBB") == [0] }
        await settle()
        XCTAssertEqual(shown(h, "BBBB"), [0], "a minute apart: nothing more is due yet")

        controls.autoIntervalDraft = 0.05
        await waitUntilTrue { self.shown(h, "AAAA").count >= 3 && self.shown(h, "BBBB").count >= 3 }
        h.cycle.stop()
        XCTAssertEqual(Array(shown(h, "BBBB").prefix(3)), [0, 1, 2], "the face showing is not sent again")
    }

    func testBackgroundHoldsTheFaceAndForegroundGoesToTheEntryDue() async throws {
        let h = try await harness(["AAAA", "BBBB"], interval: { 1 })
        XCTAssertTrue(h.cycle.start(by: .user, around: h.rig.connection("AAAA")))
        await waitUntilTrue { self.shown(h, "AAAA") == [0] && self.shown(h, "BBBB") == [0] }

        h.cycle.suspendForBackground()
        h.clock.aheadUs += 2_200_000
        await settle()
        XCTAssertEqual(shown(h, "AAAA"), [0], "nothing is sent while the app is in the background")
        XCTAssertTrue(h.cycle.isRunning)

        // 2.2 s later at one entry a second: the third entry, not the second.
        h.cycle.resumeForForeground()
        await waitUntilTrue { self.shown(h, "AAAA") == [0, 2] && self.shown(h, "BBBB") == [0, 2] }
        h.cycle.stop()
    }

    // MARK: - Previous / next

    func testStepWhileRunningMovesEveryBoardTogether() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.rig.connection("AAAA")
        XCTAssertTrue(h.cycle.start(by: .user, around: a))
        await waitUntilTrue { self.shown(h, "BBBB") == [0] }

        await h.cycle.step(direction: 1, around: a)
        await waitUntilTrue { self.shown(h, "AAAA") == [0, 1] && self.shown(h, "BBBB") == [0, 1] }
        await h.cycle.step(direction: -1, around: a)
        await h.cycle.step(direction: -1, around: a)
        await waitUntilTrue { self.shown(h, "AAAA").last == 2 && self.shown(h, "BBBB").last == 2 }

        await waitUntilTrue { h.cycle.currentIndex == 2 }
        XCTAssertTrue(h.cycle.isRunning)
        XCTAssertEqual(a.output.source, .automatic)
    }

    /// With the cycle off, previous/next is one face sent by hand: the same
    /// bitmap to every board, never a button each would resolve in its own
    /// library.
    func testStepWhileOffSendsEveryBoardTheSameBitmap() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.rig.connection("AAAA"), b = h.rig.connection("BBBB")

        await h.cycle.step(direction: 1, around: a)
        await waitUntilTrue { self.shown(h, "AAAA") == [1] && self.shown(h, "BBBB") == [1] }
        await h.cycle.step(direction: 1, around: b)
        await waitUntilTrue { self.shown(h, "AAAA") == [1, 2] && self.shown(h, "BBBB") == [1, 2] }

        XCTAssertFalse(h.cycle.isRunning)
        assertOutputGranted(.manual, by: .user, on: a)
        assertOutputGranted(.manual, by: .user, on: b)
        for id in ["AAAA", "BBBB"] {
            let commands = h.rig.transport(id).receivedCmdNames
            XCTAssertFalse(commands.contains("button") || commands.contains("apply_saved_face"), id)
        }

        // Turning auto on goes on from the face that is showing.
        XCTAssertTrue(h.cycle.start(by: .user, around: a))
        await waitUntilTrue { self.shown(h, "BBBB") == [1, 2, 0] }
        h.cycle.stop()
    }

    // MARK: - Boards leaving and returning

    func testABoardThatReturnsIsShownTheEntryThatIsDue() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.rig.connection("AAAA")
        XCTAssertTrue(h.cycle.start(by: .user, around: a))
        await waitUntilTrue { self.shown(h, "BBBB") == [0] }

        h.rig.drop("BBBB")
        await h.cycle.step(direction: 1, around: a)
        await waitUntilTrue { self.shown(h, "AAAA") == [0, 1] }
        XCTAssertTrue(h.cycle.isRunning, "the board that stayed keeps cycling")

        await h.rig.bringBack("BBBB")
        await waitUntilTrue { self.shown(h, "BBBB") == [1] }
        XCTAssertEqual(shown(h, "AAAA"), [0, 1], "the board that stayed is not sent anything again")
        assertOutputGranted(.automatic, by: .user, on: h.rig.connection("BBBB"))
        h.cycle.stop()
    }

    func testTheCycleSurvivesEveryLinkDroppingAndGoesOnWhenOneReturns() async throws {
        let h = try await harness(["AAAA", "BBBB"], interval: { 0.05 })
        XCTAssertTrue(h.cycle.start(by: .user, around: h.rig.connection("AAAA")))
        await waitUntilTrue { self.shown(h, "BBBB").count >= 1 }

        h.rig.drop("AAAA")
        h.rig.drop("BBBB")
        await settle()
        XCTAssertTrue(h.cycle.isRunning)

        await h.rig.bringBack("AAAA")
        await waitUntilTrue { self.shown(h, "AAAA").count >= 2 }
        h.cycle.stop()
    }

    func testOtherOutputOnOneBoardLeavesTheCycleOnTheRest() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.rig.connection("AAAA"), b = h.rig.connection("BBBB")
        XCTAssertTrue(h.cycle.start(by: .user, around: a))
        await waitUntilTrue { self.shown(h, "BBBB") == [0] }

        b.arbiter.request(.text, on: b, by: .user)
        await h.cycle.step(direction: 1, around: a)
        await waitUntilTrue { self.shown(h, "AAAA") == [0, 1] }
        await settle()
        XCTAssertTrue(h.cycle.isRunning)
        XCTAssertEqual(shown(h, "BBBB"), [0])
        XCTAssertEqual(b.output.source, .text)

        // Other output on the last board ends the cycle.
        a.arbiter.request(.video, on: a, by: .user)
        XCTAssertFalse(h.cycle.isRunning)
    }

    // MARK: A board that came back shows something else (M20)

    /// Another client started a scroll on B while its link was down. B is
    /// not put back into the cycle, and the scroll is not overwritten.
    func testABoardThatReturnsInTextModeIsNotGivenTheCycleBack() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.rig.connection("AAAA")
        XCTAssertTrue(h.cycle.start(by: .user, around: a))
        await waitUntilTrue { self.shown(h, "BBBB") == [0] }

        h.rig.drop("BBBB")
        let wire = await h.rig.bringBack("BBBB") { $0.rendererFields = ["firmwareScrollActive": true] }
        await settle()
        await h.cycle.step(direction: 1, around: a)
        await waitUntilTrue { self.shown(h, "AAAA") == [0, 1] }
        await settle()

        XCTAssertTrue(wire.receivedFrameBytes.isEmpty, "the other device's scroll is not overwritten")
        XCTAssertNil(h.rig.connection("BBBB").output.source)
        XCTAssertTrue(h.cycle.isRunning)
        h.cycle.stop()
    }

    /// A returning board whose status could not be read is not guessed at.
    func testABoardThatReturnsWithoutAStatusIsNotGivenTheCycleBack() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.rig.connection("AAAA")
        XCTAssertTrue(h.cycle.start(by: .user, around: a))
        await waitUntilTrue { self.shown(h, "BBBB") == [0] }

        h.rig.drop("BBBB")
        let wire = await h.rig.bringBack("BBBB") { $0.failsStatusRead = true }
        await settle()

        XCTAssertTrue(wire.receivedFrameBytes.isEmpty)
        XCTAssertNil(h.rig.connection("BBBB").output.source)
        h.cycle.stop()
    }

    // MARK: A press on the board's own buttons (M19, R8)

    /// B1 on B changes what B shows. Only B leaves the cycle: it is not given
    /// the next frame, and A goes on.
    func testAPressOnABoardsPictureButtonTakesOnlyThatBoardOutOfTheCycle() async throws {
        let h = try await harness(["AAAA", "BBBB"], interval: { 0.05 })
        let a = h.rig.connection("AAAA"), b = h.rig.connection("BBBB")
        XCTAssertTrue(h.cycle.start(by: .user, around: a))
        await waitUntilTrue { self.shown(h, "BBBB").count >= 2 && self.shown(h, "AAAA").count >= 2 }
        _ = try await b.getStatus()   // the report the press is compared with

        h.rig.transport("BBBB").rendererFields = ["lastReason": "gpio_B1_next_saved_face", "autoFaceIndex": 5]
        _ = try await b.getStatus()

        XCTAssertNil(b.output.source, "B's lease is given up")
        XCTAssertTrue(h.cycle.isCycling(a))
        XCTAssertFalse(h.cycle.isCycling(b))
        let heldB = h.rig.frames("BBBB").count
        let heldA = h.rig.frames("AAAA").count
        await waitUntilTrue { h.rig.frames("AAAA").count >= heldA + 2 }
        XCTAssertEqual(h.rig.frames("BBBB").count, heldB, "the next tick skips B")

        // B coming back from a drop is not pulled back into the cycle either.
        h.rig.drop("BBBB")
        let wire = await h.rig.bringBack("BBBB")
        await settle()
        XCTAssertTrue(wire.receivedFrameBytes.isEmpty)
        h.cycle.stop()
    }

    /// Reports that are not a press on a picture button leave the lease alone:
    /// this app's own frames, and a brightness button.
    func testOtherReportsLeaveTheBoardInTheCycle() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.rig.connection("AAAA"), b = h.rig.connection("BBBB")
        XCTAssertTrue(h.cycle.start(by: .user, around: a))
        await waitUntilTrue { self.shown(h, "BBBB") == [0] }
        _ = try await b.getStatus()

        h.rig.transport("BBBB").rendererFields = ["lastReason": "gpio_B5_brightness_up"]
        _ = try await b.getStatus()
        h.rig.transport("BBBB").rendererFields = ["lastReason": "automatic", "autoFaceIndex": 2]
        _ = try await b.getStatus()

        XCTAssertEqual(b.output.source, .automatic)
        XCTAssertTrue(h.cycle.isCycling(b))
        h.cycle.stop()
    }
}
