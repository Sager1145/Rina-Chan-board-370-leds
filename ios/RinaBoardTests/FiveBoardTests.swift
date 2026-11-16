import XCTest
@testable import RinaBoard
@testable import RinaCore

/// Five fake boards in every combination the app allows: each set plays on its
/// own, so starting, pausing, stopping or losing a board of one never reaches
/// the boards of another.
@MainActor
final class FiveBoardTests: XCTestCase {
    static let ids = ["AAAA", "BBBB", "CCCC", "DDDD", "EEEE"]

    /// Five boards on one session store, groups saved but none targeted.
    @MainActor private struct FiveBoards {
        let rig: PeerOutputRig
        let runtimes: BoardRuntimeStore

        init() async {
            rig = PeerOutputRig(defaults: UserDefaults(suiteName: "FiveBoardTests.\(UUID().uuidString)")!)
            for id in FiveBoardTests.ids { await rig.connect(id) }
            runtimes = BoardRuntimeStore(sessions: rig.sessions, groups: rig.groups, coordinator: rig.coordinator,
                                         isInSyncedAuto: { _ in false })
        }

        @discardableResult
        func group(_ ids: [String], mode: BoardGroup.Mode = .stitched) throws -> BoardGroup {
            let group = rig.groups.create(name: "组 \(ids.joined())")
            rig.groups.setMode(id: group.id, mode: mode)
            for id in ids {
                try rig.groups.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
            }
            return rig.groups.groups.first { $0.id == group.id }!
        }

        func play(_ group: BoardGroup, text: String = "AB") async throws {
            try await rig.coordinator.play(group: group, text: text, fps: 10, loop: true)
        }

        func commands(_ id: String) -> [String] { rig.transport(id).receivedCmdNames }
        func stops(_ id: String) -> Int { commands(id).filter { $0 == "stop_scroll" }.count }
        func mode(_ id: String) -> OutputArbitration.BoardMode { runtimes.runtime(for: FakeBoardIdentity.uuid(id)).mode }
    }

    func testTwoStitchedSetsPlayAtOnceAndTheFirstIsNeverStopped() async throws {
        let five = await FiveBoards()
        let first = try five.group(["AAAA", "BBBB", "CCCC"])
        let second = try five.group(["DDDD", "EEEE"])
        try await five.play(first)
        let before = ["AAAA", "BBBB", "CCCC"].map { five.commands($0) }
        try await five.play(second)

        for (index, id) in ["AAAA", "BBBB", "CCCC"].enumerated() {
            XCTAssertEqual(five.commands(id), before[index], "\(id) got nothing from the second set's start")
            XCTAssertEqual(five.stops(id), 0, id)
        }
        XCTAssertTrue(five.rig.coordinator.isActive(first.id))
        XCTAssertTrue(five.rig.coordinator.isActive(second.id))
        XCTAssertEqual(Set(five.rig.coordinator.activeGroupIDs), [first.id, second.id])
        XCTAssertEqual(five.mode("AAAA"), .stitched(slot: 0, phase: .playing))
        XCTAssertEqual(five.mode("CCCC"), .stitched(slot: 2, phase: .playing))
        XCTAssertEqual(five.mode("DDDD"), .stitched(slot: 0, phase: .playing))
        XCTAssertEqual(five.mode("EEEE"), .stitched(slot: 1, phase: .playing))
        XCTAssertEqual(five.runtimes.runtime(for: FakeBoardIdentity.uuid("AAAA")).stitchSize, 3)
        XCTAssertEqual(five.runtimes.runtime(for: FakeBoardIdentity.uuid("EEEE")).stitchSize, 2)
        XCTAssertEqual(five.runtimes.engagedStitches().count, 2)
    }

    func testStoppingOrPausingOneSetLeavesTheOtherUntouched() async throws {
        let five = await FiveBoards()
        let first = try five.group(["AAAA", "BBBB", "CCCC"])
        let second = try five.group(["DDDD", "EEEE"])
        try await five.play(first)
        try await five.play(second)

        let secondBefore = ["DDDD", "EEEE"].map { five.commands($0) }
        await five.rig.coordinator.pause(group: first)
        XCTAssertTrue(five.rig.coordinator.engine(for: first.id).isPaused)
        XCTAssertFalse(five.rig.coordinator.engine(for: second.id).isPaused)
        for (index, id) in ["DDDD", "EEEE"].enumerated() {
            XCTAssertEqual(five.commands(id), secondBefore[index], "pausing the first set sent \(id) nothing")
        }

        let firstBefore = ["AAAA", "BBBB", "CCCC"].map { five.commands($0) }
        await five.rig.coordinator.stop(group: second)
        XCTAssertFalse(five.rig.coordinator.isActive(second.id))
        XCTAssertTrue(five.rig.coordinator.isActive(first.id))
        XCTAssertEqual(five.stops("DDDD"), 1)
        for (index, id) in ["AAAA", "BBBB", "CCCC"].enumerated() {
            XCTAssertEqual(five.commands(id), firstBefore[index], "stopping the second set sent \(id) nothing")
        }
        XCTAssertEqual(five.mode("AAAA"), .stitched(slot: 0, phase: .paused))
        XCTAssertEqual(five.mode("DDDD"), .idle)
    }

