import XCTest
@testable import RinaBoard
@testable import RinaCore

/// Content goes to the boards of an activity as peers (global multi-board
/// design, step 5): each over its own link and queue, none through another,
/// and a board that is slow, fails, is taken or goes away changes nothing
/// for the rest.
@MainActor
final class OutputGroupTests: XCTestCase {
    private func rig(_ ids: [String]) async -> PeerOutputRig {
        let rig = PeerOutputRig(defaults: makeIsolatedDefaults())
        for id in ids { await rig.connect(id) }
        return rig
    }

    /// Long enough for a queued send to have reached a fake board if one
    /// was going to.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(200))
    }

    /// Records how a group ended.
    @MainActor private final class Ends {
        var seen: [OutputGroup.End] = []
    }

    // MARK: - Who gets it

    func testAFrameReachesEveryBoardInScopeUnderOneActivity() async throws {
        let rig = await rig(["AAAA", "BBBB", "CCCC"])
        try rig.target(["AAAA", "BBBB", "CCCC"])
        let a = rig.connection("AAAA")

        let output = a.arbiter.begin(.manual, by: .user, around: a)
        try await output.send(ledFrame(3), playback: .idle, reason: "t")
        await waitUntilTrue { ["AAAA", "BBBB", "CCCC"].allSatisfy { rig.frames($0).last == ledFrame(3).bytes } }

        for id in ["AAAA", "BBBB", "CCCC"] {
            assertOutputGranted(.manual, by: .user, on: rig.connection(id))
            XCTAssertEqual(rig.frames(id).count, 1, "\(id) is sent the frame once, over its own link")
        }
        XCTAssertEqual(a.arbiter.members(of: output.activityID).count, 3)
        XCTAssertEqual(a.arbiter.activities.count, 1)
    }

    /// Whichever board the output is asked of, the others get it the same
    /// way: none of them is the one the rest follow.
    func testItDoesNotMatterWhichBoardInScopeTheOutputIsAskedOf() async throws {
        for asked in ["AAAA", "BBBB"] {
            let rig = await rig(["AAAA", "BBBB"])
            try rig.target(["AAAA", "BBBB"])
            let board = rig.connection(asked)

            let output = board.arbiter.begin(.manual, by: .user, around: board)
            try await output.send(ledFrame(5), playback: .idle, reason: "t")

            await waitUntilTrue { rig.frames("AAAA") == [ledFrame(5).bytes] && rig.frames("BBBB") == [ledFrame(5).bytes] }
        }
    }

    func testOutputAskedOfABoardOutsideTheScopeGoesToThatBoardAlone() async throws {
        let rig = await rig(["AAAA", "BBBB", "CCCC"])
        try rig.target(["AAAA", "BBBB"])
        let outsider = rig.connection("CCCC")

        let output = outsider.arbiter.begin(.manual, by: .user, around: outsider)
        try await output.send(ledFrame(7), playback: .idle, reason: "t")
        await settle()

        XCTAssertEqual(rig.frames("CCCC"), [ledFrame(7).bytes])
        XCTAssertTrue(rig.frames("AAAA").isEmpty)
        XCTAssertTrue(rig.frames("BBBB").isEmpty)
        XCTAssertNil(rig.connection("AAAA").output.source)
    }

    /// With one board in scope the output follows the link it was started
    /// on, not whichever board the pages show later.
    func testASingleBoardOutputStaysOnItsBoardWhenTheCurrentBoardChanges() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        let a = rig.connection("AAAA")
        XCTAssertTrue(rig.sessions.active === rig.session("AAAA"))

        let output = a.arbiter.begin(.video, by: .user, around: a)
        rig.sessions.select(rig.session("BBBB"))
        try await output.send(ledFrame(9), playback: .idle, reason: "t")
        await settle()

        XCTAssertEqual(rig.frames("AAAA"), [ledFrame(9).bytes])
        XCTAssertTrue(rig.frames("BBBB").isEmpty)
        assertOutputGranted(.video, by: .user, on: a)
    }

    // MARK: - A slow or failing board

    func testASlowBoardDoesNotDelayTheOthersAndEndsWithTheLatestFrame() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        try rig.target(["AAAA", "BBBB"])
        rig.transport("BBBB").frameReplyDelay = 2.0
        let a = rig.connection("AAAA")
        let output = a.arbiter.begin(.video, by: .user, around: a)

        let start = Date()
        var last = PackedFrame()
        for led in 0..<50 {
            last = ledFrame(led)
            try await output.send(last, playback: .idle, reason: "t")
        }
        // Fifty sends paced by the quick board, not by the 2 s one.
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertEqual(rig.frames("AAAA").last, last.bytes)

        await waitUntilTrue(timeout: 8) { rig.frames("BBBB").last == last.bytes }
        XCTAssertLessThan(rig.frames("BBBB").count, 50, "frames the slow board had no time for are skipped")
    }

    func testABoardThatRefusesIsRecordedAndDoesNotFailTheOthers() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        try rig.target(["AAAA", "BBBB"])
        rig.transport("BBBB").failCmds.insert("set_mode")
        let a = rig.connection("AAAA"), b = rig.connection("BBBB")
        let output = a.arbiter.begin(.automatic, by: .user, around: a)

        try await output.command(.setMode(mode: "auto"))
        await waitUntilTrue { a.arbiter.sendError(on: b) != nil }
        XCTAssertNil(a.arbiter.sendError(on: a))
        XCTAssertEqual(rig.transport("AAAA").receivedCmdNames.last, "set_mode")

        // The board's next success clears it.
        rig.transport("BBBB").failCmds.remove("set_mode")
        try await output.command(.setMode(mode: "manual"))
        await waitUntilTrue { a.arbiter.sendError(on: b) == nil }
    }

    func testASendEveryBoardRefusesThrowsTheBoardsOwnError() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        try rig.target(["AAAA", "BBBB"])
        rig.transport("AAAA").failCmds.insert("set_mode")
        rig.transport("BBBB").failCmds.insert("set_mode")
        let a = rig.connection("AAAA")
        let output = a.arbiter.begin(.automatic, by: .user, around: a)

        do {
            try await output.command(.setMode(mode: "auto"))
            XCTFail("no board took the command")
        } catch {
            XCTAssertFalse(error is CancellationError, "\(error)")
        }
    }

    /// One board is sent what it was before peers existed, and its error is
    /// the sender's error.
    func testOneBoardIsSentTheCommandItselfAndItsErrorReachesTheSender() async throws {
        let rig = await rig(["AAAA"])
        let a = rig.connection("AAAA")
        let output = a.arbiter.begin(.manual, by: .user, around: a)

        try await output.command(.applySavedFace(index: 2, id: "face-2", reason: nil, playback: nil))
        XCTAssertEqual(rig.transport("AAAA").lastCmdField("apply_saved_face", "index") as? Int, 2)

        rig.transport("AAAA").failCmds.insert("apply_saved_face")
        do {
            try await output.command(.applySavedFace(index: 3, id: nil, reason: nil, playback: nil))
            XCTFail("the board refused")
        } catch {
            XCTAssertFalse(error is CancellationError, "\(error)")
        }
    }

    func testACommandKeepsItsPlaceAmongFrames() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        try rig.target(["AAAA", "BBBB"])
        rig.transport("BBBB").holdCmds.insert("stop_scroll")
        let a = rig.connection("AAAA")
        let output = a.arbiter.begin(.manual, by: .user, around: a)

        try await output.command(.stopScroll(restoreAuto: false, clear: false))
        try await output.send(ledFrame(1), playback: .idle, reason: "t")
        try await output.send(ledFrame(2), playback: .idle, reason: "t")
        await waitUntilTrue { rig.transport("BBBB").heldCount("stop_scroll") == 1 }
        XCTAssertTrue(rig.frames("BBBB").isEmpty, "no frame overtakes the command on the board still answering it")

        rig.transport("BBBB").releaseHeld("stop_scroll")
        await waitUntilTrue { rig.frames("BBBB").last == ledFrame(2).bytes }
        XCTAssertEqual(rig.frames("BBBB"), [ledFrame(2).bytes], "only the latest of the frames queued behind it is sent")
    }

    // MARK: - A board that is taken

    func testOtherOutputTakingOneBoardLeavesTheRestPlaying() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        try rig.target(["AAAA", "BBBB"])
        let a = rig.connection("AAAA"), b = rig.connection("BBBB")
        let ends = Ends()
        let output = a.arbiter.begin(.video, by: .user, around: a) { ends.seen.append($0) }
        try await output.send(ledFrame(1), playback: .idle, reason: "t")
        await waitUntilTrue { rig.frames("BBBB").last == ledFrame(1).bytes }

        // A scroll is started on B alone.
        let text = b.arbiter.request(.text, on: b, by: .user)

        try await output.send(ledFrame(2), playback: .idle, reason: "t")
        try await output.send(ledFrame(3), playback: .idle, reason: "t")
        await settle()
        XCTAssertEqual(rig.frames("AAAA").last, ledFrame(3).bytes)
        XCTAssertEqual(rig.frames("BBBB"), [ledFrame(1).bytes], "the board that was taken is not sent to again")
        XCTAssertTrue(b.output.isCurrent(text.token), "and is not taken back")
        XCTAssertTrue(output.isCurrent)
        XCTAssertFalse(output.contains(b))
        XCTAssertTrue(ends.seen.isEmpty, "the activity goes on with the other board")
        XCTAssertEqual(a.arbiter.members(of: output.activityID).count, 1)

        // A board that was taken does not come back with its link either.
        rig.drop("BBBB")
        await rig.bringBack("BBBB")
        try await output.send(ledFrame(4), playback: .idle, reason: "t")
        await settle()
        XCTAssertTrue(rig.frames("BBBB").isEmpty)
        XCTAssertNil(b.output.source)

        // Only the last board leaving ends the activity.
        a.arbiter.request(.text, on: a, by: .user)
        XCTAssertEqual(ends.seen, [.taken])
        XCTAssertFalse(output.isCurrent)
    }

    /// Frames queued for a board under a lease it lost are dropped, not
    /// sent under whatever lease the board holds next.
    func testWorkQueuedUnderALostLeaseIsNotSentUnderTheNextOne() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        try rig.target(["AAAA", "BBBB"])
        rig.transport("BBBB").holdCmds.insert("stop_scroll")
        let a = rig.connection("AAAA"), b = rig.connection("BBBB")
        let output = a.arbiter.begin(.manual, by: .user, around: a)

        try await output.command(.stopScroll(restoreAuto: false, clear: false))
        try await output.send(ledFrame(1), playback: .idle, reason: "queued behind the held command")
        await waitUntilTrue { rig.transport("BBBB").heldCount("stop_scroll") == 1 }

        b.arbiter.request(.manual, on: b, by: .user)
        rig.transport("BBBB").releaseHeld("stop_scroll")
        await settle()

        XCTAssertTrue(rig.frames("BBBB").isEmpty)
        XCTAssertEqual(rig.frames("AAAA"), [ledFrame(1).bytes])
    }

    // MARK: - Which boards an activity restarts on

    /// A restart (an unmute, an audio interruption) goes to the boards the
    /// activity was playing on, not to the scope as it is now.
    func testAnActivityKnowsTheBoardsItPlaysOn() async throws {
        let rig = await rig(["AAAA", "BBBB", "CCCC"])
        try rig.target(["AAAA", "BBBB", "CCCC"])
        let a = rig.connection("AAAA")

        let whole = a.arbiter.begin(.video, by: .user, around: a)
        XCTAssertEqual(whole.playingMemberIDs, Set(["AAAA", "BBBB", "CCCC"].map(FakeBoardIdentity.uuid)))
        whole.end()
        let part = BoardOutputContext.$memberLimit.withValue([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("CCCC")]) {
            a.arbiter.begin(.video, by: .user, around: a)
        }
        XCTAssertEqual(part.playingMemberIDs, Set(["AAAA", "CCCC"].map(FakeBoardIdentity.uuid)))
        part.end()
        XCTAssertNil(part.playingMemberIDs, "an ended activity plays on nothing")
    }

    /// A member waiting to rejoin is still a board the activity plays on: a
    /// restart (an unmute) must not leave it behind.
    func testARestartKeepsAMemberThatIsWaitingToRejoin() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        try rig.target(["AAAA", "BBBB"])
        let a = rig.connection("AAAA")

        let group = a.arbiter.begin(.video, by: .user, around: a)
        rig.drop("BBBB")
        await settle()

        XCTAssertEqual(group.playingMemberIDs, Set(["AAAA", "BBBB"].map(FakeBoardIdentity.uuid)), "B is away, not gone")
    }

    /// An activity none of whose boards is in the scope still restarts on
    /// the board whose link dropped, never on the whole scope.
    func testADropRecordNamesTheDroppingBoardWhenNoScopeIdMatches() async throws {
        let rig = await rig(["AAAA", "BBBB", "CCCC"])
        try rig.target(["AAAA", "BBBB"])
        let outsider = rig.connection("CCCC")
        let group = outsider.arbiter.begin(.video, by: .user, around: outsider)
        defer { group.end() }

        rig.drop("CCCC")
        let record = try XCTUnwrap(outsider.arbiter.takeInterrupted(on: outsider))

        XCTAssertEqual(record.members, [], "no scope board is named, so none is asked to join")
    }

    /// An id command names a face in one board's own library: it is for
    /// that board only, whatever the scope was narrowed to.
    func testAFaceIdIsOnlyForTheBoardWhoseLibraryItNames() async throws {
        let rig = await rig(["AAAA", "BBBB", "CCCC"])
        try rig.target(["AAAA", "BBBB", "CCCC"])
        let a = rig.connection("AAAA")

        XCTAssertFalse(a.arbiter.goesToThisBoardAlone(a), "the whole scope")
        BoardOutputContext.$memberLimit.withValue([FakeBoardIdentity.uuid("BBBB")]) {
            XCTAssertFalse(a.arbiter.goesToThisBoardAlone(a), "narrowed to B: not A's library")
        }
        BoardOutputContext.$memberLimit.withValue([FakeBoardIdentity.uuid("AAAA")]) {
            XCTAssertTrue(a.arbiter.goesToThisBoardAlone(a), "narrowed to A")
        }
        let outsider = await self.rig(["DDDD"])
        let d = outsider.connection("DDDD")
        XCTAssertTrue(d.arbiter.goesToThisBoardAlone(d), "a board in no scope")
    }

    // MARK: - A board that drops and returns

    func testABoardThatDropsAndReturnsDoesNotDisturbTheOthersAndIsGivenTheStreamAgain() async throws {
        let rig = await rig(["AAAA", "BBBB", "CCCC"])
        try rig.target(["AAAA", "BBBB", "CCCC"])
        let a = rig.connection("AAAA")
        let ends = Ends()
        let output = a.arbiter.begin(.video, by: .user, around: a) { ends.seen.append($0) }
        try await output.send(ledFrame(1), playback: .idle, reason: "t")
        await waitUntilTrue { rig.frames("BBBB").last == ledFrame(1).bytes && rig.frames("CCCC").last == ledFrame(1).bytes }
        let leaseA = a.output.session, leaseC = rig.connection("CCCC").output.session

        rig.drop("BBBB")
        try await output.send(ledFrame(2), playback: .idle, reason: "t")
        await waitUntilTrue { rig.frames("AAAA").last == ledFrame(2).bytes && rig.frames("CCCC").last == ledFrame(2).bytes }
        XCTAssertTrue(ends.seen.isEmpty)

        // The returning board is shown what the others show without a new
        // send, then goes on with the stream.
        let returned = await rig.bringBack("BBBB")
        await waitUntilTrue { returned.receivedFrameBytes.last == ledFrame(2).bytes }
        assertOutputGranted(.video, by: .user, on: rig.connection("BBBB"))
        try await output.send(ledFrame(3), playback: .idle, reason: "t")
        await waitUntilTrue { returned.receivedFrameBytes.last == ledFrame(3).bytes }

        XCTAssertEqual(rig.frames("AAAA"), [1, 2, 3].map { ledFrame($0).bytes }, "nothing was sent twice to a board that stayed")
        XCTAssertEqual(rig.frames("CCCC"), [1, 2, 3].map { ledFrame($0).bytes })
        XCTAssertEqual(a.output.session, leaseA, "the boards that stayed kept their lease")
        XCTAssertEqual(rig.connection("CCCC").output.session, leaseC)
        XCTAssertTrue(ends.seen.isEmpty)
    }

    func testAStreamWhoseLinksAllDropGoesOnWhenABoardReturns() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        try rig.target(["AAAA", "BBBB"])
        let a = rig.connection("AAAA")
        let ends = Ends()
        let output = a.arbiter.begin(.automatic, by: .user, around: a) { ends.seen.append($0) }
        try await output.send(ledFrame(1), playback: .idle, reason: "t")

        rig.drop("AAAA")
        XCTAssertTrue(ends.seen.isEmpty)
        rig.drop("BBBB")
        XCTAssertEqual(ends.seen, [.linkLost])
        XCTAssertFalse(output.isCurrent)
        // No board takes this one; a board that returns is shown it.
        do {
            try await output.send(ledFrame(2), playback: .idle, reason: "t")
            XCTFail("no board is connected")
        } catch {}

        let returned = await rig.bringBack("BBBB")
        await waitUntilTrue { returned.receivedFrameBytes.last == ledFrame(2).bytes }
        XCTAssertTrue(output.isCurrent)
    }

    func testAStreamItsOwnerEndedDoesNotComeBackWithABoard() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        try rig.target(["AAAA", "BBBB"])
        let a = rig.connection("AAAA")
        let output = a.arbiter.begin(.lipSync, by: .user, around: a)
        try await output.send(ledFrame(1), playback: .idle, reason: "t")
        rig.drop("BBBB")

        output.end()
        XCTAssertNil(a.output.source, "ending gives the boards up")
        let returned = await rig.bringBack("BBBB")
        await settle()

        XCTAssertTrue(returned.receivedFrameBytes.isEmpty)
        XCTAssertNil(rig.connection("BBBB").output.source)
    }

    func testAFaceSentByHandIsNotReplayedToABoardThatReturns() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        try rig.target(["AAAA", "BBBB"])
        let a = rig.connection("AAAA")
        let output = a.arbiter.begin(.manual, by: .user, around: a)
        try await output.send(ledFrame(1), playback: .idle, reason: "t")
        await waitUntilTrue { rig.frames("BBBB").last == ledFrame(1).bytes }

        rig.drop("BBBB")
        let returned = await rig.bringBack("BBBB")
        await settle()

        XCTAssertTrue(returned.receivedFrameBytes.isEmpty)
        XCTAssertNil(rig.connection("BBBB").output.source)
    }

    /// The one board of a single-board output is not waited for: its
    /// output ends with its link, as before.
    func testOneBoardsOutputEndsWithItsLink() async throws {
        let rig = await rig(["AAAA"])
        let a = rig.connection("AAAA")
        let ends = Ends()
        let output = a.arbiter.begin(.lipSync, by: .user, around: a) { ends.seen.append($0) }
        try await output.send(ledFrame(1), playback: .idle, reason: "t")

        rig.drop("AAAA")
        XCTAssertEqual(ends.seen, [.linkLost])
        let returned = await rig.bringBack("AAAA")
        await settle()

        XCTAssertTrue(returned.receivedFrameBytes.isEmpty)
        XCTAssertNil(a.output.source)
    }

    /// A board whose session is removed while it is a member leaves without
    /// a crash, and the others go on.
    func testRemovingABoardsSessionMidStreamLeavesTheOthersPlaying() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        try rig.target(["AAAA", "BBBB"])
        let a = rig.connection("AAAA")
        let output = a.arbiter.begin(.video, by: .user, around: a)
        try await output.send(ledFrame(1), playback: .idle, reason: "t")
        await waitUntilTrue { rig.frames("BBBB").last == ledFrame(1).bytes }
        weak let removed = rig.connection("BBBB")
        let key = try XCTUnwrap(rig.session("BBBB").boardID)

        rig.sessions.remove(id: key)
        await waitUntilTrue("the removed connection is still retained") { removed == nil }
        try await output.send(ledFrame(2), playback: .idle, reason: "t")

        XCTAssertEqual(rig.frames("AAAA").last, ledFrame(2).bytes)
        XCTAssertTrue(output.isCurrent)
    }

    /// 即时预览 asks for its boards again when one of them is not being
    /// sent to.
    func testAnOutputIsWholeOnlyWhileEveryConnectedBoardItStartedOnPlaysIt() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        try rig.target(["AAAA", "BBBB"])
        let a = rig.connection("AAAA"), b = rig.connection("BBBB")
        let output = a.arbiter.begin(.manual, by: .user, around: a)
        XCTAssertTrue(output.isWhole)

        rig.drop("BBBB")
        XCTAssertTrue(output.isWhole, "a board without a link is not missing out")
        await rig.bringBack("BBBB")
        XCTAssertFalse(output.isWhole, "the board is back and is not being sent the face")

        let again = a.arbiter.begin(.manual, by: .user, around: a, continuing: true)
        XCTAssertTrue(again.isWhole)
        b.arbiter.request(.text, on: b, by: .user)
        XCTAssertFalse(again.isWhole, "other output took one of its boards")
        XCTAssertTrue(again.isCurrent)
    }

    // MARK: - Ending

    func testDetachingLeavesTheBoardsHoldingWhatTheyShow() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        try rig.target(["AAAA", "BBBB"])
        let a = rig.connection("AAAA"), b = rig.connection("BBBB")
        let ends = Ends()
        let output = a.arbiter.begin(.performance, by: .user, around: a) { ends.seen.append($0) }
        try await output.send(ledFrame(1), playback: .idle, reason: "t")

        output.detach()

        XCTAssertEqual(a.output.source, .performance)
        XCTAssertEqual(b.output.source, .performance)
        XCTAssertFalse(output.isCurrent)
        // Its owner let go of it, so it is told nothing when the boards move on.
        a.arbiter.request(.manual, on: a, by: .user)
        b.arbiter.request(.manual, on: b, by: .user)
        XCTAssertTrue(ends.seen.isEmpty)
    }

    // MARK: - Two activities

    func testTwoActivitiesOnDifferentBoardsDoNotAffectEachOther() async throws {
        let rig = await rig(["AAAA", "BBBB", "CCCC"])
        try rig.target(["AAAA", "BBBB"])
        let a = rig.connection("AAAA"), c = rig.connection("CCCC")
        let videoEnds = Ends(), lipSyncEnds = Ends()
        let video = a.arbiter.begin(.video, by: .user, around: a) { videoEnds.seen.append($0) }
        let lipSync = c.arbiter.begin(.lipSync, by: .user, around: c) { lipSyncEnds.seen.append($0) }

        try await video.send(ledFrame(1), playback: .idle, reason: "video")
        try await lipSync.send(ledFrame(2), playback: .idle, reason: "lipsync")
        await waitUntilTrue { rig.frames("BBBB").last == ledFrame(1).bytes }
        XCTAssertEqual(rig.frames("AAAA"), [ledFrame(1).bytes])
        XCTAssertEqual(rig.frames("CCCC"), [ledFrame(2).bytes])
        XCTAssertEqual(Set(a.arbiter.activities.map(\.source)), [.video, .lipSync])

        // One ends; the other does not notice.
        lipSync.end()
        try await video.send(ledFrame(3), playback: .idle, reason: "video")
        XCTAssertTrue(video.isWhole)
        XCTAssertTrue(videoEnds.seen.isEmpty)
        XCTAssertNil(c.output.source)
        XCTAssertEqual(rig.frames("CCCC"), [ledFrame(2).bytes])
    }

    // MARK: - With a group scroll

    func testAFaceToEveryBoardOfAPlayingGroupSupersedesItsScroll() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        let group = try rig.target(["AAAA", "BBBB"])
        try await rig.coordinator.play(group: group, text: "AB", fps: 10, loop: true)
        XCTAssertTrue(rig.coordinator.isPlaying)
        let starts = rig.transport("BBBB").sentGroupStartAtUs.count
        let a = rig.connection("AAAA")

        let output = a.arbiter.begin(.manual, by: .user, around: a)
        try await output.send(ledFrame(1), playback: .idle, reason: "t")

        XCTAssertFalse(rig.coordinator.isPlaying)
        XCTAssertNil(rig.coordinator.activeGroupID)
        #if DEBUG
        await rig.coordinator.debugReanchorNow()
        #endif
        XCTAssertEqual(rig.transport("BBBB").sentGroupStartAtUs.count, starts, "nothing re-anchors the scroll")
        XCTAssertEqual(rig.connection("BBBB").output.source, .manual)
    }

    func testAFaceToOneBoardOfAPlayingGroupLeavesTheScrollOnTheOthers() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        let group = try rig.target(["AAAA", "BBBB"])
        try await rig.coordinator.play(group: group, text: "AB", fps: 10, loop: true)
        rig.selection.target = .single
        let a = rig.connection("AAAA"), b = rig.connection("BBBB")
        XCTAssertTrue(rig.sessions.active === rig.session("AAAA"))

        let output = a.arbiter.begin(.manual, by: .user, around: a)
        try await output.send(ledFrame(1), playback: .idle, reason: "t")
        await settle()

        XCTAssertTrue(rig.coordinator.isPlaying)
        XCTAssertEqual(b.output.source, .group)
        XCTAssertTrue(rig.frames("BBBB").isEmpty)
    }
}

// MARK: - Fake transport

/// Minimal copy of `GroupFakeTransport` (private to `BoardGroupTests.swift`)
/// extended with per-command failure/delay and SET_FRAME recording for the
/// multi-board tests.
@MainActor
final class GroupControlFakeTransport: @MainActor RinaTransport {
    let kind: TransportKind = .bluetooth
    let preferredChunkBytes = 512
    var bootId = "aaaaaaaa"
    var caps = ["identify", "clock_sample", "scroll_view", "group_start"]
    /// The uuid this fake board reports in `get_info`.
    var boardUUID = UUID().uuidString
    /// How many `GET_FRAME` replies this transport has built, including the
    /// handshake. Tests snapshot it around a face apply.
    private(set) var getFrameCount = 0
    var rendererBrightness: Int?
    var rendererColor: String?
    var rendererAutoIntervalMs: Int?
    /// The `v` of the status reply, as the firmware's state version.
    var statusVersion: Int?
    /// Firmware `renderer.mode`, as reported by `getStatus`.
    var rendererMode = "manual"
    /// Further `renderer` fields of the status reply, e.g. scroll state.
    var rendererFields: [String: Any] = [:]
    /// Extra fields of the `get_preview_sync` reply (a reported scroll position).
    var previewFields: [String: Any] = [:]
    var clockRxUs: Int64 = 1_000
    var clockTxUs: Int64 = 1_200
    var cmdReplyDelay: [String: TimeInterval] = [:]
    var frameReplyDelay: TimeInterval = 0
    var failCmds: Set<String> = []
    /// Commands named here never get a reply until `releaseHeld(_:)` is
    /// called — deterministic, unlike `cmdReplyDelay`'s wall-clock delay,
    /// which a loaded machine can blow through (a test racing a fixed delay
    /// against several other sends is exactly the kind of flake a shared-Mac
    /// load skews).
    var holdCmds: Set<String> = []
    /// Commands this board's firmware predates: answered with the ERR frame
    /// real firmware sends for a command it does not know.
    var unknownCmds: Set<String> = []
    /// While set, every status read is answered with an error: a board whose
    /// setup read failed, so the app does not know what it is doing.
    var failsStatusRead = false
    /// The face document `get_faces` reads, served in pages as the firmware
    /// does (a 4-byte generation, then the page; FLAG_MORE until the last).
    /// Nil keeps the old bare `{"ok":true}` reply.
    var facesDocument: Data?
    var facesDocumentGen: UInt32 = 1
    private(set) var facesPageCount = 0
    /// Every request this transport answered, by message type.
    private(set) var requestTypeCounts: [UInt8: Int] = [:]
    private var heldRequests: [String: [RinaLinkFrame]] = [:]
    /// While set, an upload's blob begin gets no reply until
    /// `releaseBlobBegin()`: an upload that stays in flight.
    var holdsBlobBegin = false
    private var heldBlobBegins: [RinaLinkFrame] = []
    var blobBeginHeldCount: Int { heldBlobBegins.count }
    private(set) var sentGroupStartAtUs: [Int64] = []
    private(set) var receivedCmdNames: [String] = []
    private(set) var receivedFrameBytes: [[UInt8]] = []
    /// How many uploads (a scroll bitmap, a face document) were started.
    private(set) var blobBeginCount = 0
    private var lastBlobBegin: [String: Any]?
    /// How many uploads were finished and how many were given up.
    private(set) var blobEndCount = 0
    private(set) var blobAbortCount = 0
    private var lastCmdPayloads: [String: [String: Any]] = [:]