    func testLosingABoardOfOneSetLeavesTheOtherSetsAnchorAlone() async throws {
        let five = await FiveBoards()
        let first = try five.group(["AAAA", "BBBB", "CCCC"])
        let second = try five.group(["DDDD", "EEEE"])
        try await five.play(first)
        try await five.play(second)
        let firstStarts = ["AAAA", "BBBB", "CCCC"].map { five.rig.transport($0).sentGroupStartAtUs.count }

        five.rig.drop("DDDD")
        await five.rig.coordinator.engine(for: second.id).debugReanchorNow()

        XCTAssertTrue(five.rig.coordinator.isActive(first.id))
        XCTAssertTrue(five.rig.coordinator.isActive(second.id), "the set keeps its place for the board to return")
        for (index, id) in ["AAAA", "BBBB", "CCCC"].enumerated() {
            XCTAssertEqual(five.rig.transport(id).sentGroupStartAtUs.count, firstStarts[index], id)
            XCTAssertEqual(five.stops(id), 0, id)
        }
    }

    /// The sets share board B. The second play takes it (latest wins); the first
    /// keeps A, and its Stop never reaches B.
    func testASharedBoardGoesToTheLatestSetAndTheOlderStopLeavesItAlone() async throws {
        let five = await FiveBoards()
        let first = try five.group(["AAAA", "BBBB"])
        let second = try five.group(["BBBB", "CCCC"])
        try await five.play(first)
        try await five.play(second)

        XCTAssertTrue(five.rig.coordinator.isActive(first.id), "A still plays the first set")
        XCTAssertTrue(five.rig.coordinator.isActive(second.id))
        XCTAssertEqual(five.stops("AAAA"), 0)
        XCTAssertEqual(five.mode("BBBB"), .stitched(slot: 0, phase: .playing))

        let bBefore = five.commands("BBBB")
        await five.rig.coordinator.stop(group: first)
        XCTAssertEqual(five.stops("AAAA"), 1)
        XCTAssertEqual(five.commands("BBBB"), bBefore, "the first set's Stop does not touch the board the second set holds")
        XCTAssertTrue(five.rig.coordinator.isActive(second.id))
        XCTAssertEqual(five.rig.connection("BBBB").output.source, .group)
    }

    /// While the second set holds B, the first set must not offer B a rejoin:
    /// one tap would pull B out of the stitch it plays in.
    func testOverlappingSetsOfferNoJoinForABoardTheNewerSetHolds() async throws {
        let five = await FiveBoards()
        let first = try five.group(["AAAA", "BBBB"])
        let second = try five.group(["BBBB", "CCCC"])
        try await five.play(first)
        try await five.play(second)

        XCTAssertNil(five.rig.coordinator.joinOffer(boardID: FakeBoardIdentity.uuid("BBBB"), in: first.id), "B plays in the second set")
        let bBefore = five.commands("BBBB")
        await five.rig.coordinator.join(boardID: FakeBoardIdentity.uuid("BBBB"))
        XCTAssertEqual(five.commands("BBBB"), bBefore, "a join tap for B reaches nothing")
        XCTAssertEqual(five.mode("BBBB"), .stitched(slot: 0, phase: .playing))
    }

    /// B sits in two playing sets and left both by a face. Each set's own list
    /// offers the rejoin, and a tap in one set's list lands in that set only.
    func testARejoinFromOneSetsListLandsInThatSet() async throws {
        for firstTapsFirst in [true, false] {
            let five = await FiveBoards()
            let first = try five.group(["AAAA", "BBBB"])
            let second = try five.group(["BBBB", "CCCC"])
            try await five.play(first)
            try await five.play(second)
            try await five.rig.connection("BBBB").sendManualFrame(ledFrame(7), reason: "test")
            let pool = five.rig.coordinator
            let b = BoardGroup.Member(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "BBBB")
            XCTAssertEqual(pool.joinOffer(boardID: FakeBoardIdentity.uuid("BBBB"), in: first.id), .rejoin)
            XCTAssertEqual(pool.joinOffer(boardID: FakeBoardIdentity.uuid("BBBB"), in: second.id), .rejoin)

            let target = firstTapsFirst ? first : second
            let other = firstTapsFirst ? second : first
            await pool.join(boardID: FakeBoardIdentity.uuid("BBBB"), in: target.id)
            XCTAssertTrue(pool.engine(for: target.id).isLiveParticipant(b), "the tapped set got the board")
            XCTAssertFalse(pool.engine(for: other.id).isLiveParticipant(b), "the other set did not")
        }
    }