    private let decoder = RinaLinkDecoder()
    private var stateContinuation: AsyncStream<TransportState>.Continuation?
    private var incomingContinuation: AsyncStream<Data>.Continuation?

    func lastCmdField(_ cmd: String, _ key: String) -> Any? {
        lastCmdPayloads[cmd]?[key]
    }

    func stateStream() -> AsyncStream<TransportState> { AsyncStream { stateContinuation = $0 } }
    func incomingStream() -> AsyncStream<Data> { AsyncStream { incomingContinuation = $0 } }
    func connect() async throws { stateContinuation?.yield(.connected) }
    func disconnect() { stateContinuation?.yield(.disconnected) }

    func send(_ data: Data) async throws {
        for request in decoder.feed(data) {
            requestTypeCounts[request.type, default: 0] += 1
            if request.type == RinaLinkMessageType.blobEnd.rawValue { blobEndCount += 1 }
            if request.type == RinaLinkMessageType.blobAbort.rawValue { blobAbortCount += 1 }
            if holdsBlobBegin, request.type == RinaLinkMessageType.blobBegin.rawValue {
                heldBlobBegins.append(request)
                continue
            }
            if let cmd = cmdName(of: request), holdCmds.contains(cmd) {
                heldRequests[cmd, default: []].append(request)
                continue
            }
            let delay = delay(for: request)
            if delay > 0 {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    guard let self else { return }
                    self.emitReply(request, payload: self.replyPayload(for: request))
                }
            } else {
                emitReply(request, payload: replyPayload(for: request))
            }
        }
    }

    /// Replies to every request currently held for `cmd` (see `holdCmds`).
    func releaseHeld(_ cmd: String) {
        guard let requests = heldRequests.removeValue(forKey: cmd) else { return }
        for request in requests {
            emitReply(request, payload: replyPayload(for: request))
        }
    }

    func releaseBlobBegin() {
        holdsBlobBegin = false
        let requests = heldBlobBegins
        heldBlobBegins = []
        for request in requests { emitReply(request, payload: replyPayload(for: request)) }
    }

    func heldCount(_ cmd: String) -> Int {
        heldRequests[cmd]?.count ?? 0
    }

    private func cmdName(of request: RinaLinkFrame) -> String? {
        guard request.type == RinaLinkMessageType.cmd.rawValue,
              let object = try? JSONSerialization.jsonObject(with: request.payload) as? [String: Any] else { return nil }
        return object["cmd"] as? String
    }

    private func delay(for request: RinaLinkFrame) -> TimeInterval {
        if request.type == RinaLinkMessageType.setFrame.rawValue { return frameReplyDelay }
        guard let cmd = cmdName(of: request) else { return 0 }
        return cmdReplyDelay[cmd] ?? 0
    }

    private func emitReply(_ request: RinaLinkFrame, payload: Data) {
        let isUnknown = (cmdName(of: request).map(unknownCmds.contains) ?? false)
            || (failsStatusRead && request.type == RinaLinkMessageType.getStatus.rawValue)
        var flags: UInt8 = 0
        if let document = facesDocument, request.type == RinaLinkMessageType.getFaces.rawValue,
           let object = try? JSONSerialization.jsonObject(with: request.payload) as? [String: Any] {
            let offset = object["offset"] as? Int ?? 0
            if offset + (payload.count - 4) < document.count { flags = RinaLinkFrameConstants.flagMore }
        }
        incomingContinuation?.yield(try! RinaLinkEncoder.encode(
            RinaLinkFrame(type: isUnknown ? RinaLinkMessageType.error.rawValue : request.type | 0x80,
                          seq: request.seq, flags: flags, payload: payload)
        ))
    }

    /// One `get_faces` page of `facesDocument`; an unchanged conditional
    /// read is answered with the generation alone, as the firmware does.
    private func facesPage(_ document: Data, request: RinaLinkFrame) -> Data {
        facesPageCount += 1
        let object = (try? JSONSerialization.jsonObject(with: request.payload) as? [String: Any]) ?? [:]
        let offset = object["offset"] as? Int ?? 0
        var reply = withUnsafeBytes(of: facesDocumentGen.littleEndian) { Data($0) }
        if object["ifUnchanged"] as? Bool == true, (object["gen"] as? NSNumber)?.uint32Value == facesDocumentGen {
            return reply
        }
        let page = 480
        reply.append(document.subdata(in: min(offset, document.count)..<min(offset + page, document.count)))
        return reply
    }

    private func replyPayload(for request: RinaLinkFrame) -> Data {
        switch RinaLinkMessageType(rawValue: request.type) {
        case .getStatus:
            var object: [String: Any] = ["ok": true, "power": [:], "wifi": ["ip": "192.168.4.1"]]
            if let statusVersion { object["v"] = statusVersion }
            var renderer = rendererFields.merging(["mode": rendererMode]) { $1 }
            if let rendererBrightness { renderer["brightness"] = rendererBrightness }
            if let rendererColor { renderer["color"] = rendererColor }
            if let rendererAutoIntervalMs { renderer["autoIntervalMs"] = rendererAutoIntervalMs }
            object["renderer"] = renderer
            return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        case .getPreviewSync:
            let object = previewFields.merging(["ok": true, "mode": "manual"]) { old, _ in old }
            return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        case .getFaces where facesDocument != nil:
            return facesPage(facesDocument!, request: request)
        case .getFrame:
            getFrameCount += 1
            return PackedFrame().data
        case .setFrame:
            let bytes = Array(request.payload.suffix(PackedFrame.byteCount))
            receivedFrameBytes.append(bytes)
            return Data(#"{"ok":true}"#.utf8)
        case .blobBegin:
            blobBeginCount += 1
            lastBlobBegin = try? JSONSerialization.jsonObject(with: request.payload) as? [String: Any]
            return Data(#"{"ok":true,"offset":0,"chunkMax":512}"#.utf8)
        case .blobChunk:
            let offset = request.payload.prefix(4).withUnsafeBytes { $0.load(as: UInt32.self) }
            let newOffset = Int(offset) + max(0, request.payload.count - 4)
            return (try? JSONSerialization.data(withJSONObject: ["ok": true, "offset": newOffset])) ?? Data()
        case .blobEnd:
            return ScrollBlobReply.endPayload(forBegin: lastBlobBegin)
        case .cmd:
            guard let object = try? JSONSerialization.jsonObject(with: request.payload) as? [String: Any],
                  let cmd = object["cmd"] as? String else {
                return Data(#"{"ok":true}"#.utf8)
            }
            receivedCmdNames.append(cmd)
            lastCmdPayloads[cmd] = object
            if unknownCmds.contains(cmd) {
                return Data(#"{"ok":false,"error":"unknown command: \#(cmd)","code":400}"#.utf8)
            }
            if failCmds.contains(cmd) {
                return (try? JSONSerialization.data(withJSONObject: ["ok": false, "error": "denied"])) ?? Data()
            }
            switch cmd {
            case "get_info":
                return (try? JSONSerialization.data(withJSONObject: ["ok": true, "proto": 1, "bootId": bootId, "caps": caps, "uuid": boardUUID])) ?? Data()
            case "clock_sample":
                return (try? JSONSerialization.data(withJSONObject: ["ok": true, "rxUs": clockRxUs, "txUs": clockTxUs, "bootId": bootId])) ?? Data()
            case "group_start":
                if let atUs = object["atUs"] as? NSNumber { sentGroupStartAtUs.append(atUs.int64Value) }
                return (try? JSONSerialization.data(withJSONObject: ["ok": true, "nowUs": 0, "frameCount": 10])) ?? Data()
            case "identify":
                return (try? JSONSerialization.data(withJSONObject: [
                    "ok": true, "shown": true, "number": object["number"] ?? 1, "ttlMs": object["ttlMs"] ?? 5000,
                ])) ?? Data()
            case "stop_scroll":
                return Data(#"{"ok":true}"#.utf8)
            case "apply_saved_face":
                let index = object["index"] as? Int ?? 0
                return (try? JSONSerialization.data(withJSONObject: [
                    "ok": true, "autoFaceIndex": index, "autoFaceId": "face-\(index)",
                ] as [String: Any])) ?? Data()
            default:
                return Data(#"{"ok":true}"#.utf8)
            }
        default:
            return Data(#"{"ok":true}"#.utf8)
        }
    }
}