    /// While the second set holds B, the first set's own member status names
    /// that set instead of reading the second set's "playing".
    func testASharedBoardReadsAsPlayingInTheOtherSetUnderTheOlderSet() async throws {
        let five = await FiveBoards()
        let first = try five.group(["AAAA", "BBBB"])
        let second = try five.group(["BBBB", "CCCC"])
        try await five.play(first)
        try await five.play(second)
        let pool = five.rig.coordinator
        let b = BoardGroup.Member(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "BBBB")
        let a = BoardGroup.Member(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "AAAA")

        XCTAssertEqual(pool.status(for: b, in: second.id), .playing)
        XCTAssertEqual(pool.status(for: b, in: first.id), .playingInOtherSet(second.name))
        XCTAssertEqual(pool.status(for: a, in: first.id), .playing)
    }

    /// A mirror set and a stitched set play side by side, each on its own boards.
    func testAMirrorSetAndAStitchedSetPlayAtOnce() async throws {
        let five = await FiveBoards()
        let stitch = try five.group(["AAAA", "BBBB"])
        let mirror = try five.group(["CCCC", "DDDD", "EEEE"], mode: .mirror)
        try await five.play(stitch)
        let stitchBefore = ["AAAA", "BBBB"].map { five.commands($0) }
        try await five.play(mirror)

        for (index, id) in ["AAAA", "BBBB"].enumerated() {
            XCTAssertEqual(five.commands(id), stitchBefore[index], "\(id) got nothing from the mirror set's start")
            XCTAssertEqual(five.mode(id), .stitched(slot: index, phase: .playing))
        }
        XCTAssertEqual(Set(five.rig.coordinator.activeGroupIDs), [stitch.id, mirror.id])
        for id in ["CCCC", "DDDD", "EEEE"] {
            XCTAssertEqual(five.rig.connection(id).output.source, .group, id)
            XCTAssertGreaterThan(five.rig.transport(id).blobBeginCount, 0, "\(id) got the mirror text")
        }
        await five.rig.coordinator.stop(group: mirror)
        XCTAssertTrue(five.rig.coordinator.isActive(stitch.id))
        XCTAssertEqual(five.stops("AAAA"), 0)
        XCTAssertEqual(five.stops("BBBB"), 0)
    }

    /// Frames to a mirror of five are paced by the quick boards, not the one
    /// slow board, and the slow board still ends on the latest frame.
    func testAFaceToFiveBoardsDoesNotWaitForOneSlowBoard() async throws {
        let five = await FiveBoards()
        five.rig.transport("EEEE").frameReplyDelay = 2.0
        try five.rig.target(Self.ids, mode: .mirror)
        let a = five.rig.connection("AAAA")
        let output = a.arbiter.begin(.video, by: .user, around: a)

        let start = Date()
        var last = PackedFrame()
        for led in 0..<30 {
            last = ledFrame(led)
            try await output.send(last, playback: .idle, reason: "t")
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        for id in ["AAAA", "BBBB", "CCCC", "DDDD"] {
            for _ in 0..<100 where five.rig.frames(id).last != last.bytes { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertEqual(five.rig.frames(id).last, last.bytes, id)
        }
        for _ in 0..<200 where five.rig.frames("EEEE").last != last.bytes { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(five.rig.frames("EEEE").last, last.bytes, "the slow board ends on the latest frame")
        XCTAssertLessThan(five.rig.frames("EEEE").count, 30, "frames the slow board had no time for are skipped")
    }

    // MARK: Combinations

    private func frames(_ five: FiveBoards, _ id: String) -> Int { five.rig.transport(id).receivedFrameBytes.count }

    /// Five singles, no group: each board takes only what was sent to it.
    func testFiveSinglesEachTakeOnlyTheirOwnOutput() async throws {
        let five = await FiveBoards()
        let all = Self.ids
        for (index, id) in all.enumerated() where id != "BBBB" && id != "EEEE" {
            try await five.rig.connection(id).sendManualFrame(ledFrame(index + 1), reason: "test")
        }
        let text = TextViewModel()
        text.text = "Rina"
        await text.send(connection: five.rig.connection("BBBB"))

        XCTAssertEqual(all.map { frames(five, $0) }, [1, 0, 1, 1, 0])
        XCTAssertEqual(five.rig.transport("AAAA").receivedFrameBytes.first, ledFrame(1).bytes)
        XCTAssertEqual(five.rig.transport("CCCC").receivedFrameBytes.first, ledFrame(3).bytes)
        XCTAssertGreaterThan(five.rig.transport("BBBB").blobBeginCount, 0, "the text went to B")
        for id in ["AAAA", "CCCC", "DDDD", "EEEE"] {
            XCTAssertEqual(five.rig.transport(id).blobBeginCount, 0, id)
            XCTAssertEqual(five.stops(id), 0, id)
        }
        XCTAssertEqual(five.mode("AAAA"), .manualFace)
        XCTAssertEqual(five.mode("EEEE"), .idle)
    }

    private func stitchWithSingles(stitch: [String]) async throws {
        let five = await FiveBoards()
        let group = try five.group(stitch)
        let singles = Self.ids.filter { !stitch.contains($0) }
        try await five.play(group)
        let stitchBefore = stitch.map { five.commands($0) }
        let stitchFrames = stitch.map { frames(five, $0) }
        let uploads = Self.ids.map { five.rig.transport($0).blobBeginCount }

        for (index, id) in singles.enumerated() {
            try await five.rig.connection(id).sendManualFrame(ledFrame(index + 10), reason: "test")
        }

        for (index, id) in stitch.enumerated() {
            XCTAssertEqual(five.commands(id), stitchBefore[index], "\(id): nothing sent to a stitch member")
            XCTAssertEqual(frames(five, id), stitchFrames[index], id)
            XCTAssertEqual(five.mode(id), .stitched(slot: index, phase: .playing))
        }
        for id in singles {
            XCTAssertEqual(frames(five, id), 1, "\(id) took its own frame")
            XCTAssertEqual(five.rig.transport(id).blobBeginCount, uploads[Self.ids.firstIndex(of: id)!], id)
            XCTAssertEqual(five.mode(id), .manualFace)
        }
        XCTAssertTrue(five.rig.coordinator.isActive(group.id), "the singles' faces never touched the stitch")
    }

    func testATwoStitchAndThreeSinglesDoNotTouchEachOther() async throws {
        try await stitchWithSingles(stitch: ["AAAA", "BBBB"])
    }

    func testAThreeStitchAndTwoSinglesDoNotTouchEachOther() async throws {
        try await stitchWithSingles(stitch: ["CCCC", "DDDD", "EEEE"])
    }

    /// A five-board stitch: three boards drop and come back in every order. The
    /// two that stayed are never uploaded again; each that came back is, once.
    func testAFiveStitchRejoinsThreeDroppedBoardsInEveryOrder() async throws {
        let dropped = ["AAAA", "CCCC", "EEEE"]
        let orders = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]
        for order in orders {
            let five = await FiveBoards()
            let group = try five.group(Self.ids)
            try await five.play(group)
            let engine = five.rig.coordinator.engine(for: group.id)
            let uploads = Dictionary(uniqueKeysWithValues: Self.ids.map { ($0, five.rig.transport($0).blobBeginCount) })
            for id in dropped { five.rig.drop(id) }
            for index in order {
                await five.rig.bringBack(dropped[index])
                await engine.debugRejoinReconnectedNow()
            }
            for id in Self.ids {
                XCTAssertTrue(engine.isLiveParticipant(.init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id)),
                              "\(id) plays again after the order \(order)")
            }
            for id in ["BBBB", "DDDD"] {
                XCTAssertEqual(five.rig.transport(id).blobBeginCount, uploads[id], "\(id) stayed and is not uploaded again")
                XCTAssertEqual(five.stops(id), 0, id)
            }
            for id in dropped {
                XCTAssertEqual(five.rig.transport(id).blobBeginCount, 1, "\(id) is uploaded once on its new link")
            }
            five.rig.sessions.sessions.forEach { $0.connection.disconnect() }
        }
    }

    /// A board that left the stitch through a face of its own is not pulled back
    /// by a re-anchor; join() brings it back on purpose.
    func testAMemberThatLeftByAFaceIsNotReanchoredAndJoinBringsItBack() async throws {
        let five = await FiveBoards()
        let group = try five.group(Self.ids)
        try await five.play(group)
        let engine = five.rig.coordinator.engine(for: group.id)
        try await five.rig.connection("CCCC").sendManualFrame(ledFrame(7), reason: "test")
        let starts = five.rig.transport("CCCC").sentGroupStartAtUs.count

        await engine.debugReanchorNow()
        await engine.debugRejoinReconnectedNow()
        XCTAssertEqual(five.rig.transport("CCCC").sentGroupStartAtUs.count, starts, "no group_start for a board that left")
        XCTAssertEqual(five.rig.coordinator.joinOffer(boardID: FakeBoardIdentity.uuid("CCCC")), .rejoin)

        await five.rig.coordinator.join(boardID: FakeBoardIdentity.uuid("CCCC"))
        XCTAssertTrue(engine.isLiveParticipant(.init(physicalBoardID: FakeBoardIdentity.uuid("CCCC"), displayName: "CCCC")))
        XCTAssertEqual(five.mode("CCCC"), .stitched(slot: 2, phase: .playing))
    }
}
