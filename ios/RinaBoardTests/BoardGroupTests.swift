import Foundation
import XCTest
import RinaCore
@testable import RinaBoard

// MARK: - Store tests

@MainActor
final class BoardGroupStoreTests: XCTestCase {
    private func freshDefaults() -> (UserDefaults, String) {
        let suiteName = "BoardGroupStoreTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: suiteName)!, suiteName)
    }

    func testPersistenceRoundTrip() {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = BoardGroupStore(defaults: defaults)
        let group = store.create(name: "客厅两块")
        try? store.addMember(groupID: group.id, member: .init(physicalBoardID: "AAAA1111", displayName: "左"))
        try? store.addMember(groupID: group.id, member: .init(physicalBoardID: "BBBB2222", displayName: "右"))
        store.setMode(id: group.id, mode: .mirror)

        let reloaded = BoardGroupStore(defaults: defaults)
        XCTAssertEqual(reloaded.groups.count, 1)
        XCTAssertEqual(reloaded.groups[0].name, "客厅两块")
        XCTAssertEqual(reloaded.groups[0].members.map(\.physicalBoardID), ["AAAA1111", "BBBB2222"])
        XCTAssertEqual(reloaded.groups[0].mode, .mirror)
        XCTAssertEqual(reloaded.groups[0].gapsAfter, [BoardGroup.defaultGap])
        XCTAssertEqual(BoardGroup.defaultGap, 10)
    }

    func testCorruptDataToleratesAndKeepsInMemoryState() {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = BoardGroupStore(defaults: defaults)
        let group = store.create(name: "组一")

        // Simulate another process writing corrupt JSON to the same key.
        defaults.set(Data("not json".utf8), forKey: "com.rinachan.board.groups")

        let reloaded = BoardGroupStore(defaults: defaults)
        // Decode failure must not wipe the in-memory list of the *new*
        // instance either -- it just keeps whatever load() left it with,
        // which for a fresh instance reading corrupt data is empty, not a
        // crash and not silently discarding the previously-valid group's id.
        XCTAssertEqual(reloaded.groups.count, 0)
        XCTAssertEqual(store.groups.first?.id, group.id, "the original in-memory store must be untouched")
    }

    func testReorderBumpsLayoutRevision() {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = BoardGroupStore(defaults: defaults)
        let group = store.create(name: "三块")
        try? store.addMember(groupID: group.id, member: .init(physicalBoardID: "A", displayName: "A"))
        try? store.addMember(groupID: group.id, member: .init(physicalBoardID: "B", displayName: "B"))
        try? store.addMember(groupID: group.id, member: .init(physicalBoardID: "C", displayName: "C"))
        let revisionBefore = store.groups[0].layoutRevision

        store.moveMember(groupID: group.id, from: 2, to: 0)

        XCTAssertEqual(store.groups[0].members.map(\.physicalBoardID), ["C", "A", "B"])
        XCTAssertGreaterThan(store.groups[0].layoutRevision, revisionBefore)
    }

    func testSetModeBumpsLayoutRevision() {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = BoardGroupStore(defaults: defaults)
        let group = store.create(name: "模式组")
        try? store.addMember(groupID: group.id, member: .init(physicalBoardID: "A", displayName: "A"))
        try? store.addMember(groupID: group.id, member: .init(physicalBoardID: "B", displayName: "B"))
        let revisionBefore = store.groups[0].layoutRevision

        store.setMode(id: group.id, mode: .mirror)

        XCTAssertEqual(store.groups[0].mode, .mirror)
        XCTAssertGreaterThan(store.groups[0].layoutRevision, revisionBefore)
    }

    func testMaxMembersAndDuplicateRejected() {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = BoardGroupStore(defaults: defaults)
        let group = store.create(name: "满员")
        for index in 0..<5 {
            try? store.addMember(groupID: group.id, member: .init(physicalBoardID: "ID\(index)", displayName: "板\(index)"))
        }
        XCTAssertThrowsError(try store.addMember(groupID: group.id, member: .init(physicalBoardID: "ID5", displayName: "多余"))) { error in
            XCTAssertEqual(error as? BoardGroupStore.GroupError, .tooManyMembers)
        }
        // Re-fetch a fresh group value (the 6th add above must not have mutated it).
        store.remove(id: group.id)
        let second = store.create(name: "重复")
        try? store.addMember(groupID: second.id, member: .init(physicalBoardID: "DUP", displayName: "甲"))
        XCTAssertThrowsError(try store.addMember(groupID: second.id, member: .init(physicalBoardID: "DUP", displayName: "乙"))) { error in
            XCTAssertEqual(error as? BoardGroupStore.GroupError, .duplicateMember)
        }
    }

    /// The single re-key step: a member saved with a pre-UUID id takes the
    /// board's UUID in every group, and other members are untouched.
    func testRekeyMembersReplacesTheOldIdInEveryGroup() {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = BoardGroupStore(defaults: defaults)
        let groupA = store.create(name: "组甲")
        let groupB = store.create(name: "组乙")
        let uuid = "5C56F1C7-F2FA-52E4-B174-EEAE7FAF4069"
        try? store.addMember(groupID: groupA.id, member: .init(physicalBoardID: "80B54EF74801", displayName: "A"))
        try? store.addMember(groupID: groupB.id, member: .init(physicalBoardID: "80B54EF74801", displayName: "A"))
        try? store.addMember(groupID: groupB.id, member: .init(physicalBoardID: "80B54EF48E09", displayName: "B"))
        let revisions = store.groups.map(\.layoutRevision)

        store.rekeyMembers(from: "80B54EF74801", to: uuid)

        XCTAssertEqual(store.groups[0].members.map(\.physicalBoardID), [uuid])
        XCTAssertEqual(store.groups[1].members.map(\.physicalBoardID), [uuid, "80B54EF48E09"])
        XCTAssertEqual(store.groups.map(\.layoutRevision), revisions)
        XCTAssertEqual(BoardGroupStore(defaults: defaults).groups, store.groups, "persisted")
    }

    /// A group that already holds the board under its UUID (added again after
    /// a BLE connect) drops the old-id member instead of holding the UUID twice.
    func testRekeyMembersDropsTheOldMemberWhenTheGroupAlreadyHasTheUUID() {
        let (defaults, suite) = freshDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = BoardGroupStore(defaults: defaults)
        let group = store.create(name: "组")
        let uuid = "5C56F1C7-F2FA-52E4-B174-EEAE7FAF4069"
        try? store.addMember(groupID: group.id, member: .init(physicalBoardID: "80B54EF74801", displayName: "A"))
        try? store.addMember(groupID: group.id, member: .init(physicalBoardID: "80B54EF48E09", displayName: "B"))
        try? store.addMember(groupID: group.id, member: .init(physicalBoardID: uuid, displayName: "A"))
        let revision = store.groups[0].layoutRevision

        store.rekeyMembers(from: "80B54EF74801", to: uuid)

        XCTAssertEqual(store.groups[0].members.map(\.physicalBoardID), ["80B54EF48E09", uuid])
        XCTAssertEqual(store.groups[0].gapsAfter.count, 1)
        XCTAssertEqual(store.groups[0].layoutRevision, revision + 1)
        XCTAssertEqual(BoardGroupStore(defaults: defaults).groups, store.groups, "persisted")
    }
}

// MARK: - Coordinator tests

@MainActor
final class BoardGroupCoordinatorTests: XCTestCase {
    /// A `Sendable` monotonically increasing counter used as the coordinator's
    /// injected `nowUs` clock, so a scripted clock-sample exchange is fully
    /// reproducible byte-for-byte instead of depending on wall-clock timing.
    private final class Counter: @unchecked Sendable {
        private var value: Int64
        init(_ start: Int64 = 0) { value = start }
        func next() -> Int64 {
            defer { value += 1 }
            return value
        }
        /// Reads the current value without advancing it -- used to snapshot
        /// "now" as a lower bound before an operation that will itself call
        /// `next()` many more times.
        func peek() -> Int64 { value }
        func advance(by microseconds: Int64) { value += microseconds }
    }

    private func connectedSession(
        sessions: BoardSessionStore, identity: String, transport: GroupFakeTransport
    ) async -> BoardSession {
        // Deliberately a BLE-UUID-like session key, distinct from `identity`
        // (the firmware `boardIdentity`/`physicalBoardID` a group member is
        // keyed by): a regression that resolves group members by
        // `BoardSession.boardID` instead of `BoardConnection.boardIdentity`
        // must fail tests that use this helper, not pass by both happening
        // to be the same string (F1).
        let sessionKey = "ble:\(UUID().uuidString)"
        let session = sessions.session(for: sessionKey, name: identity)
        transport.boardUUID = FakeBoardIdentity.uuid(identity)
        _ = await session.connection.connect(using: transport)
        return session
    }

    /// Polls `condition` instead of a fixed sleep, so a test only waits as
    /// long as the async work it's racing actually takes.
    private func waitUntil(timeout: TimeInterval = 2, _ condition: @escaping () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func testAutomaticAdoptionDuringFontPreparationDoesNotCancelExplicitPlay() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let font = try BoardGroupCoordinator.loadDefaultFont()
        var fontGate: CheckedContinuation<ArkPixelFont, Error>?
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions, loadFont: {
            try await withCheckedThrowingContinuation { fontGate = $0 }
        })
        let a = GroupFakeTransport()
        let b = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: a)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: b)
        let created = store.create(name: "Reentrant adoption")
        try store.addMember(groupID: created.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: created.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        let group = store.groups[0]
        let play = Task { try await coordinator.play(group: group, text: "A", fps: 10, loop: true) }
        await waitUntil { fontGate != nil }
        XCTAssertNotNil(fontGate)
        XCTAssertTrue(coordinator.isStarting)

        // The Text view can request adoption while a new explicit start is
        // preparing, because member status still describes the old scroll.
        let adopted = await coordinator.adoptRunningScrollIfNeeded(group: group, loop: true)
        XCTAssertFalse(adopted)
        XCTAssertTrue(coordinator.isStarting)
        XCTAssertEqual(coordinator.startingGroupID, group.id)
        fontGate?.resume(returning: font)
        do {
            try await play.value
        } catch {
            XCTFail("Automatic adoption must not cancel explicit playback: \(error)")
        }

        XCTAssertTrue(coordinator.isPlaying)
        XCTAssertFalse(coordinator.isStarting)
        XCTAssertNil(coordinator.startingGroupID)
        XCTAssertEqual(a.sentGroupStartAtUs.count, 1)
        XCTAssertEqual(b.sentGroupStartAtUs.count, 1)
        await coordinator.stop(group: group)
    }

    func testStopDuringFontPreparationPreventsLatePlay() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        var fontGate: CheckedContinuation<ArkPixelFont, Error>?
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions, loadFont: {
            try await withCheckedThrowingContinuation { fontGate = $0 }
        })
        let a = GroupFakeTransport()
        let b = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: a)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: b)
        let created = store.create(name: "Preparation")
        try store.addMember(groupID: created.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: created.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        let group = store.groups[0]
        let play = Task { try await coordinator.play(group: group, text: "A", fps: 10, loop: true) }
        await waitUntil { fontGate != nil }
        XCTAssertNotNil(fontGate)
        XCTAssertTrue(coordinator.isStarting)
        await coordinator.stop(group: group)
        XCTAssertFalse(coordinator.isStarting)
        XCTAssertNil(coordinator.startingGroupID)
        fontGate?.resume(returning: try BoardGroupCoordinator.loadDefaultFont())
        do {
            try await play.value
            XCTFail("Stopped preparation must not commit")
        } catch BoardGroupCoordinator.GroupPlayError.aborted { }
        XCTAssertEqual(a.blobBeginCount, 0)
        XCTAssertEqual(b.blobBeginCount, 0)
        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertFalse(coordinator.isStarting)
    }

    func testStopDuringClockSamplingClearsStartingState() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let a = GroupFakeTransport()
        let b = GroupFakeTransport()
        a.clockSampleReplyDelay = 0.1
        b.clockSampleReplyDelay = 0.1
        _ = await connectedSession(sessions: sessions, identity: "A", transport: a)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: b)
        let created = store.create(name: "Starting")
        try store.addMember(groupID: created.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: created.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        let group = store.groups[0]
        let play = Task { try? await coordinator.play(group: group, text: "A", fps: 10, loop: true) }
        await waitUntil { a.blobBeginCount > 0 && b.blobBeginCount > 0 }
        XCTAssertTrue(coordinator.isStarting)
        await coordinator.stop(group: group)
        XCTAssertFalse(coordinator.isStarting)
        XCTAssertNil(coordinator.startingGroupID)
        await play.value
        XCTAssertFalse(coordinator.isStarting)
        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertTrue(a.sentGroupStartAtUs.isEmpty)
        XCTAssertTrue(b.sentGroupStartAtUs.isEmpty)
    }

    /// B2: a board that left the stitch joins again at the current position.
    /// Only that board is uploaded to and started; the others are not touched.
    func testJoinAddsOneBoardAtTheCurrentPositionWithoutTouchingTheOthers() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let a = GroupFakeTransport(), b = GroupFakeTransport(), c = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: a)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: b)
        let sessionC = await connectedSession(sessions: sessions, identity: "C", transport: c)
        let created = store.create(name: "Join")
        for id in ["A", "B", "C"] {
            try store.addMember(groupID: created.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
        }
        let group = store.groups[0]
        try await coordinator.play(group: group, text: "Rina", fps: 10, loop: true)
        XCTAssertFalse(coordinator.canJoin(member: group.members[2], group: group), "C is in the stitch")

        // C leaves by showing a face; A and B keep playing.
        _ = sessionC.connection.arbiter.request(.manual, on: sessionC.connection, by: .user)
        XCTAssertTrue(coordinator.canJoin(member: group.members[2], group: group))
        let blobsA = a.blobBeginCount, blobsB = b.blobBeginCount, blobsC = c.blobBeginCount
        let startsA = a.sentGroupStartAtUs.count, startsB = b.sentGroupStartAtUs.count
        let startsC = c.sentGroupStartAtUs.count
        let stopsBefore = (a.stopScrollRestoreAuto.count, b.stopScrollRestoreAuto.count)

        await coordinator.join(member: group.members[2], group: group)

        XCTAssertEqual(c.blobBeginCount, blobsC + 1, "the joiner gets the bitmap")
        XCTAssertEqual(c.sentGroupStartAtUs.count, startsC + 1, "and one group_start")
        XCTAssertEqual(a.blobBeginCount, blobsA)
        XCTAssertEqual(b.blobBeginCount, blobsB)
        XCTAssertEqual(a.sentGroupStartAtUs.count, startsA, "A is not re-anchored by a join")
        XCTAssertEqual(b.sentGroupStartAtUs.count, startsB)
        XCTAssertEqual((a.stopScrollRestoreAuto.count, b.stopScrollRestoreAuto.count).0, stopsBefore.0)
        XCTAssertEqual(sessionC.connection.output.source, .group)
        XCTAssertEqual(coordinator.status(for: group.members[2]), .playing)
        let frame = try XCTUnwrap(coordinator.currentFrame())
        XCTAssertLessThanOrEqual(abs((c.sentGroupStartFrames.last ?? -99) - frame), 1,
                                 "the joiner starts on the frame the others show now")
        XCTAssertFalse(coordinator.canJoin(member: group.members[2], group: group))
        XCTAssertTrue(coordinator.isPlaying)
    }

    /// B8: a page that looks at one stitch member finds the stitch it plays in.
    func testEngagedGroupContainingABoardIsTheStitchItPlaysIn() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let a = GroupFakeTransport(), b = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: a)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: b)
        let created = store.create(name: "Engaged")
        for id in ["A", "B"] {
            try store.addMember(groupID: created.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
        }
        let group = store.groups[0]
        XCTAssertNil(coordinator.engagedGroup(containing: FakeBoardIdentity.uuid("A")), "nothing plays yet")
        try await coordinator.play(group: group, text: "Rina", fps: 10, loop: true)
        XCTAssertEqual(coordinator.engagedGroup(containing: FakeBoardIdentity.uuid("A"))?.id, group.id)
        XCTAssertEqual(coordinator.engagedGroup(containing: FakeBoardIdentity.uuid("B"))?.id, group.id)
        XCTAssertNil(coordinator.engagedGroup(containing: FakeBoardIdentity.uuid("Z")))
        await coordinator.stop(group: group)
        XCTAssertNil(coordinator.engagedGroup(containing: FakeBoardIdentity.uuid("A")))
    }

    /// B8: the page that views one board finds the stitch only while that
    /// board still plays in it; a member that left, or a mirror member, is not
    /// part of a stitched playback.
    func testEngagedGroupIgnoresAMemberThatLeftAndMirrorGroups() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let a = GroupFakeTransport(), b = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: a)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: b)
        let created = store.create(name: "Left")
        for id in ["A", "B"] {
            try store.addMember(groupID: created.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
        }
        let group = store.groups[0]
        try await coordinator.play(group: group, text: "Rina", fps: 10, loop: true)
        XCTAssertNotNil(coordinator.engagedGroup(containing: FakeBoardIdentity.uuid("A")))
        _ = sessionA.connection.arbiter.request(.text, on: sessionA.connection, by: .user)
        XCTAssertNil(coordinator.engagedGroup(containing: FakeBoardIdentity.uuid("A")), "A left by its own output")
        XCTAssertNotNil(coordinator.engagedGroup(containing: FakeBoardIdentity.uuid("B")))
        await coordinator.stop(group: group)

        store.setMode(id: created.id, mode: .mirror)
        try await coordinator.play(group: store.groups[0], text: "Rina", fps: 10, loop: true)
        XCTAssertNil(coordinator.engagedGroup(containing: FakeBoardIdentity.uuid("B")), "a mirror group is not a stitched playback")
    }

    /// B2/B4: a board running a timeline another device started is not joined
    /// with one tap.
    func testCannotJoinABoardThatRunsAnotherDevicesTimeline() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let a = GroupFakeTransport(), b = GroupFakeTransport(), c = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: a)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: b)
        let sessionC = await connectedSession(sessions: sessions, identity: "C", transport: c)
        let created = store.create(name: "Observed")
        for id in ["A", "B", "C"] {
            try store.addMember(groupID: created.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
        }
        let group = store.groups[0]
        try await coordinator.play(group: group, text: "Rina", fps: 10, loop: true)
        _ = sessionC.connection.arbiter.request(.manual, on: sessionC.connection, by: .user)
        XCTAssertTrue(coordinator.canJoin(member: group.members[2], group: group))
        c.statusRenderer = ["firmwareScrollActive": true, "groupTimed": true, "scrollTimelineId": "OTHER"]
        _ = try await sessionC.connection.getStatus()
        // Still joinable, but not by one tap: the row asks (D-j).
        XCTAssertTrue(coordinator.canJoin(member: group.members[2], group: group))
        XCTAssertTrue(coordinator.joinTakesOverAnotherDevice(boardID: FakeBoardIdentity.uuid("C")))
        // Paused, the firmware has dropped the group timing: still another's.
        c.statusRenderer = ["firmwareScrollActive": false, "firmwareScrollPaused": true, "groupTimed": false,
                            "scrollTimelineId": "OTHER"]
        _ = try await sessionC.connection.getStatus()
        XCTAssertTrue(coordinator.joinTakesOverAnotherDevice(boardID: FakeBoardIdentity.uuid("C")))
        // The timeline this app plays is its own, however the board's lease moved.
        c.statusRenderer = ["firmwareScrollActive": true, "groupTimed": true,
                            "scrollTimelineId": coordinator.debugTimelineId ?? ""]
        _ = try await sessionC.connection.getStatus()
        XCTAssertTrue(coordinator.canJoin(member: group.members[2], group: group))
        XCTAssertFalse(coordinator.joinTakesOverAnotherDevice(boardID: FakeBoardIdentity.uuid("C")))
    }

    /// B8: Stop sends every stop_scroll before it waits for any board's status
    /// read, so a slow board does not hold the rest back.
    func testStopDoesNotWaitForOneBoardsStatusBeforeStoppingTheNext() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let transports = (0..<3).map { _ in GroupFakeTransport() }
        for (i, t) in transports.enumerated() { _ = await connectedSession(sessions: sessions, identity: "S\(i)", transport: t) }
        let created = store.create(name: "Slow")
        for i in 0..<3 {
            try store.addMember(groupID: created.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("S\(i)"), displayName: "S\(i)"))
        }
        let group = store.groups[0]
        try await coordinator.play(group: group, text: "Rina", fps: 10, loop: true)
        for t in transports { t.statusReplyDelay = 0.4 }
        let started = ContinuousClock.now
        await coordinator.stop(group: group)
        let elapsed = ContinuousClock.now - started
        XCTAssertLessThan(elapsed, .milliseconds(900), "three status reads of 0.4 s ran one after another")
        XCTAssertTrue(transports.allSatisfy { $0.receivedStopScroll })
    }

    /// B8: right after Stop the boards' cached status still said "scrolling",
    /// so the page showed "taking over the previous scroll". Stop reads the
    /// status once, so no such notice follows.
    func testStopLeavesNoOrphanedScrollNoticeFromStaleStatus() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let a = GroupFakeTransport(), b = GroupFakeTransport()
        for t in [a, b] { t.statusRenderer = ["firmwareScrollActive": true, "scrollFrameCount": 40] }
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: a)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: b)
        let created = store.create(name: "Stale")
        for id in ["A", "B"] {
            try store.addMember(groupID: created.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
        }
        await waitUntil {
            sessionA.connection.status?.renderer?.firmwareScrollActive == true
                && sessionB.connection.status?.renderer?.firmwareScrollActive == true
        }
        XCTAssertTrue(coordinator.hasOrphanedScroll(group: store.groups[0]))
        await coordinator.stop(group: store.groups[0])
        XCTAssertFalse(coordinator.hasOrphanedScroll(group: store.groups[0]),
                       "the stop already read the boards' new status")
    }

    /// B3: a stitch ends and the boards that were in firmware auto before it
    /// go back to auto; a manual board is left as it was.
    func testStopAsksFirmwareToRestoreAutoOnlyForBoardsThatWereInAuto() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let a = GroupFakeTransport()
        let b = GroupFakeTransport()
        a.statusRenderer = ["mode": "auto"]
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: a)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: b)
        await waitUntil { sessionA.connection.status?.renderer?.mode == "auto" }
        let created = store.create(name: "Auto resume")
        for id in ["A", "B"] {
            try store.addMember(groupID: created.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
        }
        let group = store.groups[0]
        try await coordinator.play(group: group, text: "A", fps: 10, loop: true)
        await coordinator.stop(group: group)
        XCTAssertEqual(a.stopScrollRestoreAuto, [true], "a board that was in auto resumes auto when the stitch ends")
        XCTAssertEqual(b.stopScrollRestoreAuto, [nil], "a manual board stays manual: the field is left out")
    }

    /// B3: leaving by an explicit face send is not a stitch end; no stop, no auto.
    func testLeavingByAFaceSendSendsNoStopAndNoAutoRequest() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let a = GroupFakeTransport()
        let b = GroupFakeTransport()
        a.statusRenderer = ["mode": "auto"]
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: a)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: b)
        let created = store.create(name: "Face leaves")
        for id in ["A", "B"] {
            try store.addMember(groupID: created.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
        }
        let group = store.groups[0]
        try await coordinator.play(group: group, text: "A", fps: 10, loop: true)
        await waitUntil { sessionA.connection.status?.renderer?.mode == "auto" }
        _ = sessionA.connection.arbiter.request(.manual, on: sessionA.connection, by: .user)
        await coordinator.stop(group: group)
        XCTAssertTrue(a.stopScrollRestoreAuto.isEmpty, "a board that left by a face send must not be stopped or put back in auto")
        XCTAssertEqual(b.stopScrollRestoreAuto, [nil])
    }

    func testStopPreservesOfflineAndRejectedMemberOutcomes() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let a = GroupFakeTransport()
        let b = GroupFakeTransport()
        let c = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: a)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: b)
        let offlineSession = await connectedSession(sessions: sessions, identity: "C", transport: c)
        let created = store.create(name: "Stop outcomes")
        for id in ["A", "B", "C"] {
            try store.addMember(groupID: created.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
        }
        let group = store.groups[0]
        try await coordinator.play(group: group, text: "A", fps: 10, loop: true)
        b.rejectStopScroll = true
        offlineSession.connection.disconnect()
        await coordinator.stop(group: group)
        XCTAssertTrue(a.receivedStopScroll)
        XCTAssertTrue(b.receivedStopScroll)
        XCTAssertFalse(c.receivedStopScroll)
        XCTAssertEqual(coordinator.status(for: group.members[2]), .offline)
        if case .error = coordinator.status(for: group.members[1]) { } else {
            XCTFail("Rejected stop must remain a visible member failure")
        }
        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertFalse(coordinator.isStarting)
    }

    func testUnsupportedMemberBlocksPlay() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        transportB.caps = ["identify", "clock_sample"] // missing scroll_view/group_start
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "测试组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        do {
            try await coordinator.play(group: store.groups[0], text: "你好", fps: 10, loop: true)
            XCTFail("Expected unsupportedMembers to block play")
        } catch BoardGroupCoordinator.GroupPlayError.unsupportedMembers(let names) {
            XCTAssertEqual(names, ["B"])
        }
        XCTAssertFalse(coordinator.isPlaying)
    }

    func testAtUsMatchesAcrossBoardsWithIdenticalClocks() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let counter = Counter()
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions, nowUs: { counter.next() })

        let transportA = GroupFakeTransport()
        transportA.bootId = "boot0001"
        transportA.clockRxUs = 100_000
        transportA.clockTxUs = 100_200
        let transportB = GroupFakeTransport()
        transportB.bootId = "boot0002"
        transportB.clockRxUs = 100_000
        transportB.clockTxUs = 100_200
        _ = await connectedSession(sessions: sessions, identity: "ONLINE1", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "ONLINE2", transport: transportB)

        let group = store.create(name: "两块在线")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("ONLINE1"), displayName: "左"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("ONLINE2"), displayName: "右"))
        try store.setGap(groupID: group.id, afterSlot: 0, columns: 3)

        try await coordinator.play(group: store.groups[0], text: "A", fps: 10, loop: true)

        XCTAssertEqual(transportA.lastBlobBeginMeta?["virtualWidth"] as? Int, MatrixGeometry.cols * 2 + 3)
        XCTAssertTrue(coordinator.isPlaying)
        // Both boards saw the same (rx, tx) clock exchange shape, so their
        // computed `atUs` (phone anchor mapped through each board's own
        // offset) must be close -- not necessarily bit-identical, since the
        // two boards' 8-sample clock loops run concurrently and interleave
        // draws from the shared `nowUs` counter, giving each board slightly
        // different (m1, m4) phone-side timestamps for its best sample.
        XCTAssertEqual(transportA.sentGroupStartAtUs.count, 1)
        XCTAssertEqual(transportB.sentGroupStartAtUs.count, 1)
        let atUsA = try XCTUnwrap(transportA.sentGroupStartAtUs.last)
        let atUsB = try XCTUnwrap(transportB.sentGroupStartAtUs.last)
        XCTAssertLessThan(abs(atUsA - atUsB), 1_000, "atUs should agree within microseconds of interleave noise")
    }

    func testOfflineMemberBlocksPlay() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)

        let group = store.create(name: "含离线组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        do {
            try await coordinator.play(group: store.groups[0], text: "你好", fps: 10, loop: true)
            XCTFail("Expected offlineMembers to block play")
        } catch BoardGroupCoordinator.GroupPlayError.offlineMembers(let names) {
            XCTAssertEqual(names, ["B"])
        }
        XCTAssertFalse(coordinator.isPlaying)
    }

    func testAbortsWhenMemberGenerationChangesMidPlay() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        transportA.clockSampleReplyDelay = 0.3 // slow board, keeps its clock loop running
        let transportB = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "SLOW", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "FAST", transport: transportB)
        _ = sessionA

        let group = store.create(name: "掉线组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("SLOW"), displayName: "慢"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("FAST"), displayName: "快"))

        let playTask = Task { try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true) }
        // Give the fast board time to finish its whole clock-sample loop
        // while the slow board is still working through its 8 delayed
        // samples, then change the fast board's connection generation.
        try await Task.sleep(nanoseconds: 100_000_000)
        sessionB.connection.disconnect()

        do {
            try await playTask.value
            XCTFail("Expected play() to abort when a member's generation changed mid-flight")
        } catch BoardGroupCoordinator.GroupPlayError.aborted {
        }
        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertNil(coordinator.activeGroupID)
        // The disconnect happened during clock sampling, before the
        // group_start phase is ever reached -- neither board should have
        // received one.
        XCTAssertTrue(transportA.sentGroupStartAtUs.isEmpty, "no group_start reached the still-connected board")
        XCTAssertTrue(transportB.sentGroupStartAtUs.isEmpty, "no group_start reached the aborted board")
    }

    /// M15: B's link dropped (it still holds its half and rejoins), then
    /// A is taken by a face. The scroll is not over: B is not taken, so it
    /// is not "every board taken".
    func testTakingTheLastConnectedMemberDoesNotEndTheScrollWhileAnotherOnlyDropped() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        let group = store.create(name: "掉线后被占用")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)
        XCTAssertTrue(coordinator.isPlaying)

        sessionB.connection.disconnect()
        await waitUntil { sessionB.connection.connectionState != .connected }
        XCTAssertTrue(coordinator.isPlaying, "a member dropping leaves the rest playing")

        // A face is sent to A, which takes A's lease.
        sessionA.connection.arbiter.request(.manual, on: sessionA.connection, by: .user)
        await waitUntil { sessionA.connection.output.source == .manual }

        XCTAssertTrue(coordinator.isPlaying, "B only dropped: it was not taken, so the stitch is not over")
        await coordinator.stop(group: store.groups[0])
    }

    /// With every member taken the scroll is over, as before.
    func testTakingEveryConnectedMemberEndsTheScroll() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: GroupFakeTransport())
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: GroupFakeTransport())
        let group = store.create(name: "全部被占用")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)

        sessionA.connection.arbiter.request(.manual, on: sessionA.connection, by: .user)
        sessionB.connection.arbiter.request(.manual, on: sessionB.connection, by: .user)
        await waitUntil { !coordinator.isPlaying }

        XCTAssertFalse(coordinator.isPlaying)
    }

    func testStopDuringPlaySendsNoFurtherGroupStart() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "停止组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)
        XCTAssertTrue(coordinator.isPlaying)
        XCTAssertEqual(transportA.sentGroupStartAtUs.count, 1)

        await coordinator.stop(group: store.groups[0])

        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertNil(coordinator.activeGroupID)
        XCTAssertTrue(transportA.receivedStopScroll)
        XCTAssertTrue(transportB.receivedStopScroll)
        // stop() releases the lease, so the board falls back to plain
        // "connected" rather than staying stuck reporting group ownership.
        XCTAssertEqual(coordinator.status(for: store.groups[0].members[0]), .connected)
        XCTAssertNotEqual(sessionA.connection.output.source, .group)

        // No re-anchor pass can have run (the loop was cancelled), so no
        // further group_start should ever arrive.
        XCTAssertEqual(transportA.sentGroupStartAtUs.count, 1)
        XCTAssertEqual(transportB.sentGroupStartAtUs.count, 1)
    }

    func testPartialGroupStartFailureStopsTheSuccessfulBoard() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        transportB.cmdReplyDelay["group_start"] = 0.3 // gives the test a window to disconnect B mid-command
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "部分失败组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        let playTask = Task { try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true) }
        // Wait until both boards have uploaded (the group_start phase is
        // reached), then disconnect B while its delayed group_start reply is
        // still pending so that command throws.
        await waitUntil { transportA.lastBlobBeginMeta != nil && transportB.lastBlobBeginMeta != nil }
        try await Task.sleep(nanoseconds: 50_000_000)
        sessionB.connection.disconnect()

        do {
            try await playTask.value
            XCTFail("Expected the partial group_start failure to abort play()")
        } catch {
            // B's disconnect surfaces as either "no transport" (if the
            // disconnect lands before B's own `group_start` send) or a
            // generation-mismatch cancellation (if it lands after) --
            // assert one of those two specific shapes rather than
            // swallowing every error.
            let isExpectedShape: Bool
            if case RinaTransportError.notConnected = error {
                isExpectedShape = true
            } else if error is CancellationError {
                isExpectedShape = true
            } else {
                isExpectedShape = false
            }
            XCTAssertTrue(isExpectedShape, "unexpected error: \(error)")
        }
        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertNil(coordinator.activeGroupID)
        // A did start, so the abort must have sent it a best-effort
        // stop_scroll and released its lease.
        XCTAssertTrue(transportA.receivedStopScroll)
        XCTAssertNotEqual(sessionA.connection.output.source, .group)
    }

    func testReanchorAfterSingleBoardTakeoverSkipsThatMember() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "抢占组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)
        XCTAssertEqual(transportA.sentGroupStartAtUs.count, 1)

        // Some other single-board feature takes A's output lease away from
        // the group.
        sessionA.connection.output.begin(.text)

        await coordinator.debugReanchorNow()

        // A must not have been sent a new group_start (re-anchor never
        // steals a board back), and its lease must still belong to .text.
        XCTAssertEqual(transportA.sentGroupStartAtUs.count, 1)
        XCTAssertEqual(sessionA.connection.output.source, .text)
        // B is still a legitimate participant and gets re-anchored.
        XCTAssertGreaterThan(transportB.sentGroupStartAtUs.count, 1)
    }

    func testReanchorNeverSendsGroupStartToANonMember() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "旁观组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)

        // A board connects that isn't part of this group at all.
        let strayTransport = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "STRAY", transport: strayTransport)

        await coordinator.debugReanchorNow()

        XCTAssertTrue(strayTransport.sentGroupStartAtUs.isEmpty)
    }

    func testSelectDoesNotInvalidateGroupOwnedSession() async throws {
        let sessions = BoardSessionStore()

        let transportA = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "OWNED", transport: transportA)
        let other = sessions.session(for: "OTHER", name: "other")
        _ = await other.connection.connect(using: GroupFakeTransport())
        sessions.select(sessionA)

        let token = sessionA.connection.output.claim(.group)

        sessions.select(other)

        XCTAssertTrue(sessionA.connection.output.isCurrent(token), "group lease must survive a tab switch")
    }

    /// B3: an upload failure on one member must abort the whole attempt and
    /// release every board it touched — not just the board that failed.
    func testUploadFailureOnOneBoardAbortsBothWithNoGroupStart() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        transportB.failBlobBegin = true
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "上传失败组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        do {
            try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)
            XCTFail("Expected B's upload failure to abort play()")
        } catch {
            // The undecodable BLOB_BEGIN reply surfaces as a decoding error,
            // not one of BoardGroupCoordinator's own cases -- any throw is
            // the point here.
        }
        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertNil(coordinator.activeGroupID)
        XCTAssertNil(sessionA.connection.output.source, "A's successful upload must still be released on B's failure")
        XCTAssertNil(sessionB.connection.output.source)
        XCTAssertTrue(transportA.sentGroupStartAtUs.isEmpty, "the failure happened during upload, before group_start")
        XCTAssertTrue(transportB.sentGroupStartAtUs.isEmpty)
    }

    /// B4: a second `play()` must invalidate the first run's re-anchor state
    /// so it can never send a stale `group_start` once the second run has
    /// begun. `debugReanchorNow` is fixed to use the revision/epoch frozen
    /// at play() time (B4), so this exercises the guard the fix depends on.
    func testSecondPlaySupersedesFirstRunsReanchor() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "二次播放组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "第一次", fps: 10, loop: true)
        XCTAssertEqual(transportA.sentGroupStartAtUs.count, 1)
        let firstGroupID = try XCTUnwrap(coordinator.activeGroupID)
        let firstRevision = store.groups[0].layoutRevision
        let firstEpoch = coordinator.debugPlayEpoch

        try await coordinator.play(group: store.groups[0], text: "第二次", fps: 10, loop: true)
        XCTAssertEqual(transportA.sentGroupStartAtUs.count, 2, "the second play's own group_start")

        // A re-anchor pass using the *first* run's now-stale (groupID,
        // revision, epoch) must be a no-op: play() bumped playEpoch, so
        // reanchor()'s epoch guard rejects it outright.
        await coordinator.debugReanchor(groupID: firstGroupID, revision: firstRevision, epoch: firstEpoch)

        XCTAssertEqual(transportA.sentGroupStartAtUs.count, 2, "no group_start from the superseded first run")
        XCTAssertEqual(transportB.sentGroupStartAtUs.count, 2, "no group_start from the superseded first run")
    }

    /// N1: only a member dropped for a generation/bootId change is
    /// auto-rejoined — the rejoin re-uploads and sends exactly one
    /// group_start, to that board only, mapped to the same phone anchor the
    /// original play() established.
    func testGenerationChangeTriggersRejoinOfThatBoardOnly() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "重连组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)
        XCTAssertEqual(transportA.sentGroupStartAtUs.count, 1)
        XCTAssertNotNil(transportB.lastBlobBeginMeta, "B's original upload happened on the pre-reconnect transport")

        // B reconnects with a new transport/connection generation. Its
        // output ownership was never taken by anything else, so this is the
        // generation-changed rejoin path (N1), not the ownership-eviction
        // path -- `evictedByOwnership` must stay empty for it.
        let newTransportB = GroupFakeTransport()
        newTransportB.boardUUID = FakeBoardIdentity.uuid("B") // matches connectedSession's own setup, so boardIdentity re-resolves to "B"
        _ = await sessionB.connection.connect(using: newTransportB)

        await coordinator.debugReanchorNow()

        XCTAssertEqual(newTransportB.sentGroupStartAtUs.count, 1,
                       "the reconnected board is rejoined with exactly one group_start")
        XCTAssertNotNil(newTransportB.lastBlobBeginMeta, "rejoin re-uploads the bitmap to the reconnected board")
        // A stayed a live participant throughout and is unaffected by B's
        // reconnect.
        XCTAssertEqual(sessionA.connection.output.source, .group)
    }

    /// stop() only ever acts on a board it currently owns (H6/M3): a member
    /// some other single-board action already took over must be left
    /// completely alone.
    func testStopLeavesNonGroupOwnedMemberUntouched() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "旁路组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)

        // Something else takes over B's output before stop() runs.
        sessionB.connection.output.begin(.text)
        let tokenBeforeStop = sessionB.connection.output.session

        await coordinator.stop(group: store.groups[0])

        XCTAssertTrue(transportA.receivedStopScroll)
        XCTAssertFalse(transportB.receivedStopScroll, "stop() must never touch a board it no longer owns")
        XCTAssertEqual(sessionB.connection.output.source, .text)
        XCTAssertEqual(sessionB.connection.output.session, tokenBeforeStop, "B's lease token must be untouched by stop()")
    }

    func testRequestReliableNotDroppedUnderBurst() async throws {
        let transport = GroupFakeTransport()
        transport.holdCommands = ["set_color"]
        let connection = BoardConnection()
        _ = await connection.connect(using: transport)

        // Occupy the depth-4 drop-oldest command pump with one slow command.
        let occupier = Task { try await connection.command(.setColor(hex: "#ffffff")) }
        await waitUntilTrue { transport.heldCommands["set_color"]?.isEmpty == false }

        var results: [Task<CommandReply, Error>] = []
        for _ in 0..<10 {
            results.append(Task { try await connection.requestReliable(.clockSample) })
        }
        for result in results {
            let reply = try await result.value
            XCTAssertEqual(reply.ok, true)
        }
        transport.releaseCommandReplies("set_color")
        _ = try await occupier.value
    }

    // MARK: - updatePlayback

    func testUpdatePlaybackSendsOneGroupStartPerParticipantWithNewIntervalAndFrame() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let counter = Counter()
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions, nowUs: { counter.next() })

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "更新播放")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "AB", fps: 10, loop: true)
        XCTAssertEqual(transportA.sentGroupStartAtUs.count, 1)
        XCTAssertEqual(transportB.sentGroupStartAtUs.count, 1)

        await coordinator.updatePlayback(group: store.groups[0], fps: 20, loop: nil)

        // One additional `group_start` per participant, at the new interval.
        XCTAssertEqual(transportA.sentGroupStartAtUs.count, 2)
        XCTAssertEqual(transportB.sentGroupStartAtUs.count, 2)
        let expectedIntervalMs = ScrollRasterizer.intervalMs(forFps: 20)
        XCTAssertEqual(transportA.sentGroupStartIntervalMs.last, expectedIntervalMs)
        XCTAssertEqual(transportB.sentGroupStartIntervalMs.last, expectedIntervalMs)
        XCTAssertTrue(coordinator.isPlaying)
    }

    func testUpdatePlaybackDoesNothingWhenNotPlaying() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        let group = store.create(name: "未播放")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        await coordinator.updatePlayback(group: store.groups[0], fps: 20, loop: true)

        XCTAssertTrue(transportA.sentGroupStartAtUs.isEmpty)
        XCTAssertFalse(coordinator.isPlaying)
    }

    // MARK: - Pause / resume / step

    /// Long enough that the group bitmap spans several frames at the
    /// stitched two-board virtual width, so step/resume assertions on
    /// `pausedFrame` aren't trivially always 0.
    private static let longScrollText = String(repeating: "你好世界，这是分步测试文字。", count: 3)

    func testPauseHoldsEveryParticipantOnOneFrameWithASingleSeekAndStopsReanchor() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "暂停组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 10, loop: true)
        XCTAssertTrue(coordinator.isPlaying)

        await coordinator.pause(group: store.groups[0])

        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertTrue(coordinator.isPaused)
        XCTAssertEqual(transportA.receivedPauseScrollCount, 0, "the hold seek pauses by itself")
        XCTAssertEqual(transportB.receivedPauseScrollCount, 0)
        XCTAssertEqual(transportA.sentScrollSeekFrames.count, 1)
        XCTAssertEqual(transportB.sentScrollSeekFrames.count, 1)
        let frameA = try XCTUnwrap(transportA.sentScrollSeekFrames.last)
        let frameB = try XCTUnwrap(transportB.sentScrollSeekFrames.last)
        XCTAssertEqual(frameA, frameB, "every participant must pause on the identical frame")
        XCTAssertEqual(coordinator.pausedFrame, frameA)
        XCTAssertEqual(transportA.sentScrollSeeks.last?.hold, true)
        XCTAssertEqual(transportB.sentScrollSeeks.last?.hold, true)
        XCTAssertEqual(transportA.sentScrollSeeks.last?.viewportX, 0)
        XCTAssertEqual(transportB.sentScrollSeeks.last?.viewportX, MatrixGeometry.cols + BoardGroup.defaultGap)

        // No further group_start can arrive once paused: the re-anchor loop
        // was stopped, not just skipped for one pass.
        let startsAfterPause = transportA.sentGroupStartAtUs.count
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(transportA.sentGroupStartAtUs.count, startsAfterPause)
    }

    func testResumeSendsGroupStartWithStartFrameEqualToPausedFrame() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "恢复组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 10, loop: true)
        await coordinator.pause(group: store.groups[0])
        XCTAssertTrue(coordinator.isPaused)
        let pausedFrame = coordinator.pausedFrame
        let groupStartsBeforeResume = transportA.sentGroupStartAtUs.count

        await coordinator.resume(group: store.groups[0])

        XCTAssertFalse(coordinator.isPaused)
        XCTAssertTrue(coordinator.isPlaying)
        XCTAssertEqual(transportA.sentGroupStartAtUs.count, groupStartsBeforeResume + 1)
        XCTAssertEqual(transportB.sentGroupStartAtUs.count, groupStartsBeforeResume + 1)
        XCTAssertEqual(transportA.sentGroupStartFrames.last, pausedFrame)
        XCTAssertEqual(transportB.sentGroupStartFrames.last, pausedFrame)
    }

    func testStepWhilePausedSeeksAllParticipantsToPausedFramePlusDirection() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "单步组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 10, loop: true)
        await coordinator.pause(group: store.groups[0])
        let before = coordinator.pausedFrame

        await coordinator.step(group: store.groups[0], direction: 1)

        XCTAssertTrue(coordinator.isPaused)
        XCTAssertEqual(transportA.sentScrollSeekFrames.last, coordinator.pausedFrame)
        XCTAssertEqual(transportB.sentScrollSeekFrames.last, coordinator.pausedFrame)
        XCTAssertEqual(transportA.sentScrollSeekFrames.last, transportB.sentScrollSeekFrames.last)
        XCTAssertNotEqual(coordinator.pausedFrame, before, "the frame counter must have advanced by the given group's frame count")
    }

    func testStepWhilePlayingPausesFirstThenSeeks() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "播放中单步组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 10, loop: true)
        XCTAssertTrue(coordinator.isPlaying)
        XCTAssertFalse(coordinator.isPaused)

        await coordinator.step(group: store.groups[0], direction: 1)

        // step() while playing holds first (one hold seek), then seeks.
        XCTAssertTrue(coordinator.isPaused)
        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertEqual(transportA.receivedPauseScrollCount, 0)
        XCTAssertEqual(transportB.receivedPauseScrollCount, 0)
        // One scroll_seek from pause() itself, one more from the step nudge.
        XCTAssertEqual(transportA.sentScrollSeekFrames.count, 2)
        XCTAssertEqual(transportB.sentScrollSeekFrames.count, 2)
        XCTAssertEqual(transportA.sentScrollSeekFrames.last, transportB.sentScrollSeekFrames.last)
    }

    func testStopFromPausedWorks() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "暂停后停止组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 10, loop: true)
        await coordinator.pause(group: store.groups[0])
        XCTAssertTrue(coordinator.isPaused)

        await coordinator.stop(group: store.groups[0])

        XCTAssertFalse(coordinator.isPaused)
        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertNil(coordinator.activeGroupID)
        XCTAssertTrue(transportA.receivedStopScroll)
        XCTAssertTrue(transportB.receivedStopScroll)
        XCTAssertNotEqual(sessionA.connection.output.source, .group)
    }

    /// N1, unit-level: the same `isPlaying || isPaused` combination the UI
    /// gates the stop button on (BoardGroupPlayView.isPlayingOrPaused,
    /// BoardGroupListView's row label, BoardControlCenterAccessory's
    /// subtitle) must read "active" while paused, and stop must still work
    /// from there.
    func testStopEnabledFromPausedCoordinatorState() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "停止可用组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 10, loop: true)
        await coordinator.pause(group: store.groups[0])
        XCTAssertTrue(coordinator.isPlaying || coordinator.isPaused, "stop must read enabled while paused")

        await coordinator.stop(group: store.groups[0])

        XCTAssertFalse(coordinator.isPlaying || coordinator.isPaused, "stop must read disabled once actually stopped")
    }

    /// B1: a re-anchor pass already mid-clock-sampling when `pause()` lands
    /// must abort before it ever sends a `group_start`, instead of racing
    /// one out after the pause.
    func testPauseDuringMidSamplingReanchorSendsNoFurtherGroupStart() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "重锚定暂停组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 10, loop: true)
        XCTAssertTrue(coordinator.isPlaying)
        let startsBefore = transportA.sentGroupStartAtUs.count

        // Slow the clock-sample exchange so a re-anchor pass is still in its
        // sampling loop when pause() lands.
        transportA.clockSampleReplyDelay = 0.3
        transportB.clockSampleReplyDelay = 0.3

        #if DEBUG
        let reanchorTask = Task { await coordinator.debugReanchorNow() }
        // Give the re-anchor pass time to reach its (slowed) sampling loop
        // before pausing.
        try? await Task.sleep(nanoseconds: 100_000_000)
        await coordinator.pause(group: store.groups[0])
        await reanchorTask.value
        #endif

        XCTAssertTrue(coordinator.isPaused)
        XCTAssertEqual(transportA.sentGroupStartAtUs.count, startsBefore,
                        "no group_start must arrive from a reanchor pass that started before pause")
        XCTAssertEqual(transportB.sentGroupStartAtUs.count, startsBefore)
    }

    /// B2: `updatePlayback` while paused must only remember the new
    /// interval/loop — never send anything on the wire.
    func testUpdatePlaybackWhilePausedSendsNothing() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "暂停中更新组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 10, loop: true)
        await coordinator.pause(group: store.groups[0])
        XCTAssertTrue(coordinator.isPaused)
        let startsBeforeUpdate = transportA.sentGroupStartAtUs.count

        await coordinator.updatePlayback(group: store.groups[0], fps: 20, loop: nil)

        XCTAssertEqual(transportA.sentGroupStartAtUs.count, startsBeforeUpdate)
        XCTAssertEqual(transportB.sentGroupStartAtUs.count, startsBeforeUpdate)
        XCTAssertTrue(coordinator.isPaused, "updatePlayback must not itself resume playback")
    }

    /// R15: a re-anchor pass that started clock-sampling before a speed
    /// change lands must never resend the OLD anchor's `intervalMs` once
    /// sampling finishes — both the sent `group_start` and the committed
    /// anchor must reflect the new fps.
    func testReanchorMidSamplingSpeedChangeSendsNewIntervalNotStale() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "重锚定变速组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 10, loop: true)
        XCTAssertTrue(coordinator.isPlaying)

        transportA.clockSampleReplyDelay = 0.3
        transportB.clockSampleReplyDelay = 0.3

        #if DEBUG
        let reanchorTask = Task { await coordinator.debugReanchorNow() }
        // Give the re-anchor pass time to reach its (slowed) sampling loop
        // before the speed change lands.
        try? await Task.sleep(nanoseconds: 100_000_000)
        await coordinator.updatePlayback(group: store.groups[0], fps: 25, loop: true)
        await reanchorTask.value
        #endif

        let expectedIntervalMs = ScrollRasterizer.intervalMs(forFps: 25)
        XCTAssertEqual(transportA.sentGroupStartIntervalMs.last, expectedIntervalMs)
        XCTAssertEqual(transportB.sentGroupStartIntervalMs.last, expectedIntervalMs)
        XCTAssertEqual(coordinator.debugAnchorIntervalMs, expectedIntervalMs)
    }

    /// R15 mirror for resume: an fps change that lands while `resume()` is
    /// still clock-sampling must be what actually gets sent/committed, not
    /// the interval `resume()` captured before sampling started.
    func testResumeMidSamplingSpeedChangeSendsNewIntervalNotStale() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "恢复变速组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 10, loop: true)
        await coordinator.pause(group: store.groups[0])
        XCTAssertTrue(coordinator.isPaused)

        transportA.clockSampleReplyDelay = 0.3
        transportB.clockSampleReplyDelay = 0.3

        let resumeTask = Task { await coordinator.resume(group: store.groups[0]) }
        // Give resume() time to reach its (slowed) sampling loop before the
        // speed change lands.
        try? await Task.sleep(nanoseconds: 100_000_000)
        await coordinator.updatePlayback(group: store.groups[0], fps: 25, loop: nil)
        await resumeTask.value

        let expectedIntervalMs = ScrollRasterizer.intervalMs(forFps: 25)
        XCTAssertTrue(coordinator.isPlaying)
        XCTAssertEqual(transportA.sentGroupStartIntervalMs.last, expectedIntervalMs)
        XCTAssertEqual(transportB.sentGroupStartIntervalMs.last, expectedIntervalMs)
        XCTAssertEqual(coordinator.debugAnchorIntervalMs, expectedIntervalMs)
    }

    func testResumeMidDeliveryPlaybackEditsReachEveryParticipant() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let a = GroupFakeTransport()
        let b = GroupFakeTransport()
        a.caps.append("group_60fps")
        b.caps.append("group_60fps")
        _ = await connectedSession(sessions: sessions, identity: "A", transport: a)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: b)
        let group = store.create(name: "Resume delivery edits")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 10, loop: true)
        await coordinator.pause(group: store.groups[0])
        let frame = coordinator.pausedFrame
        a.holdCommands.insert("group_start")
        b.holdCommands.insert("group_start")
        let resume = Task { await coordinator.resume(group: store.groups[0]) }
        await waitUntilTrue {
            a.heldCommands["group_start"]?.isEmpty == false || b.heldCommands["group_start"]?.isEmpty == false
        }
        await coordinator.updatePlayback(group: store.groups[0], fps: 25, loop: false)
        await coordinator.updatePlayback(group: store.groups[0], fps: 60, loop: nil)
        a.releaseCommandReplies("group_start")
        b.releaseCommandReplies("group_start")
        await resume.value

        XCTAssertTrue(coordinator.isPlaying)
        XCTAssertFalse(coordinator.isPaused)
        XCTAssertFalse(coordinator.isStarting)
        XCTAssertNil(coordinator.startingGroupID)
        XCTAssertEqual(a.sentGroupStartIntervalMs.last, 17)
        XCTAssertEqual(b.sentGroupStartIntervalMs.last, 17)
        XCTAssertEqual(a.sentGroupStartLoops.last, false)
        XCTAssertEqual(b.sentGroupStartLoops.last, false)
        XCTAssertEqual(a.sentGroupStartFrames.last, frame)
        XCTAssertEqual(b.sentGroupStartFrames.last, frame)
        XCTAssertEqual(coordinator.playbackSnapshot?.intervalMs, 17)
        await coordinator.stop(group: store.groups[0])
    }

    func testResumeDeliveryEditNeverReachesAReplacementPhysicalBoard() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let a = GroupFakeTransport()
        let b = GroupFakeTransport()
        a.caps.append("group_60fps")
        b.caps.append("group_60fps")
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: a)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: b)
        let group = store.create(name: "Resume identity replacement")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 10, loop: true)
        await coordinator.pause(group: store.groups[0])
        a.holdCommands.insert("group_start")
        b.holdCommands.insert("group_start")
        let resume = Task { await coordinator.resume(group: store.groups[0]) }
        await waitUntilTrue {
            a.heldCommands["group_start"]?.isEmpty == false || b.heldCommands["group_start"]?.isEmpty == false
        }
        let aIsHeld = a.heldCommands["group_start"]?.isEmpty == false
        let replacedSession = aIsHeld ? sessionB : sessionA
        let replacedTransport = aIsHeld ? b : a
        let survivor = aIsHeld ? a : b
        await coordinator.updatePlayback(group: store.groups[0], fps: 60, loop: false)
        let replacement = GroupFakeTransport()
        replacement.boardUUID = FakeBoardIdentity.uuid("C")
        _ = await replacedSession.connection.connect(using: replacement)
        a.releaseCommandReplies("group_start")
        b.releaseCommandReplies("group_start")
        await resume.value

        XCTAssertTrue(replacement.sentGroupStartAtUs.isEmpty, "a reused session now represents a different physical board")
        XCTAssertEqual(replacedTransport.sentGroupStartAtUs.count, 1, "the stale connection must receive no resume commands")
        XCTAssertEqual(survivor.sentGroupStartIntervalMs.last, 17)
        XCTAssertEqual(survivor.sentGroupStartLoops.last, false)
        XCTAssertTrue(coordinator.isPlaying)
        XCTAssertFalse(coordinator.isStarting)
        await coordinator.stop(group: store.groups[0])
    }

    func testPausedOfflineSpeedEditResumesCapableBoardsAt60Fps() async throws {
        try await checkPausedOfflineSpeedEdit(reconnectCapable: true, expectedIntervalMs: 17)
    }

    func testPausedOfflineSpeedEditResumesLegacyBoardsAt50Fps() async throws {
        try await checkPausedOfflineSpeedEdit(reconnectCapable: false, expectedIntervalMs: 20)
    }

    private func checkPausedOfflineSpeedEdit(reconnectCapable: Bool, expectedIntervalMs: Int) async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let a = GroupFakeTransport()
        let b = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: a)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: b)
        let group = store.create(name: "Offline paused speed")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 10, loop: true)
        await coordinator.pause(group: store.groups[0])
        let frame = coordinator.pausedFrame
        sessionA.connection.disconnect()
        sessionB.connection.disconnect()
        await waitUntilTrue {
            sessionA.connection.connectionState != .connected && sessionB.connection.connectionState != .connected
        }
        await coordinator.updatePlayback(group: store.groups[0], fps: 60, loop: false)
        XCTAssertTrue(coordinator.isPaused)
        let reconnectedA = GroupFakeTransport()
        let reconnectedB = GroupFakeTransport()
        reconnectedA.boardUUID = FakeBoardIdentity.uuid("A")
        reconnectedB.boardUUID = FakeBoardIdentity.uuid("B")
        if reconnectCapable {
            reconnectedA.caps.append("group_60fps")
            reconnectedB.caps.append("group_60fps")
        }
        _ = await sessionA.connection.connect(using: reconnectedA)
        _ = await sessionB.connection.connect(using: reconnectedB)
        await coordinator.resume(group: store.groups[0])

        XCTAssertTrue(coordinator.isPlaying)
        XCTAssertFalse(coordinator.isStarting)
        XCTAssertEqual(reconnectedA.sentGroupStartIntervalMs.last, expectedIntervalMs)
        XCTAssertEqual(reconnectedB.sentGroupStartIntervalMs.last, expectedIntervalMs)
        XCTAssertEqual(reconnectedA.sentGroupStartLoops.last, false)
        XCTAssertEqual(reconnectedB.sentGroupStartLoops.last, false)
        XCTAssertEqual(reconnectedA.sentGroupStartFrames.last, frame)
        XCTAssertEqual(reconnectedB.sentGroupStartFrames.last, frame)
        XCTAssertEqual(coordinator.playbackSnapshot?.intervalMs, expectedIntervalMs)
        await coordinator.stop(group: store.groups[0])
    }

    /// R14 residue: if EVERY board's pause send fails, the coordinator must
    /// heal back to reporting `isPlaying`, not strand the UI on `isPaused`
    /// over boards that never actually paused.
    func testPauseHealsBackToPlayingWhenEveryBoardsPauseSendFails() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "暂停全失败组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 10, loop: true)
        XCTAssertTrue(coordinator.isPlaying)

        transportA.failHoldSeek = true
        transportB.failHoldSeek = true

        await coordinator.pause(group: store.groups[0])

        XCTAssertTrue(coordinator.isPlaying, "every pause send failed, so the group never actually paused")
        XCTAssertFalse(coordinator.isPaused)

        // The re-anchor loop must have been restarted -- a further
        // re-anchor pass still reaches the wire.
        #if DEBUG
        let startsBefore = transportA.sentGroupStartAtUs.count
        transportA.failHoldSeek = false
        transportB.failHoldSeek = false
        await coordinator.debugReanchorNow()
        XCTAssertGreaterThan(transportA.sentGroupStartAtUs.count, startsBefore)
        #endif
    }

    /// N5: two pause taps racing each other (e.g. a fast double-tap) must
    /// still land every participant on one identical frame — the second
    /// tap is ignored outright, not sent as a second, possibly different, n.
    func testOverlappingPauseTapsSendASingleConsistentFrame() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "并发暂停组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 10, loop: true)

        async let firstTap: Void = coordinator.pause(group: store.groups[0])
        async let secondTap: Void = coordinator.pause(group: store.groups[0])
        _ = await (firstTap, secondTap)

        XCTAssertTrue(coordinator.isPaused)
        XCTAssertEqual(transportA.receivedPauseScrollCount, 0)
        XCTAssertEqual(transportB.receivedPauseScrollCount, 0)
        XCTAssertEqual(transportA.sentScrollSeekFrames.count, 1, "the overlapping tap must be ignored, not sent twice")
        XCTAssertEqual(transportB.sentScrollSeekFrames.count, 1)
        let frameA = try XCTUnwrap(transportA.sentScrollSeekFrames.last)
        let frameB = try XCTUnwrap(transportB.sentScrollSeekFrames.last)
        XCTAssertEqual(frameA, frameB, "every participant must still pause on the identical frame")
        XCTAssertEqual(coordinator.pausedFrame, frameA)
    }

    // MARK: - 4.1 firmware intervalMs floor

    /// 4.1: firmware `group_start` rejects `intervalMs < 20`. `play()` must
    /// clamp any fps above `RinaLinkConstants.groupScrollFpsMaxLegacy` (50) down to
    /// the 20 ms floor instead of passing `ScrollRasterizer.intervalMs(forFps:)`
    /// straight through.
    func testPlayAt60FpsClampsIntervalMsToFirmwareMinimum() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "六十帧组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "快", fps: 60, loop: true)

        XCTAssertEqual(transportA.sentGroupStartIntervalMs.last, RinaLinkConstants.groupStartIntervalMsMinLegacy)
        XCTAssertEqual(transportB.sentGroupStartIntervalMs.last, RinaLinkConstants.groupStartIntervalMsMinLegacy)
        XCTAssertEqual(transportA.lastBlobBeginMeta?["intervalMs"] as? Int,
                       RinaLinkConstants.groupStartIntervalMsMinLegacy)
        XCTAssertEqual(transportA.lastBlobBeginMeta?["fps"] as? Int,
                       RinaLinkConstants.groupScrollFpsMaxLegacy)
    }

    /// Same floor, via `updatePlayback` (the live fps-change path).
    func testUpdatePlaybackAt60FpsClampsIntervalMsToFirmwareMinimum() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "更新六十帧组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "AB", fps: 10, loop: true)

        await coordinator.updatePlayback(group: store.groups[0], fps: 60, loop: nil)

        XCTAssertEqual(transportA.sentGroupStartIntervalMs.last, RinaLinkConstants.groupStartIntervalMsMinLegacy)
        XCTAssertEqual(transportB.sentGroupStartIntervalMs.last, RinaLinkConstants.groupStartIntervalMsMinLegacy)
    }

    /// `group_60fps` firmware accepts 17 ms, so a group whose every member
    /// advertises it plays and updates at a real 60 fps.
    func testGroup60FpsCapableBoardsGet17Ms() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        transportA.caps.append("group_60fps")
        transportB.caps.append("group_60fps")
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "真六十帧组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))
        XCTAssertEqual(coordinator.maxFps(for: store.groups[0]), 60)

        try await coordinator.play(group: store.groups[0], text: "快", fps: 60, loop: true)
        XCTAssertEqual(transportA.sentGroupStartIntervalMs.last, 17)
        XCTAssertEqual(transportB.sentGroupStartIntervalMs.last, 17)

        await coordinator.updatePlayback(group: store.groups[0], fps: 30, loop: nil)
        await coordinator.updatePlayback(group: store.groups[0], fps: 60, loop: nil)
        XCTAssertEqual(transportA.sentGroupStartIntervalMs.last, 17)
        XCTAssertEqual(transportB.sentGroupStartIntervalMs.last, 17)
    }

    /// One legacy member holds the whole group to the 20 ms / 50 fps floor.
    func testGroupWithOneLegacyBoardStaysAt20Ms() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        transportA.caps.append("group_60fps")
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "混合固件组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))
        XCTAssertEqual(coordinator.maxFps(for: store.groups[0]), 50)

        try await coordinator.play(group: store.groups[0], text: "快", fps: 60, loop: true)
        XCTAssertEqual(transportA.sentGroupStartIntervalMs.last, 20)
        XCTAssertEqual(transportB.sentGroupStartIntervalMs.last, 20)
        XCTAssertEqual(coordinator.activeFps, 50, "configured FPS must still reflect the legacy capability cap")
    }

    /// Starting group two stops group one's boards that group two doesn't
    /// Reconnect/relaunch bug: a fresh coordinator (app relaunched) takes a
    /// group scroll the boards are still playing back — no re-upload, the
    /// boards re-anchored in step from where they are — so pause/step/speed
    /// work again.
    func testFreshCoordinatorAdoptsStillRunningGroupScroll() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let first = BoardGroupCoordinator(store: store, sessions: sessions)
        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        let group = store.create(name: "接管组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        try await first.play(group: store.groups[0], text: "接管", fps: 10, loop: true)
        let frameCount = try XCTUnwrap(first.playbackSnapshot?.frameCount)
        let timelineId = try XCTUnwrap(transportA.lastBlobBeginMeta?["timelineId"] as? String)

        for transport in [transportA, transportB] {
            transport.scrollMeta = [
                "ok": true, "scrollTimelineId": timelineId, "hasSourceText": true, "sourceText": "接管",
                "frameCount": frameCount, "frameIndex": 5, "scrollIntervalMs": 100,
                "firmwareScrollActive": true, "firmwareScrollPaused": false, "scrollLoop": true, "groupTimed": true,
            ]
        }
        let uploadsBefore = transportA.blobBeginCount
        let relaunched = BoardGroupCoordinator(store: store, sessions: sessions)

        let adopted = await relaunched.adoptRunningScroll(group: store.groups[0], loop: false)

        XCTAssertTrue(adopted)
        XCTAssertTrue(relaunched.isPlaying)
        XCTAssertEqual(relaunched.activeGroupID, group.id)
        XCTAssertEqual(transportA.blobBeginCount, uploadsBefore, "adoption must not re-upload")
        XCTAssertGreaterThanOrEqual(transportA.sentGroupStartFrames.last ?? -1, 5)
        XCTAssertEqual(transportA.sentGroupStartFrames.last, transportB.sentGroupStartFrames.last)
        XCTAssertEqual(transportA.sentGroupStartLoops.last, false,
                       "adoption uses the caller's group loop, not scrollLoop from GET_SCROLL_META")
        XCTAssertEqual(transportB.sentGroupStartLoops.last, false)

        await relaunched.pause(group: store.groups[0])
        XCTAssertTrue(relaunched.isPaused, "controls work again after adoption")
    }

    func testAdoptionRetainsOnlyValidCompatibleRequestedFps() async throws {
        for (reportedFps, expectedFps) in [(60, 60), (500, 59), (30, 59)] {
            let sessions = BoardSessionStore()
            let store = BoardGroupStore(defaults: makeIsolatedDefaults())
            let first = BoardGroupCoordinator(store: store, sessions: sessions)
            let a = GroupFakeTransport()
            let b = GroupFakeTransport()
            a.caps.append("group_60fps")
            b.caps.append("group_60fps")
            _ = await connectedSession(sessions: sessions, identity: "A", transport: a)
            _ = await connectedSession(sessions: sessions, identity: "B", transport: b)
            let group = store.create(name: "Requested adoption FPS")
            try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
            try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
            try await first.play(group: store.groups[0], text: Self.longScrollText, fps: 60, loop: true)
            let frameCount = try XCTUnwrap(first.playbackSnapshot?.frameCount)
            let timelineId = try XCTUnwrap(a.lastBlobBeginMeta?["timelineId"] as? String)
            first.markSupersededByControl()
            for transport in [a, b] {
                transport.scrollMeta = [
                    "ok": true, "scrollTimelineId": timelineId, "sourceText": Self.longScrollText,
                    "frameCount": frameCount, "frameIndex": 5, "scrollIntervalMs": 17,
                    "uiFps": reportedFps, "firmwareScrollActive": true,
                    "scrollLoop": true, "groupTimed": true,
                ]
            }
            let adopted = BoardGroupCoordinator(store: store, sessions: sessions)
            let didAdopt = await adopted.adoptRunningScroll(group: store.groups[0], loop: true)
            XCTAssertTrue(didAdopt)
            XCTAssertEqual(adopted.activeFps, expectedFps)
            XCTAssertEqual(adopted.playbackSnapshot?.intervalMs, 17)
            await adopted.stop(group: store.groups[0])
        }
    }

    /// A group paused from the app has left group-timed mode on every board
    /// (the firmware drops it on `pause_scroll`). Adoption must still take it
    /// back — paused — or play/pause do nothing after a reconnect.
    func testFreshCoordinatorAdoptsPausedGroupScroll() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let first = BoardGroupCoordinator(store: store, sessions: sessions)
        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        let group = store.create(name: "暂停接管组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        try await first.play(group: store.groups[0], text: "接管", fps: 10, loop: true)
        let frameCount = try XCTUnwrap(first.playbackSnapshot?.frameCount)
        let timelineId = try XCTUnwrap(transportA.lastBlobBeginMeta?["timelineId"] as? String)

        for transport in [transportA, transportB] {
            transport.scrollMeta = [
                "ok": true, "scrollTimelineId": timelineId, "hasSourceText": true, "sourceText": "接管",
                "frameCount": frameCount, "frameIndex": 5, "scrollIntervalMs": 100,
                "firmwareScrollActive": true, "firmwareScrollPaused": true, "scrollLoop": true, "groupTimed": false,
            ]
        }
        let uploadsBefore = transportA.blobBeginCount
        let relaunched = BoardGroupCoordinator(store: store, sessions: sessions)

        let adopted = await relaunched.adoptRunningScroll(group: store.groups[0], loop: true)

        XCTAssertTrue(adopted)
        XCTAssertTrue(relaunched.isPaused, "a paused group is taken back paused")
        XCTAssertEqual(transportA.blobBeginCount, uploadsBefore, "adoption must not re-upload")

        await relaunched.resume(group: store.groups[0])
        XCTAssertTrue(relaunched.isPlaying, "play works again after adoption")
    }

    /// Boards that don't agree (different text) are not adopted, and nothing
    /// is sent to them.
    func testAdoptionRefusedWhenBoardsDisagree() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        let group = store.create(name: "不一致组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        let base: [String: Any] = [
            "ok": true, "scrollTimelineId": "T", "hasSourceText": true, "frameCount": 50, "frameIndex": 0,
            "scrollIntervalMs": 100, "firmwareScrollActive": true, "scrollLoop": true, "groupTimed": true,
        ]
        transportA.scrollMeta = base.merging(["sourceText": "甲"]) { _, new in new }
        transportB.scrollMeta = base.merging(["sourceText": "乙"]) { _, new in new }

        let adopted = await coordinator.adoptRunningScroll(group: store.groups[0], loop: true)

        XCTAssertFalse(adopted)
        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertTrue(transportA.sentGroupStartAtUs.isEmpty)
    }

    /// `.task(id:)` cancels its child task on every id change, and
    /// `adoptRunningScroll` itself flips `isStarting` (a naive id would
    /// include it), so a naive caller cancels its own in-flight adoption and
    /// restarts forever without ever completing (BOARD_GROUP_SPEC.md §3).
    /// `adoptRunningScrollIfNeeded` must run the real attempt on an
    /// unstructured `Task` that does not inherit the caller's cancellation,
    /// so cancelling the awaiting task must not stop the adoption underneath.
    func testAdoptionCompletesWhenCallerIsCancelled() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let first = BoardGroupCoordinator(store: store, sessions: sessions)
        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        let group = store.create(name: "取消接管组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        try await first.play(group: store.groups[0], text: "取消", fps: 10, loop: true)
        let frameCount = try XCTUnwrap(first.playbackSnapshot?.frameCount)
        let timelineId = try XCTUnwrap(transportA.lastBlobBeginMeta?["timelineId"] as? String)
        for transport in [transportA, transportB] {
            transport.scrollMeta = [
                "ok": true, "scrollTimelineId": timelineId, "hasSourceText": true, "sourceText": "取消",
                "frameCount": frameCount, "frameIndex": 5, "scrollIntervalMs": 100,
                "firmwareScrollActive": true, "firmwareScrollPaused": false, "scrollLoop": true, "groupTimed": true,
            ]
        }
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        // Baseline includes `first.play()`'s own `group_start` on each
        // transport (they're the same boards) — the assertion below checks
        // adoption sent exactly one MORE, not the lifetime total.
        let sentBeforeA = transportA.sentGroupStartAtUs.count
        let sentBeforeB = transportB.sentGroupStartAtUs.count

        let t = Task { await coordinator.adoptRunningScrollIfNeeded(group: store.groups[0], loop: true) }
        t.cancel()
        let adopted = await t.value

        XCTAssertTrue(adopted)
        XCTAssertTrue(coordinator.isPlaying)
        XCTAssertFalse(coordinator.isStarting)
        XCTAssertEqual(transportA.sentGroupStartAtUs.count - sentBeforeA, 1)
        XCTAssertEqual(transportB.sentGroupStartAtUs.count - sentBeforeB, 1)
    }

    func testStopDuringAdoptionPreventsLaterGroupStart() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: UserDefaults(suiteName: "grp.\(UUID())")!)
        let first = BoardGroupCoordinator(store: store, sessions: sessions)
        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        let group = store.create(name: "停止接管组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        try await first.play(group: store.groups[0], text: "接管", fps: 10, loop: true)
        let frameCount = try XCTUnwrap(first.playbackSnapshot?.frameCount)
        let timelineId = try XCTUnwrap(transportA.lastBlobBeginMeta?["timelineId"] as? String)
        for transport in [transportA, transportB] {
            transport.scrollMeta = [
                "ok": true, "scrollTimelineId": timelineId, "hasSourceText": true, "sourceText": "接管",
                "frameCount": frameCount, "frameIndex": 5, "scrollIntervalMs": 100,
                "firmwareScrollActive": true, "firmwareScrollPaused": false, "scrollLoop": true, "groupTimed": true,
            ]
            transport.scrollMetaReplyDelay = 0.3
        }
        let startsBefore = transportA.sentGroupStartAtUs.count
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let adoption = Task { await coordinator.adoptRunningScrollIfNeeded(group: store.groups[0], loop: true) }
        await waitUntil { transportA.scrollMetaRequestCount > 0 }
        await coordinator.stop(group: store.groups[0])
        _ = await adoption.value
        try? await Task.sleep(nanoseconds: 350_000_000)

        XCTAssertEqual(transportA.sentGroupStartAtUs.count, startsBefore)
        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertFalse(coordinator.isStarting)
    }

    /// A failed adoption must not be retried immediately: a second call for
    /// the same group within the 5 s throttle window must produce no
    /// additional BLE traffic, so a caller stuck re-requesting adoption can't
    /// hammer disagreeing boards with `GET_SCROLL_META` on every restart.
    func testFailedAdoptionIsNotRetriedImmediately() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        let group = store.create(name: "重试节流组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        let base: [String: Any] = [
            "ok": true, "scrollTimelineId": "T", "hasSourceText": true, "frameCount": 50, "frameIndex": 0,
            "scrollIntervalMs": 100, "firmwareScrollActive": true, "scrollLoop": true, "groupTimed": true,
        ]
        transportA.scrollMeta = base.merging(["sourceText": "甲"]) { _, new in new }
        transportB.scrollMeta = base.merging(["sourceText": "乙"]) { _, new in new }

        let first = await coordinator.adoptRunningScrollIfNeeded(group: store.groups[0], loop: true)
        let requestsAfterFirst = transportA.scrollMetaRequestCount
        let second = await coordinator.adoptRunningScrollIfNeeded(group: store.groups[0], loop: true)

        XCTAssertFalse(first)
        XCTAssertFalse(second)
        XCTAssertEqual(transportA.scrollMetaRequestCount, requestsAfterFirst, "throttled retry must send no BLE traffic")
    }

    /// Reconnect/relaunch bug: Stop must reach boards still scrolling whose
    /// output lease the reconnect cleared (`source == nil`), not skip them.
    func testStopReachesStillScrollingBoardsAfterRelaunch() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        transportA.statusRenderer = ["firmwareScrollActive": true, "scrollFrameCount": 40]
        transportB.statusRenderer = ["firmwareScrollActive": true, "scrollFrameCount": 40]
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        let group = store.create(name: "孤儿组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        await waitUntil { sessionA.connection.status?.renderer?.firmwareScrollActive == true }
        XCTAssertTrue(coordinator.hasOrphanedScroll(group: store.groups[0]))

        await coordinator.stop(group: store.groups[0])

        XCTAssertTrue(transportA.receivedStopScroll)
        XCTAssertTrue(transportB.receivedStopScroll)
    }

    func testStoppingDifferentGroupPreservesActivePlaybackAndReanchor() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: UserDefaults(suiteName: "grp.\(UUID())")!)
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        let transportC = GroupFakeTransport()
        let transportD = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        _ = await connectedSession(sessions: sessions, identity: "C", transport: transportC)
        _ = await connectedSession(sessions: sessions, identity: "D", transport: transportD)
        let group1 = store.create(name: "活动组")
        try store.addMember(groupID: group1.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group1.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        let group2 = store.create(name: "其他组")
        try store.addMember(groupID: group2.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("C"), displayName: "C"))
        try store.addMember(groupID: group2.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("D"), displayName: "D"))
        try await coordinator.play(group: store.groups.first { $0.id == group1.id }!, text: "活动", fps: 10, loop: true)

        await coordinator.stop(group: store.groups.first { $0.id == group2.id }!)

        XCTAssertEqual(coordinator.activeGroupID, group1.id)
        XCTAssertTrue(coordinator.isPlaying)
        XCTAssertTrue(coordinator.debugHasReanchorTask)
        XCTAssertFalse(transportA.receivedStopScroll)
        XCTAssertFalse(transportB.receivedStopScroll)
    }

    /// Paused group, one member drops and reconnects: resume must bring it
    /// back (re-upload + group_start) instead of silently skipping it.
    func testResumeAfterMemberReconnectedWhilePausedIncludesIt() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        let group = store.create(name: "暂停重连组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        try await coordinator.play(group: store.groups[0], text: "暂停重连", fps: 10, loop: true)
        await coordinator.pause(group: store.groups[0])
        XCTAssertTrue(coordinator.isPaused)
        let pausedAt = coordinator.pausedFrame

        let newTransportB = GroupFakeTransport()
        newTransportB.boardUUID = FakeBoardIdentity.uuid("B")
        _ = await sessionB.connection.connect(using: newTransportB)

        await coordinator.resume(group: store.groups[0])

        XCTAssertTrue(coordinator.isPlaying)
        XCTAssertNotNil(newTransportB.lastBlobBeginMeta, "the reconnected board gets the timeline again")
        XCTAssertEqual(newTransportB.sentGroupStartFrames.last, pausedAt)
        XCTAssertEqual(transportA.sentGroupStartFrames.last, pausedAt)
    }

    /// A full restart cannot include B while C is still offline. Resume must
    /// fall back to the surviving participant A instead of silently doing
    /// nothing; B remains eligible for the normal rejoin loop.
    func testResumeFallsBackToParticipantsWhenAnotherMemberIsStillOffline() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: UserDefaults(suiteName: "grp.\(UUID())")!)
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        let transportC = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        let sessionC = await connectedSession(sessions: sessions, identity: "C", transport: transportC)
        let group = store.create(name: "部分恢复组")
        for id in ["A", "B", "C"] {
            try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
        }
        try await coordinator.play(group: store.groups[0], text: "恢复", fps: 10, loop: true)
        await coordinator.pause(group: store.groups[0])
        let startsBeforeA = transportA.sentGroupStartAtUs.count

        let newTransportB = GroupFakeTransport()
        newTransportB.boardUUID = FakeBoardIdentity.uuid("B")
        _ = await sessionB.connection.connect(using: newTransportB)
        sessionC.connection.disconnect()
        await waitUntil { sessionC.connection.connectionState != .connected }

        await coordinator.resume(group: store.groups[0])

        XCTAssertTrue(coordinator.isPlaying)
        XCTAssertFalse(coordinator.isPaused)
        XCTAssertEqual(transportA.sentGroupStartAtUs.count, startsBeforeA + 1)
        XCTAssertTrue(newTransportB.sentGroupStartAtUs.isEmpty,
                      "B is left for the existing rejoin path while C remains offline")
    }

    func testResumeReportsErrorWhenRestartLeavesNoFallbackParticipants() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: UserDefaults(suiteName: "grp.\(UUID())")!)
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        let transportC = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        let sessionC = await connectedSession(sessions: sessions, identity: "C", transport: transportC)
        let group = store.create(name: "无回退组")
        for id in ["A", "B", "C"] {
            try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
        }
        try await coordinator.play(group: store.groups[0], text: "恢复", fps: 10, loop: true)
        await coordinator.pause(group: store.groups[0])

        let newTransportB = GroupFakeTransport()
        newTransportB.boardUUID = FakeBoardIdentity.uuid("B")
        _ = await sessionB.connection.connect(using: newTransportB)
        sessionA.connection.disconnect()
        sessionC.connection.disconnect()
        await waitUntil {
            sessionA.connection.connectionState != .connected && sessionC.connection.connectionState != .connected
        }

        await coordinator.resume(group: store.groups[0])

        XCTAssertTrue(coordinator.isPaused)
        XCTAssertNotNil(coordinator.lastPlayError)
        await coordinator.stop(group: store.groups[0])
        XCTAssertNil(coordinator.lastPlayError)
    }

    /// Same gap for step: the reconnected board is brought back and the
    /// group ends paused on the stepped frame.
    func testStepAfterMemberReconnectedWhilePausedIncludesIt() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        let group = store.create(name: "逐帧重连组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        try await coordinator.play(group: store.groups[0], text: "逐帧重连", fps: 10, loop: true)
        await coordinator.pause(group: store.groups[0])
        let target = coordinator.pausedFrame + 1

        let newTransportB = GroupFakeTransport()
        newTransportB.boardUUID = FakeBoardIdentity.uuid("B")
        _ = await sessionB.connection.connect(using: newTransportB)

        await coordinator.step(group: store.groups[0], direction: 1)

        XCTAssertTrue(coordinator.isPaused)
        XCTAssertEqual(coordinator.pausedFrame, target)
        XCTAssertNotNil(newTransportB.lastBlobBeginMeta)
        XCTAssertEqual(newTransportB.sentScrollSeekFrames.last, target)
    }

    /// A held restart that no board accepts leaves nothing half held: the
    /// boards are stopped, the error is reported, and the step adds no seek
    /// of its own beyond the restart's own hold.
    func testStepLeavesNothingHeldWhenTheHeldRestartIsRejected() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: UserDefaults(suiteName: "grp.\(UUID())")!)
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        let group = store.create(name: "逐帧暂停失败组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        try await coordinator.play(group: store.groups[0], text: "逐帧", fps: 10, loop: true)
        await coordinator.pause(group: store.groups[0])
        let seeksBeforeA = transportA.sentScrollSeekFrames.count

        let newTransportB = GroupFakeTransport()
        newTransportB.boardUUID = FakeBoardIdentity.uuid("B")
        _ = await sessionB.connection.connect(using: newTransportB)
        transportA.failHoldSeek = true
        newTransportB.failHoldSeek = true

        await coordinator.step(group: store.groups[0], direction: 1)

        XCTAssertFalse(coordinator.isPaused, "no board accepted the hold")
        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertNotNil(coordinator.lastPlayError)
        XCTAssertEqual(transportA.sentScrollSeekFrames.count, seeksBeforeA + 1, "only the restart's own hold was tried")
        XCTAssertEqual(newTransportB.sentScrollSeekFrames.count, 1)
        XCTAssertTrue(transportA.receivedStopScroll, "a start that failed does not leave boards on the old text")
    }

    /// Drag-swap on an idle group only reorders.
    func testSwapMembersOnIdleGroupJustReorders() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let group = store.create(name: "换序组")
        for id in ["A", "B", "C"] {
            try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
        }
        try coordinator.swapMembers(group: store.groups[0], FakeBoardIdentity.uuid("A"), FakeBoardIdentity.uuid("C"))
        XCTAssertEqual(store.groups[0].members.map(\.physicalBoardID), ["C", "B", "A"].map(FakeBoardIdentity.uuid))
        XCTAssertFalse(coordinator.isPlaying)
    }

    func testMoveMemberInsertsAndShiftsNeighborsInBothDirections() async throws {
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: BoardSessionStore())
        let group = store.create(name: "Insertion order")
        for id in ["A", "B", "C"] {
            try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
        }
        let revision = store.groups[0].layoutRevision
        try coordinator.moveMember(group: store.groups[0], from: FakeBoardIdentity.uuid("A"), to: FakeBoardIdentity.uuid("C"))
        XCTAssertEqual(store.groups[0].members.map(\.physicalBoardID), ["B", "C", "A"].map(FakeBoardIdentity.uuid))
        XCTAssertEqual(store.groups[0].layoutRevision, revision + 1)
        try coordinator.moveMember(group: store.groups[0], from: FakeBoardIdentity.uuid("A"), to: FakeBoardIdentity.uuid("B"))
        XCTAssertEqual(store.groups[0].members.map(\.physicalBoardID), ["A", "B", "C"].map(FakeBoardIdentity.uuid))
        XCTAssertEqual(store.groups[0].layoutRevision, revision + 2)
    }

    /// B6: while text scrolls (playing, paused, or starting) the layout is
    /// locked: a reorder is refused, nothing is sent, the order stays.
    func testReorderIsRefusedWhilePlayingAndWhilePausedAndSendsNothing() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        var transports: [GroupFakeTransport] = []
        let group = store.create(name: "Locked order")
        for id in ["A", "B", "C"] {
            let transport = GroupFakeTransport()
            transports.append(transport)
            _ = await connectedSession(sessions: sessions, identity: id, transport: transport)
            try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
        }
        XCTAssertFalse(coordinator.isLayoutLocked(group: store.groups[0]))
        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 10, loop: true)
        XCTAssertTrue(coordinator.isLayoutLocked(group: store.groups[0]))
        let revision = store.groups[0].layoutRevision
        let blobs = transports.map(\.blobBeginCount)
        let starts = transports.map { $0.sentGroupStartAtUs.count }

        for paused in [false, true] {
            if paused {
                await coordinator.pause(group: store.groups[0])
                XCTAssertTrue(coordinator.isLayoutLocked(group: store.groups[0]), "paused still counts as scrolling")
            }
            do {
                try coordinator.moveMember(group: store.groups[0], from: FakeBoardIdentity.uuid("A"), to: FakeBoardIdentity.uuid("C"))
                XCTFail("a reorder while the text scrolls must be refused")
            } catch {
                XCTAssertEqual(error as? BoardGroupCoordinator.GroupPlayError, .layoutLocked)
            }
            do {
                try coordinator.swapMembers(group: store.groups[0], FakeBoardIdentity.uuid("A"), FakeBoardIdentity.uuid("B"))
                XCTFail("a swap while the text scrolls must be refused")
            } catch {
                XCTAssertEqual(error as? BoardGroupCoordinator.GroupPlayError, .layoutLocked)
            }
        }
        XCTAssertEqual(store.groups[0].members.map(\.physicalBoardID), ["A", "B", "C"].map(FakeBoardIdentity.uuid))
        XCTAssertEqual(store.groups[0].layoutRevision, revision)
        XCTAssertEqual(transports.map(\.blobBeginCount), blobs, "nothing was uploaded")
        XCTAssertEqual(transports.map { $0.sentGroupStartAtUs.count }, starts, "nothing was re-anchored")
        XCTAssertTrue(coordinator.isPaused)

        // After Stop the layout is free again.
        await coordinator.stop(group: store.groups[0])
        XCTAssertFalse(coordinator.isLayoutLocked(group: store.groups[0]))
        try coordinator.moveMember(group: store.groups[0], from: FakeBoardIdentity.uuid("A"), to: FakeBoardIdentity.uuid("C"))
        XCTAssertEqual(store.groups[0].members.map(\.physicalBoardID), ["B", "C", "A"].map(FakeBoardIdentity.uuid))
    }

    /// B6: a scroll still running that this app does not drive (a relaunch)
    /// locks the layout too: reordering would break adopting it.
    func testOrphanedScrollLocksTheLayout() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let transportA = GroupFakeTransport()
        transportA.statusRenderer = ["firmwareScrollActive": true, "scrollFrameCount": 40]
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let group = store.create(name: "Orphan")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        await waitUntil { sessionA.connection.status?.renderer?.firmwareScrollActive == true }
        XCTAssertTrue(coordinator.isLayoutLocked(group: store.groups[0]))
        do {
            try coordinator.moveMember(group: store.groups[0], from: FakeBoardIdentity.uuid("A"), to: FakeBoardIdentity.uuid("B"))
            XCTFail("refused while a scroll runs")
        } catch {
            XCTAssertEqual(error as? BoardGroupCoordinator.GroupPlayError, .layoutLocked)
        }
    }

    /// Every physical identity reaches the slot selected by the current
    /// ordering. Read the real per-board BLOB_BEGIN metadata after each
    /// production play() call, so reversed/stale identity mapping fails.
    func testAllFiveBoardOrderingsUploadEachIdentityItsOwnViewport() async throws {
        func permutations(_ ids: [String]) -> [[String]] {
            guard ids.count > 1 else { return [ids] }
            return ids.enumerated().flatMap { index, id in
                var remaining = ids
                remaining.remove(at: index)
                return permutations(remaining).map { [id] + $0 }
            }
        }
        let ids = ["A", "B", "C", "D", "E"]
        let orderings = permutations(ids)
        XCTAssertEqual(orderings.count, 120)
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let font = try BoardGroupCoordinator.loadDefaultFont()
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions, loadFont: { font })
        var transports: [String: GroupFakeTransport] = [:]
        for id in ids {
            let transport = GroupFakeTransport()
            _ = await connectedSession(sessions: sessions, identity: id, transport: transport)
            transports[id] = transport
        }
        defer { sessions.sessions.forEach { $0.connection.disconnect() } }
        let created = store.create(name: "Ordering oracle")
        for gaps in [[0, 0, 0, 0], [3, 0, 5, 2]] {
            for ordering in orderings {
                var group = created
                group.members = ordering.map { .init(physicalBoardID: FakeBoardIdentity.uuid($0), displayName: $0) }
                group.gapsAfter = gaps
                group.layoutRevision = (store.groups.first?.layoutRevision ?? 0) + 1
                store.restore(group)
                let before = transports.mapValues { $0.blobBeginCount }
                try await coordinator.play(group: group, text: "AB", fps: 10, loop: true)
                XCTAssertEqual(coordinator.playbackSnapshot?.memberOrder.map(\.physicalBoardID), ordering.map(FakeBoardIdentity.uuid))
                for (slot, id) in ordering.enumerated() {
                    let transport = try XCTUnwrap(transports[id])
                    XCTAssertGreaterThan(transport.blobBeginCount, before[id] ?? 0,
                                         "Must inspect a fresh upload for \(id), ordering \(ordering)")
                    let expectedX = slot * MatrixGeometry.cols + gaps.prefix(slot).reduce(0, +)
                    XCTAssertEqual(transport.lastBlobBeginMeta?["viewportX"] as? Int, expectedX,
                                   "board=\(id) ordering=\(ordering) gaps=\(gaps)")
                    XCTAssertEqual(transport.lastBlobBeginMeta?["virtualWidth"] as? Int,
                                   ids.count * MatrixGeometry.cols + gaps.reduce(0, +))
                }
            }
        }
        await coordinator.stop(group: try XCTUnwrap(store.groups.first))
    }

    /// use, and leaves the shared board to group two.
    func testPlayingAnotherGroupStopsThePreviousGroupsOtherBoards() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        let transportC = GroupFakeTransport()
        let transportD = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        let sessionC = await connectedSession(sessions: sessions, identity: "C", transport: transportC)
        let sessionD = await connectedSession(sessions: sessions, identity: "D", transport: transportD)

        let group1 = store.create(name: "组一")
        for id in ["A", "B", "C"] {
            try store.addMember(groupID: group1.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
        }
        let group2 = store.create(name: "组二")
        for id in ["A", "D"] {
            try store.addMember(groupID: group2.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
        }

        try await coordinator.play(group: store.groups.first { $0.id == group1.id }!, text: "组一", fps: 10, loop: true)
        try await coordinator.play(group: store.groups.first { $0.id == group2.id }!, text: "组二", fps: 10, loop: true)
        // The cleanup runs beside the new upload; give it a moment to land.
        for _ in 0..<50 where !(transportB.receivedStopScroll && transportC.receivedStopScroll) {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        XCTAssertTrue(transportB.receivedStopScroll)
        XCTAssertTrue(transportC.receivedStopScroll)
        XCTAssertNotEqual(sessionB.connection.output.source, .group)
        XCTAssertNotEqual(sessionC.connection.output.source, .group)
        XCTAssertFalse(transportA.receivedStopScroll, "A moved to group two and must not be stopped")
        XCTAssertFalse(transportD.receivedStopScroll)
        XCTAssertEqual(sessionA.connection.output.source, .group)
        XCTAssertEqual(sessionD.connection.output.source, .group)
        XCTAssertEqual(coordinator.activeGroupID, group2.id)
        XCTAssertTrue(coordinator.isPlaying)
    }

    /// 4.1 hardening: if every participant's `group_start` reply comes back
    /// rejected, `updatePlayback` must leave the anchor (and so the interval
    /// the next re-anchor/rejoin pass computes against) exactly as it was.
    func testUpdatePlaybackRejectedByAllBoardsLeavesAnchorUnchanged() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "全拒绝组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "AB", fps: 10, loop: true)
        XCTAssertTrue(coordinator.isPlaying)
        #if DEBUG
        XCTAssertEqual(coordinator.debugAnchorIntervalMs, ScrollRasterizer.intervalMs(forFps: 10))
        #endif

        transportA.rejectGroupStart = true
        transportB.rejectGroupStart = true

        await coordinator.updatePlayback(group: store.groups[0], fps: 20, loop: nil)

        XCTAssertTrue(coordinator.isPlaying, "a fully-rejected update must not disturb isPlaying")
        #if DEBUG
        XCTAssertEqual(coordinator.debugAnchorIntervalMs, ScrollRasterizer.intervalMs(forFps: 10),
                        "the anchor must still reflect the original play-time interval, not the rejected 20fps one")
        #endif
    }

    // MARK: - 4.2 no re-claim inside play()

    /// 4.2: `play()` must never re-claim `.group` on a board after its
    /// per-board token is captured up front -- a single-board action that
    /// claims a different output source on one of the group's boards between
    /// the upload phase and the clock-sync phase must abort the whole
    /// attempt, not have its claim silently paved over by `play()`'s own
    /// stale re-claim.
    func testManualClaimBetweenUploadAndClockSamplingAbortsPlay() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        // Hold the real clock-sample request after upload has completed.
        transportA.holdCommands = ["clock_sample"]
        transportB.holdCommands = ["clock_sample"]
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "抢占中断组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        let playTask = Task { try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true) }
        await waitUntilTrue { transportA.heldCommands["clock_sample"]?.isEmpty == false }
        sessionA.connection.output.claim(.manual)
        transportA.releaseCommandReplies("clock_sample")
        transportB.releaseCommandReplies("clock_sample")

        do {
            try await playTask.value
            XCTFail("Expected the manual claim to abort play()")
        } catch BoardGroupCoordinator.GroupPlayError.aborted {
        }

        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertTrue(transportA.sentGroupStartAtUs.isEmpty, "the takeover must be caught before any group_start is sent")
        XCTAssertTrue(transportB.sentGroupStartAtUs.isEmpty)
        XCTAssertEqual(sessionA.connection.output.source, .manual, "the manual claim must not be paved over by a play() re-claim")
    }

    // MARK: - 4.3 stop() vs a concurrent play()

    /// 4.3: an unwaited `stop()` still mid-flight (its `stop_scroll` reply
    /// pending) must not clobber a `play()` for the *same* group started
    /// while it's in flight -- `stop()`'s per-member epoch guard must catch
    /// this and leave the new play alone.
    func testUnwaitedStopFollowedByPlaySucceeds() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        transportA.holdCommands = ["stop_scroll"]
        transportB.holdCommands = ["stop_scroll"]
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "并发停止组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "第一次", fps: 10, loop: true)
        XCTAssertTrue(coordinator.isPlaying)

        let stopTask = Task { await coordinator.stop(group: store.groups[0]) }
        await waitUntilTrue { transportA.heldCommands["stop_scroll"]?.isEmpty == false }

        let newerPlay = Task { try await coordinator.play(group: store.groups[0], text: "第二次", fps: 10, loop: true) }
        await waitUntilTrue { coordinator.isStarting && coordinator.startingGroupID == group.id }
        // The newer attempt has claimed its boards; release the stale stop
        // now, before awaiting playback, so the command channel never has
        // to escape through a request timeout.
        transportA.releaseCommandReplies("stop_scroll")
        transportB.releaseCommandReplies("stop_scroll")
        try await newerPlay.value
        await stopTask.value

        XCTAssertTrue(coordinator.isPlaying, "the second play must win over the stale, still-in-flight stop()")
        XCTAssertEqual(sessionA.connection.output.source, .group)
    }

    // MARK: - 4.4 preflight before state wipe

    /// 4.4: a failed second `play()` (text too wide for the wire limit) must
    /// leave the first, still-running play completely untouched -- the
    /// preflight (including `GroupScrollBitmap.build`) now runs before any of
    /// this coordinator's state is wiped.
    func testFailedSecondPlayWithTooWideTextLeavesFirstPlayRunning() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "过宽文字组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "第一次", fps: 10, loop: true)
        XCTAssertTrue(coordinator.isPlaying)
        let startsBefore = transportA.sentGroupStartAtUs.count

        let tooWideText = String(repeating: "宽", count: 1000) // far past GroupScrollBitmap.maxWidth (3093px)
        do {
            try await coordinator.play(group: store.groups[0], text: tooWideText, fps: 10, loop: true)
            XCTFail("Expected buildFailed for text exceeding the wire width limit")
        } catch BoardGroupCoordinator.GroupPlayError.buildFailed {
        }

        XCTAssertTrue(coordinator.isPlaying, "the first play must still be running after the failed second attempt")
        XCTAssertEqual(transportA.sentGroupStartAtUs.count, startsBefore, "no group_start from the failed second play")

        await coordinator.stop(group: store.groups[0])
        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertTrue(transportA.receivedStopScroll)
    }

    // MARK: - 4.7 updatePlayback switch-time ordering

    /// 4.7: `updatePlayback` must pick its switch time `T` *after* this
    /// pass's own clock sampling, not before it -- picking `T` up front (the
    /// pre-fix order, 9c12a20) means the sampling that follows can eat well
    /// past `T`, so the boards see a schedule already in their past.
    ///
    /// The original version of this test pinned each board's clock reply
    /// (`rxUs`/`txUs`) to a *fixed* baseline constant and compared the
    /// resulting `atUs` (phone uptime, dominated by that same huge absolute
    /// uptime constant, on the order of 1e11us on a machine that's been up
    /// for days) against a small elapsed-time value -- so the assertion held
    /// unconditionally regardless of ordering and the test passed on 9c12a20
    /// too. Instead, `GroupFakeTransport.clockUsesRealTime` makes each
    /// board's clock reply track real `DispatchTime.now()` at the moment the
    /// (possibly delayed) reply is generated, so the estimated clock offset
    /// against the coordinator's own real `nowUs()` is ~0 and `atUs` is
    /// directly comparable to real elapsed wall time.
    func testUpdatePlaybackPicksSwitchTimeAfterItsOwnSampling() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        transportA.clockUsesRealTime = true
        transportB.clockUsesRealTime = true
        _ = await connectedSession(sessions: sessions, identity: "AAAA", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "BBBB", transport: transportB)

        let group = store.create(name: "延迟采样组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))

        let baselineUs = Int64(DispatchTime.now().uptimeNanoseconds / 1_000)
        try await coordinator.play(group: store.groups[0], text: "AB", fps: 10, loop: true)
        XCTAssertEqual(transportA.sentGroupStartAtUs.count, 1)

        // Slow only this pass's own clock sampling (4 sequential samples per
        // board, boards run in parallel) by a known real amount -- not the
        // initial play() above, whose own group_start already went out.
        // 150ms * 4 samples = ~600ms of real wall time per board, well past
        // the 300ms switch-time margin.
        transportA.clockSampleReplyDelay = 0.15
        transportB.clockSampleReplyDelay = 0.15

        let beforeUpdateUs = Int64(DispatchTime.now().uptimeNanoseconds / 1_000) - baselineUs

        await coordinator.updatePlayback(group: store.groups[0], fps: 20, loop: nil)

        let atUsA = try XCTUnwrap(transportA.sentGroupStartAtUs.last) - baselineUs
        // Reasoning about 9c12a20's ordering (pick T, *then* sample): T would
        // be `nowUs() + max(300_000, 3 * worstRtt)` using the *stale*
        // estimator from the initial (undelayed) play() -- worstRtt ~= 0 --
        // so `atUs` would land around `beforeUpdateUs + 300_000`us, well
        // under `beforeUpdateUs + 500_000`. This fix's order (sample, *then*
        // pick T) makes `nowUs()` itself only run after ~600ms of real
        // sampling delay has already elapsed, so `atUs` lands well past it.
        XCTAssertGreaterThan(atUsA, beforeUpdateUs + 500_000,
                              "switch time must be chosen after this pass's own clock sampling, not before it")
    }

    func testSpeedIncreaseWithMixedClockRttsDoesNotFreezeFastBoard() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let clock = Counter(1_000_000)
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions, nowUs: { clock.next() })
        let fast = GroupFakeTransport()
        let slow = GroupFakeTransport()
        defer {
            fast.onClockSample = nil
            slow.onClockSample = nil
        }
        for transport in [fast, slow] {
            transport.caps.append("group_60fps")
            transport.onClockSample = {
                transport.clockRxUs = clock.peek()
                transport.clockTxUs = clock.peek()
            }
        }
        _ = await connectedSession(sessions: sessions, identity: "A", transport: fast)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: slow)
        let group = store.create(name: "Mixed RTT speed increase")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 1, loop: true)
        // The slow connection consumes 200 ms per exchange, with its board
        // receive/transmit midpoint on the same clock as the fast board.
        slow.onClockSample = {
            slow.clockRxUs = clock.peek() + 100_000
            slow.clockTxUs = slow.clockRxUs
            clock.advance(by: 200_000)
        }
        // Keep slow replies gated until the fast board has completed its
        // fresh burst. Advancing virtual time during every fast outbound
        // request would manufacture an asymmetric 200 ms fast RTT and a
        // false +100 ms clock offset, rather than model a fast connection.
        var fastSampleCount = 0
        fast.onClockSample = {
            fast.clockRxUs = clock.peek()
            fast.clockTxUs = clock.peek()
            fastSampleCount += 1
        }
        slow.holdCommands.insert("clock_sample")
        var fastArrival: (atUs: Int64, nowUs: Int64)?
        fast.onGroupStart = { atUs in fastArrival = (atUs, clock.peek()) }
        let update = Task { await coordinator.updatePlayback(group: store.groups[0], fps: 60, loop: nil) }
        await waitUntilTrue {
            fastSampleCount == 4 && slow.heldCommands["clock_sample"]?.isEmpty == false
        }
        slow.releaseCommandReplies("clock_sample")
        await update.value

        let arrival = try XCTUnwrap(fastArrival)
        XCTAssertLessThanOrEqual(arrival.atUs, arrival.nowUs,
                                 "a fast board must advance immediately, without holding until the slow board's RTT margin")
        XCTAssertEqual(fast.sentGroupStartIntervalMs.last, 17)
        XCTAssertEqual(slow.sentGroupStartIntervalMs.last, 17)
        await coordinator.stop(group: store.groups[0])
    }

    // MARK: - Cross-group stop / overlapping play / resume rejection (reviewer fixes)

    /// Reviewer fix: a `stop()` for G1={A,B,C} whose `stop_scroll` reply from
    /// A is still in flight when G2={A,D} starts (reusing A) must not
    /// abandon B and C -- `stop()`'s epoch guard used to `return` out of its
    /// *whole* loop the instant the epoch moved on (9c12a20 and this branch
    /// before the `claimedBoardIDs` fix), silently leaving B and C
    /// `.group`-owned forever with no `stop_scroll` ever sent and no control
    /// able to reach them. B and C are never claimed by G2, so they must
    /// still be stopped and released; only A -- which G2 legitimately
    /// claimed (and which reuses A's *same* lease token, since `claim(.group)`
    /// on a board whose source is already `.group` returns the current
    /// token) -- must be left alone by the stale `stop()`.
    func testCrossGroupStopLeavesUnclaimedSiblingsStopped() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        let transportC = GroupFakeTransport()
        let transportD = GroupFakeTransport()
        transportA.holdCommands = ["stop_scroll"]
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        let sessionC = await connectedSession(sessions: sessions, identity: "C", transport: transportC)
        _ = await connectedSession(sessions: sessions, identity: "D", transport: transportD)

        let group1 = store.create(name: "组一")
        try store.addMember(groupID: group1.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group1.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        try store.addMember(groupID: group1.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("C"), displayName: "C"))
        let group2 = store.create(name: "组二")
        try store.addMember(groupID: group2.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group2.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("D"), displayName: "D"))

        try await coordinator.play(group: store.groups.first { $0.id == group1.id }!, text: "组一", fps: 10, loop: true)
        XCTAssertTrue(coordinator.isPlaying)

        let stopTask = Task { await coordinator.stop(group: store.groups.first { $0.id == group1.id }!) }
        await waitUntilTrue { transportA.heldCommands["stop_scroll"]?.isEmpty == false }

        let newerPlay = Task {
            try await coordinator.play(group: store.groups.first { $0.id == group2.id }!, text: "组二", fps: 10, loop: true)
        }
        await waitUntilTrue { coordinator.isStarting && coordinator.startingGroupID == group2.id }
        transportA.releaseCommandReplies("stop_scroll")
        try await newerPlay.value
        await stopTask.value

        XCTAssertTrue(transportB.receivedStopScroll, "B must still be stopped despite the cross-group race")
        XCTAssertTrue(transportC.receivedStopScroll, "C must still be stopped despite the cross-group race")
        XCTAssertNotEqual(sessionB.connection.output.source, .group)
        XCTAssertNotEqual(sessionC.connection.output.source, .group)

        XCTAssertTrue(coordinator.isPlaying)
        XCTAssertEqual(coordinator.activeGroupID, group2.id, "G2 must have taken over and be playing")
        XCTAssertEqual(sessionA.connection.output.source, .group, "A must remain G2's, never invalidated by the stale stop()")
    }

    /// Reviewer fix: a stale `play()`'s `catch` block must only clear
    /// `isStarting`/`startingGroupID` under its *own* epoch. Pre-fix, it
    /// cleared them unconditionally -- so a first play (aborted here by a
    /// manual claim stealing one of its boards) finishing its failure
    /// handling *after* a second, unrelated play (disjoint boards, a
    /// different group) has already begun its own `isStarting` phase would
    /// wipe out the second play's still-in-flight upload spinner state.
    func testStalePlayAbortDoesNotClearNewerPlaysIsStarting() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        transportA.holdCommands = ["clock_sample"]
        transportB.holdCommands = ["clock_sample"]
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let transportC = GroupFakeTransport()
        let transportD = GroupFakeTransport()
        transportC.holdCommands = ["clock_sample"]
        transportD.holdCommands = ["clock_sample"]
        _ = await connectedSession(sessions: sessions, identity: "C", transport: transportC)
        _ = await connectedSession(sessions: sessions, identity: "D", transport: transportD)

        let group1 = store.create(name: "第一组")
        try store.addMember(groupID: group1.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group1.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        let group2 = store.create(name: "第二组")
        try store.addMember(groupID: group2.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("C"), displayName: "C"))
        try store.addMember(groupID: group2.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("D"), displayName: "D"))

        let playTask1 = Task {
            try await coordinator.play(group: store.groups.first { $0.id == group1.id }!, text: "第一次", fps: 10, loop: true)
        }
        await waitUntilTrue { transportA.heldCommands["clock_sample"]?.isEmpty == false }
        // Forces play1 to abort at its next `stillValid()` check (after its
        // own clock-sampling phase finishes), the same technique
        // `testManualClaimBetweenUploadAndClockSamplingAbortsPlay` uses.
        sessionA.connection.output.claim(.manual)

        let playTask2 = Task {
            try await coordinator.play(group: store.groups.first { $0.id == group2.id }!, text: "第二次", fps: 10, loop: true)
        }
        // Wait until play2 has become the coordinator's active isStarting
        // attempt (and so has already bumped `playEpoch` past play1's own)
        // before letting play1's abort run.
        await waitUntilTrue { coordinator.startingGroupID == group2.id && transportC.heldCommands["clock_sample"]?.isEmpty == false }
        transportA.releaseCommandReplies("clock_sample")
        transportB.releaseCommandReplies("clock_sample")

        do {
            try await playTask1.value
            XCTFail("Expected the manual claim to abort play1")
        } catch BoardGroupCoordinator.GroupPlayError.aborted {
        }

        // play1's own stale abort must not have cleared play2's
        // still-in-flight isStarting/startingGroupID.
        XCTAssertTrue(coordinator.isStarting)
        XCTAssertEqual(coordinator.startingGroupID, group2.id)

        transportC.releaseCommandReplies("clock_sample")
        transportD.releaseCommandReplies("clock_sample")
        try await playTask2.value
        XCTAssertTrue(coordinator.isPlaying)
        XCTAssertEqual(coordinator.activeGroupID, group2.id)
        XCTAssertFalse(coordinator.isStarting)
    }

    /// Reviewer fix: `resumeCore` must treat a rejected `group_start` reply
    /// (every participant rejects) exactly like `updatePlayback` already
    /// does -- staying paused rather than flipping to playing when nothing
    /// on the wire actually accepted the new anchor. 9c12a20 never checked
    /// `reply.ok` here at all.
    func testResumeStaysPausedWhenEveryBoardRejectsGroupStart() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "拒绝恢复组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: Self.longScrollText, fps: 10, loop: true)
        await coordinator.pause(group: store.groups[0])
        XCTAssertTrue(coordinator.isPaused)
        let pausedFrame = coordinator.pausedFrame

        transportA.rejectGroupStart = true
        transportB.rejectGroupStart = true

        await coordinator.resume(group: store.groups[0])

        XCTAssertTrue(coordinator.isPaused, "every board rejecting group_start must leave the group paused")
        XCTAssertFalse(coordinator.isPlaying)
        XCTAssertEqual(coordinator.pausedFrame, pausedFrame, "pausedFrame must be untouched by the rejected resume")
    }

    // MARK: - Deletion / cleanup

    /// Covers the `BoardGroupListView` "delete-while-playing" fix: stopping a
    /// group before removing it from the store must actually release every
    /// member's output lease, not just clear the coordinator's own state --
    /// a board still claiming `.group` after the group it belonged to is
    /// gone would be stuck unable to accept any other single-board action.
    func testStopThenRemoveFromStoreReleasesEveryBoard() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "删除组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)
        XCTAssertTrue(coordinator.isPlaying)
        XCTAssertEqual(sessionA.connection.output.source, .group)
        XCTAssertEqual(sessionB.connection.output.source, .group)

        let groupToDelete = store.groups[0]
        await coordinator.stop(group: groupToDelete)
        store.remove(id: groupToDelete.id)

        XCTAssertTrue(transportA.receivedStopScroll)
        XCTAssertTrue(transportB.receivedStopScroll)
        XCTAssertNotEqual(sessionA.connection.output.source, .group)
        XCTAssertNotEqual(sessionB.connection.output.source, .group)
        XCTAssertTrue(store.groups.isEmpty)
    }

    // MARK: - R6b/R6a/R6e/F4/F11 (group timeline rejoin)

    /// R6b: a member whose upload content the coordinator already recorded
    /// AND whose live `GET_SCROLL_META` still agrees is rejoined with no
    /// bitmap re-upload — only clock samples + one `group_start`.
    func testRejoinSkipsUploadWhenBoardStillHoldsTheContent() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        _ = sessionA

        let group = store.create(name: "跳过上传组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)
        let timelineId = try XCTUnwrap(coordinator.debugTimelineId)
        let frameCount = try XCTUnwrap(coordinator.playbackSnapshot?.frameCount)
        XCTAssertEqual(transportB.blobBeginCount, 1, "original play uploaded once")

        // B reconnects with a new connection generation but the SAME boot
        // (default bootId), and its firmware still reports it holding the
        // exact content this coordinator uploaded.
        let newTransportB = GroupFakeTransport()
        newTransportB.boardUUID = FakeBoardIdentity.uuid("B")
        newTransportB.scrollMeta = [
            "ok": true, "groupTimed": true, "firmwareScrollActive": true, "uploadComplete": true,
            "scrollTimelineId": timelineId, "frameCount": frameCount,
        ]
        _ = await sessionB.connection.connect(using: newTransportB)

        await coordinator.debugRejoinReconnectedNow()

        XCTAssertEqual(newTransportB.scrollMetaRequestCount, 1, "the meta must be checked before deciding to skip")
        XCTAssertEqual(newTransportB.blobBeginCount, 0, "matching content must never be re-uploaded")
        XCTAssertEqual(newTransportB.sentGroupStartAtUs.count, 1, "the board is still rejoined with a group_start")
        XCTAssertEqual(sessionB.connection.output.source, .group)
    }

    func testRejectedReanchorDemotesAndReuploadsParticipant() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: UserDefaults(suiteName: "grp.\(UUID())")!)
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        let group = store.create(name: "重锚拒绝组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        try await coordinator.play(group: store.groups[0], text: "重锚", fps: 10, loop: true)
        let uploadsBefore = transportB.blobBeginCount
        transportB.rejectGroupStart = true

        await coordinator.debugReanchorNow()

        XCTAssertGreaterThan(transportB.blobBeginCount, uploadsBefore,
                             "a rejected survivor is demoted so the same pass re-uploads its timeline")
        XCTAssertFalse(coordinator.isLiveParticipant(store.groups[0].members[1]))
    }

    func testAllMembersOfflineKeepsPlaybackAndExposesWarningFlag() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: UserDefaults(suiteName: "grp.\(UUID())")!)
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        let group = store.create(name: "全离线组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        try await coordinator.play(group: store.groups[0], text: "离线", fps: 10, loop: true)

        sessionA.connection.disconnect()
        sessionB.connection.disconnect()
        await waitUntil {
            sessionA.connection.connectionState != .connected && sessionB.connection.connectionState != .connected
        }
        await coordinator.debugRejoinReconnectedNow()

        XCTAssertTrue(coordinator.allMembersOffline)
        XCTAssertTrue(coordinator.isPlaying)
        XCTAssertTrue(coordinator.debugHasReanchorTask)
    }

    /// F11: a board whose clock reads a small uptime (just rebooted) while
    /// the group's own anchor is from long before must still receive a
    /// non-negative `atUs` — `rolledForward` keeps the rejoin's sent anchor
    /// inside the board's own uptime without ever touching `currentAnchor`.
    func testRejoinOfRebootedBoardSendsNonNegativeAtUs() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let counter = Counter()
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions, nowUs: { counter.next() })

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        transportA.clockRxUs = 1_000
        transportA.clockTxUs = 1_200
        transportB.clockRxUs = 1_000
        transportB.clockTxUs = 1_200
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        _ = sessionA

        let group = store.create(name: "重启组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)

        // Fast-forward the phone's own clock far past the anchor's small
        // `phoneUs`, simulating real time elapsing while B was rebooted.
        for _ in 0..<1_000_000 { _ = counter.next() }

        // B reboots: new bootId (discards its old estimator), and its clock
        // now reads a tiny uptime -- nowhere near the phone's current time.
        let newTransportB = GroupFakeTransport()
        newTransportB.boardUUID = FakeBoardIdentity.uuid("B")
        newTransportB.bootId = "rebooted-boot"
        newTransportB.clockRxUs = 50
        newTransportB.clockTxUs = 60
        _ = await sessionB.connection.connect(using: newTransportB)

        await coordinator.debugReanchorNow()

        let atUs = try XCTUnwrap(newTransportB.sentGroupStartAtUs.last)
        XCTAssertGreaterThanOrEqual(atUs, 0, "a rolled-forward anchor must never map to a negative atUs")
    }

    /// R6a: a reconnected member is rejoined by `debugRejoinReconnectedNow`
    /// (the 1s cheap tick's own body) without waiting for the 30s full
    /// re-anchor pass.
    func testDebugRejoinReconnectedNowRejoinsWithoutFullReanchor() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        _ = sessionA

        let group = store.create(name: "快速重连组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)

        let newTransportB = GroupFakeTransport()
        newTransportB.boardUUID = FakeBoardIdentity.uuid("B")
        _ = await sessionB.connection.connect(using: newTransportB)

        await coordinator.debugRejoinReconnectedNow()

        XCTAssertEqual(newTransportB.sentGroupStartAtUs.count, 1,
                       "the reconnected board is rejoined immediately, without the 30s loop")
        XCTAssertEqual(sessionB.connection.output.source, .group)
    }

    /// R6e: the instant something else takes over a participant's output
    /// (before any re-anchor pass even runs), it's recorded as evicted --
    /// so a disconnect/reconnect right afterwards must never rejoin it back
    /// and steal it from whatever now owns it.
    func testTakeoverThenReconnectIsNeverRejoined() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)
        _ = sessionA

        let group = store.create(name: "接管组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)
        XCTAssertEqual(sessionB.connection.output.source, .group)

        // Something else takes B over -- the R6e handler fires synchronously
        // right here, before any reanchor/rejoin pass ever runs.
        sessionB.connection.output.begin(.text)
        XCTAssertEqual(sessionB.connection.output.source, .text)

        // B then drops and reconnects, as if the takeover's own feature let
        // it disconnect.
        let newTransportB = GroupFakeTransport()
        newTransportB.boardUUID = FakeBoardIdentity.uuid("B")
        _ = await sessionB.connection.connect(using: newTransportB)

        await coordinator.debugReanchorNow()
        await coordinator.debugRejoinReconnectedNow()

        XCTAssertTrue(newTransportB.sentGroupStartAtUs.isEmpty, "an evicted board must never be rejoined")
        XCTAssertNotEqual(sessionB.connection.output.source, .group)
    }

    /// F4: a live speed change while a group is playing must never send a
    /// `group_start` whose `atUs` is in the future relative to when the
    /// board actually applies it -- firmware applies a `group_start` on
    /// receipt and holds `startFrame` until `atUs`, so a future `atUs`
    /// would freeze a playing board instead of switching smoothly.
    func testUpdatePlaybackNeverSendsAFutureAtUs() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        // Board clock == phone clock (offset ~= 0), so `atUs` can be
        // compared directly against the phone's own real elapsed time.
        transportA.clockUsesRealTime = true
        transportB.clockUsesRealTime = true
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "变速组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)
        // `play()` anchors ~400 ms ahead; before that the boards are still
        // holding frame 0 and a speed change correctly keeps that start time.
        // This test is about a group that is already scrolling.
        try await Task.sleep(for: .milliseconds(600))

        await coordinator.updatePlayback(group: store.groups[0], fps: 30, loop: nil)

        let nowUsAfter = Int64(DispatchTime.now().uptimeNanoseconds / 1_000)
        let atUsA = try XCTUnwrap(transportA.sentGroupStartAtUs.last)
        let atUsB = try XCTUnwrap(transportB.sentGroupStartAtUs.last)
        // Generous tolerance for the real time elapsed while the test itself
        // ran -- the point is that `atUs` never lands meaningfully ahead of
        // "now", never a check for exact equality.
        XCTAssertLessThanOrEqual(atUsA, nowUsAfter + 5_000)
        XCTAssertLessThanOrEqual(atUsB, nowUsAfter + 5_000)
    }

    /// B5: a re-sync (re-anchor) of a stitch that already plays is dated at
    /// or before now, never ahead. The firmware shows `startFrame` at once
    /// and holds it until a future `atUs`, so a lead (like the ~400 ms of a
    /// fresh start) would make every board jump ahead and freeze. The anchor
    /// it sends is the frame the boards show now, rolled back to a boundary.
    func testReSyncOfAPlayingStitchIsNeverDatedInTheFutureAndKeepsTheFrame() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let a = GroupFakeTransport(), b = GroupFakeTransport()
        a.clockUsesRealTime = true
        b.clockUsesRealTime = true
        _ = await connectedSession(sessions: sessions, identity: "A", transport: a)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: b)
        let group = store.create(name: "Re-sync")
        for id in ["A", "B"] {
            try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
        }
        try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)
        try await Task.sleep(for: .milliseconds(700)) // past the fresh start's lead
        let before = a.sentGroupStartAtUs.count

        await coordinator.debugReanchorNow()

        XCTAssertGreaterThan(a.sentGroupStartAtUs.count, before, "the re-sync sent a group_start")
        let now = Int64(DispatchTime.now().uptimeNanoseconds / 1_000)
        for transport in [a, b] {
            XCTAssertLessThanOrEqual(try XCTUnwrap(transport.sentGroupStartAtUs.last), now + 5_000,
                                     "a playing board is never sent a future start")
        }
        let frame = try XCTUnwrap(coordinator.currentFrame())
        let sent = try XCTUnwrap(a.sentGroupStartFrames.last)
        XCTAssertLessThanOrEqual(abs(frame - sent), 2, "the anchor is the frame the boards show now")
    }

    // MARK: - GroupPreviewPolicy integration (draft-preview-never-free-runs fix)

    /// After `stop()`, `playbackSnapshot` must be gone -- a preview reading
    /// it and feeding `GroupPreviewPolicy.mode` must land on `.layoutStill`
    /// (with a draft still typed) rather than keep animating a group that
    /// no longer plays.
    func testStopClearsPlaybackSnapshotAndPolicyGivesDark() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "预览停止组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)
        XCTAssertNotNil(coordinator.playbackSnapshot)

        await coordinator.stop(group: store.groups[0])

        XCTAssertNil(coordinator.playbackSnapshot)
        let mode = GroupPreviewPolicy.mode(
            snapshotGroupID: coordinator.playbackSnapshot?.groupID, groupID: group.id,
            isPaused: coordinator.isPaused
        )
        XCTAssertEqual(mode, .dark)
    }

    /// Same invariant across `markSupersededByControl()` (a face/button
    /// applied to a participant while its group plays) -- the preview must
    /// stop treating the group as playing the instant the coordinator does.
    func testMarkSupersededByControlClearsPlaybackSnapshotAndPolicyGivesDark() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        _ = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        _ = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "预览接管组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)
        XCTAssertNotNil(coordinator.playbackSnapshot)

        coordinator.markSupersededByControl()

        XCTAssertNil(coordinator.playbackSnapshot)
        let mode = GroupPreviewPolicy.mode(
            snapshotGroupID: coordinator.playbackSnapshot?.groupID, groupID: group.id,
            isPaused: coordinator.isPaused
        )
        XCTAssertEqual(mode, .dark)
    }

    /// `isLiveParticipant` must track live membership precisely: a board
    /// whose connection generation changes (disconnect/reconnect) drops out
    /// until rejoined, while an untouched sibling stays live throughout.
    func testDisconnectedMemberIsNotLiveParticipantWhileOthersStayLive() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)

        let transportA = GroupFakeTransport()
        let transportB = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: transportA)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: transportB)

        let group = store.create(name: "在线判定组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))

        try await coordinator.play(group: store.groups[0], text: "测试", fps: 10, loop: true)
        XCTAssertTrue(coordinator.isLiveParticipant(store.groups[0].members[0]))
        XCTAssertTrue(coordinator.isLiveParticipant(store.groups[0].members[1]))

        sessionB.connection.disconnect()

        XCTAssertFalse(coordinator.isLiveParticipant(store.groups[0].members[1]),
                       "a disconnected member must not read as a live participant")
        XCTAssertTrue(coordinator.isLiveParticipant(store.groups[0].members[0]),
                      "an untouched sibling stays a live participant")
        XCTAssertEqual(sessionA.connection.output.source, .group)
    }
}

// MARK: - Fake transport

/// A `RinaTransport` fake that replies to board-group commands (`get_info`,
/// `clock_sample`, `identify`, `group_start`) and `scroll_bitmap` blob
/// uploads by inspecting the decoded `cmd`/frame type, unlike
/// `FakeRinaTransport`'s single fixed `commandReply` for every `CMD`.
@MainActor
private final class GroupFakeTransport: RinaTransport {
    let kind: TransportKind = .bluetooth
    let preferredChunkBytes = 512
    var bootId = "aaaaaaaa"
    var caps = ["identify", "clock_sample", "scroll_view", "group_start"]
    /// The uuid this fake board reports in `get_info`.
    var boardUUID = UUID().uuidString
    var clockRxUs: Int64 = 1_000
    var clockTxUs: Int64 = 1_200
    /// When set, `clock_sample` ignores `clockRxUs`/`clockTxUs` and instead
    /// stamps both `rxUs`/`txUs` with real `DispatchTime.now()` at the
    /// moment the (possibly delayed) reply payload is actually generated --
    /// i.e. board clock == phone clock (offset ~=0), so a caller using the
    /// coordinator's own real `nowUs()` can compare `atUs` directly against
    /// real elapsed wall time instead of it being dominated by a pinned
    /// constant.
    var clockUsesRealTime = false
    var onClockSample: (() -> Void)?
    var onGroupStart: ((Int64) -> Void)?
    /// Per-`cmd`-name reply delay, so a burst test can keep one slot of the
    /// command pump busy without delaying every reply.
    var cmdReplyDelay: [String: TimeInterval] = [:]
    var clockSampleReplyDelay: TimeInterval = 0
    var holdCommands: Set<String> = []
    private(set) var heldCommands: [String: [RinaLinkFrame]] = [:]

    func releaseCommandReplies(_ name: String) {
        holdCommands.remove(name)
        let requests = heldCommands.removeValue(forKey: name) ?? []
        for request in requests { emitReply(request, payload: replyPayload(for: request)) }
    }
    /// B3: makes `BLOB_BEGIN` reply with undecodable JSON, so
    /// `uploadGroupScrollBitmap` throws for this board's upload without
    /// needing a timeout.
    var failBlobBegin = false
    /// 4.1: makes this board reply `{"ok": false}` to `group_start`, the
    /// same shape firmware sends when it rejects the requested `intervalMs`
    /// (still recorded in `sentGroupStartAtUs`/`sentGroupStartIntervalMs` --
    /// the point is that the reply itself, not the send, is rejected).
    var rejectGroupStart = false
    var rejectStopScroll = false
    /// R14 residue: makes this board's holding `scroll_seek` (what a group
    /// pause sends) reply undecodable, same shape `failBlobBegin` uses, so a
    /// pause fan-out send fails for this board without needing a timeout.
    var failHoldSeek = false
    /// Extra `renderer` fields for `get_status` (e.g. a scroll still running).
    var statusRenderer: [String: Any] = [:]
    /// Delays every `get_status` reply.
    var statusReplyDelay: TimeInterval = 0
    /// `GET_SCROLL_META` reply; `nil` replies with an empty meta.
    var scrollMeta: [String: Any]?
    var scrollMetaReplyDelay: TimeInterval = 0
    /// One entry per `GET_SCROLL_META` request this board received.
    private(set) var scrollMetaRequestCount = 0
    private(set) var blobBeginCount = 0
    private(set) var sentGroupStartAtUs: [Int64] = []
    private(set) var sentGroupStartIntervalMs: [Int] = []
    private(set) var sentGroupStartFrames: [Int] = []
    private(set) var sentGroupStartLoops: [Bool] = []
    private(set) var lastBlobBeginMeta: [String: Any]?
    /// The bitmap bytes received by the chunks since the last `BLOB_BEGIN`.
    private(set) var lastBlobBytes = Data()
    private(set) var receivedStopScroll = false
    /// B3: the `restoreAuto` field of every `stop_scroll` received (`nil` = field left out).
    private(set) var stopScrollRestoreAuto: [Bool?] = []
    /// One entry per `pause_scroll` this board received.
    private(set) var receivedPauseScrollCount = 0
    /// One entry per `scroll_seek{frameIndex}` this board received, in order.
    private(set) var sentScrollSeekFrames: [Int] = []
    /// The same seeks with the `viewportX` and `hold` they carried.
    private(set) var sentScrollSeeks: [(frame: Int, viewportX: Int?, hold: Bool)] = []
    /// The `viewportX` of every `group_start` received (nil: field left out).
    private(set) var sentGroupStartViewportXs: [Int?] = []
    /// Every `cmd` name received, in order.
    private(set) var receivedCmdNames: [String] = []

    private let decoder = RinaLinkDecoder()
    private var stateContinuation: AsyncStream<TransportState>.Continuation?
    private var incomingContinuation: AsyncStream<Data>.Continuation?

    func stateStream() -> AsyncStream<TransportState> { AsyncStream { stateContinuation = $0 } }
    func incomingStream() -> AsyncStream<Data> { AsyncStream { incomingContinuation = $0 } }
    func connect() async throws { stateContinuation?.yield(.connected) }
    func disconnect() { stateContinuation?.yield(.disconnected) }

    func send(_ data: Data) async throws {
        for request in decoder.feed(data) {
            if request.type == RinaLinkMessageType.getScrollMeta.rawValue {
                scrollMetaRequestCount += 1
            }
            if request.type == RinaLinkMessageType.cmd.rawValue,
               let object = try? JSONSerialization.jsonObject(with: request.payload) as? [String: Any],
               let name = object["cmd"] as? String, holdCommands.contains(name) {
                heldCommands[name, default: []].append(request)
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

    private func delay(for request: RinaLinkFrame) -> TimeInterval {
        if request.type == RinaLinkMessageType.getScrollMeta.rawValue { return scrollMetaReplyDelay }
        if request.type == RinaLinkMessageType.getStatus.rawValue { return statusReplyDelay }
        guard request.type == RinaLinkMessageType.cmd.rawValue,
              let object = try? JSONSerialization.jsonObject(with: request.payload) as? [String: Any],
              let cmd = object["cmd"] as? String else { return 0 }
        if cmd == "clock_sample" { return clockSampleReplyDelay }
        return cmdReplyDelay[cmd] ?? 0
    }

    private func emitReply(_ request: RinaLinkFrame, payload: Data) {
        incomingContinuation?.yield(try! RinaLinkEncoder.encode(
            RinaLinkFrame(type: request.type | 0x80, seq: request.seq, flags: 0, payload: payload)
        ))
    }

    private func replyPayload(for request: RinaLinkFrame) -> Data {
        switch RinaLinkMessageType(rawValue: request.type) {
        case .getStatus:
            let wifi: [String: Any] = ["ip": "192.168.4.1"]
            let renderer = statusRenderer.merging(["mode": "manual"]) { current, _ in current }
            let object: [String: Any] = ["ok": true, "renderer": renderer, "power": [:], "wifi": wifi]
            return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        case .getPreviewSync:
            return (try? JSONSerialization.data(withJSONObject: ["ok": true, "mode": "manual"])) ?? Data()
        case .getFrame:
            return PackedFrame().data
        case .getScrollMeta:
            return (try? JSONSerialization.data(withJSONObject: scrollMeta ?? ["ok": true])) ?? Data()
        case .blobBegin:
            blobBeginCount += 1
            if let object = try? JSONSerialization.jsonObject(with: request.payload) as? [String: Any] {
                lastBlobBeginMeta = object
            }
            lastBlobBytes = Data()
            if failBlobBegin { return Data("not json".utf8) }
            return Data(#"{"ok":true,"offset":0,"chunkMax":512}"#.utf8)
        case .blobChunk:
            lastBlobBytes.append(request.payload.dropFirst(4))
            let offset = request.payload.prefix(4).withUnsafeBytes { $0.load(as: UInt32.self) }
            let newOffset = Int(offset) + max(0, request.payload.count - 4)
            return (try? JSONSerialization.data(withJSONObject: ["ok": true, "offset": newOffset])) ?? Data()
        case .blobEnd:
            return ScrollBlobReply.endPayload(forBegin: lastBlobBeginMeta)
        case .cmd:
            guard let object = try? JSONSerialization.jsonObject(with: request.payload) as? [String: Any],
                  let cmd = object["cmd"] as? String else {
                return Data(#"{"ok":true}"#.utf8)
            }
            receivedCmdNames.append(cmd)
            switch cmd {
            case "get_info":
                return (try? JSONSerialization.data(withJSONObject: ["ok": true, "proto": 1, "bootId": bootId, "caps": caps, "uuid": boardUUID])) ?? Data()
            case "clock_sample":
                onClockSample?()
                let rx: Int64
                let tx: Int64
                if clockUsesRealTime {
                    let now = Int64(DispatchTime.now().uptimeNanoseconds / 1_000)
                    rx = now
                    tx = now
                } else {
                    rx = clockRxUs
                    tx = clockTxUs
                }
                return (try? JSONSerialization.data(withJSONObject: ["ok": true, "rxUs": rx, "txUs": tx, "bootId": bootId])) ?? Data()
            case "group_start":
                sentGroupStartViewportXs.append(object["viewportX"] as? Int)
                if let atUs = object["atUs"] as? NSNumber { onGroupStart?(atUs.int64Value) }
                if let atUs = object["atUs"] as? NSNumber { sentGroupStartAtUs.append(atUs.int64Value) }
                if let intervalMs = object["intervalMs"] as? NSNumber { sentGroupStartIntervalMs.append(intervalMs.intValue) }
                sentGroupStartFrames.append(object["startFrame"] as? Int ?? 0)
                sentGroupStartLoops.append(object["loop"] as? Bool ?? false)
                if rejectGroupStart {
                    return (try? JSONSerialization.data(withJSONObject: ["ok": false])) ?? Data()
                }
                return (try? JSONSerialization.data(withJSONObject: ["ok": true, "nowUs": 0, "frameCount": 10])) ?? Data()
            case "identify":
                return (try? JSONSerialization.data(withJSONObject: [
                    "ok": true, "shown": true, "number": object["number"] ?? 1, "ttlMs": object["ttlMs"] ?? 5000,
                ])) ?? Data()
            case "stop_scroll":
                receivedStopScroll = true
                stopScrollRestoreAuto.append(object["restoreAuto"] as? Bool)
                if rejectStopScroll { return Data(#"{"ok":false}"#.utf8) }
                // Like the firmware: the scroll is gone from the next status.
                statusRenderer.removeValue(forKey: "firmwareScrollActive")
                statusRenderer.removeValue(forKey: "scrollFrameCount")
                return Data(#"{"ok":true}"#.utf8)
            case "pause_scroll":
                receivedPauseScrollCount += 1
                return Data(#"{"ok":true}"#.utf8)
            case "scroll_seek":
                sentScrollSeekFrames.append(object["frameIndex"] as? Int ?? -1)
                let hold = object["hold"] as? Bool ?? false
                sentScrollSeeks.append((object["frameIndex"] as? Int ?? -1, object["viewportX"] as? Int, hold))
                if hold, failHoldSeek { return Data("not json".utf8) }
                return Data(#"{"ok":true}"#.utf8)
            default:
                return Data(#"{"ok":true}"#.utf8)
            }
        default:
            return Data(#"{"ok":true}"#.utf8)
        }
    }
}


// MARK: - Two stitched sets after a relaunch

extension BoardGroupCoordinatorTests {
    /// Both sets keep scrolling on their boards while the app is away. A relaunched
    /// pool takes each one back through its own engine, without a re-upload.
    func testBothOrphanedStitchedSetsAreTakenOverAfterARelaunch() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let first = BoardGroupPlayback(store: store, sessions: sessions)
        var transports: [String: GroupFakeTransport] = [:]
        for id in ["A", "B", "C", "D", "E"] {
            let transport = GroupFakeTransport()
            transports[id] = transport
            _ = await connectedSession(sessions: sessions, identity: id, transport: transport)
        }
        func makeGroup(_ name: String, _ ids: [String]) throws -> BoardGroup {
            let group = store.create(name: name)
            for id in ids { try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id)) }
            return store.groups.first { $0.id == group.id }!
        }
        let one = try makeGroup("一", ["A", "B", "C"])
        let two = try makeGroup("二", ["D", "E"])
        try await first.play(group: one, text: "接管", fps: 10, loop: true)
        try await first.play(group: two, text: "接管", fps: 10, loop: true)
        for (group, ids) in [(one, ["A", "B", "C"]), (two, ["D", "E"])] {
            let frameCount = try XCTUnwrap(first.engine(for: group.id).playbackSnapshot?.frameCount)
            let timelineId = try XCTUnwrap(transports[ids[0]]!.lastBlobBeginMeta?["timelineId"] as? String)
            for id in ids {
                transports[id]!.scrollMeta = [
                    "ok": true, "scrollTimelineId": timelineId, "hasSourceText": true, "sourceText": "接管",
                    "frameCount": frameCount, "frameIndex": 5, "scrollIntervalMs": 100,
                    "firmwareScrollActive": true, "firmwareScrollPaused": false, "scrollLoop": true, "groupTimed": true,
                ]
            }
        }
        let uploads = transports.mapValues(\.blobBeginCount)
        let relaunched = BoardGroupPlayback(store: store, sessions: sessions)

        let adoptedOne = await relaunched.adoptRunningScrollIfNeeded(group: one, loop: true)
        let adoptedTwo = await relaunched.adoptRunningScrollIfNeeded(group: two, loop: true)

        XCTAssertTrue(adoptedOne)
        XCTAssertTrue(adoptedTwo)
        XCTAssertTrue(relaunched.isActive(one.id))
        XCTAssertTrue(relaunched.isActive(two.id))
        XCTAssertEqual(transports.mapValues(\.blobBeginCount), uploads, "adoption must not re-upload")
    }
}

// MARK: - Static text on a group

/// Two stitched boards a gap of 10 apart (virtual width 54, home frame 54):
/// static text holds every board on one frame, each with its own left edge.
extension BoardGroupCoordinatorTests {
    private static let staticGroupText = String(repeating: "你好世界，这是分步测试文字。", count: 3)
    private static let gap = BoardGroup.defaultGap
    private var layoutEdges: [Int] { [0, MatrixGeometry.cols + Self.gap] }
    private var gaplessEdges: [Int] { [0, MatrixGeometry.cols] }

    @MainActor private struct StaticGroupRig {
        let sessions: BoardSessionStore
        let store: BoardGroupStore
        let coordinator: BoardGroupCoordinator
        let a: GroupFakeTransport
        let b: GroupFakeTransport
        let sessionA: BoardSession
        let sessionB: BoardSession
        var group: BoardGroup { store.groups[0] }
        var transports: [GroupFakeTransport] { [a, b] }
    }

    private func staticGroupRig(mirror: Bool = false) async throws -> StaticGroupRig {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let a = GroupFakeTransport()
        let b = GroupFakeTransport()
        let sessionA = await connectedSession(sessions: sessions, identity: "A", transport: a)
        let sessionB = await connectedSession(sessions: sessions, identity: "B", transport: b)
        let group = store.create(name: "静态文字组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("A"), displayName: "A"))
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("B"), displayName: "B"))
        if mirror { store.setMode(id: group.id, mode: .mirror) }
        return StaticGroupRig(sessions: sessions, store: store, coordinator: coordinator, a: a, b: b,
                              sessionA: sessionA, sessionB: sessionB)
    }

    private func playStatic(_ rig: StaticGroupRig, ignoringGaps: Bool = true) async throws {
        try await rig.coordinator.play(group: rig.group, text: Self.staticGroupText, fps: 10, loop: true,
                                       display: .staticText(ignoringGaps: ignoringGaps))
    }

    /// The last `scroll_seek` of each board: frame, left edge and hold.
    private func lastSeeks(_ rig: StaticGroupRig) throws -> [(frame: Int, viewportX: Int?, hold: Bool)] {
        try rig.transports.map { try XCTUnwrap($0.sentScrollSeeks.last) }
    }

    private func assertHeld(_ rig: StaticGroupRig, frame: Int, edges: [Int],
                            file: StaticString = #filePath, line: UInt = #line) throws {
        let seeks = try lastSeeks(rig)
        XCTAssertEqual(seeks.map(\.frame), [frame, frame], file: file, line: line)
        XCTAssertEqual(seeks.map(\.viewportX), edges.map { Optional($0) }, file: file, line: line)
        XCTAssertTrue(seeks.allSatisfy(\.hold), file: file, line: line)
        XCTAssertEqual(rig.coordinator.pausedFrame, frame, file: file, line: line)
        XCTAssertTrue(rig.coordinator.isPaused, file: file, line: line)
    }

    // MARK: Play

    func testStaticPlayHoldsEveryBoardOnHomeWithoutAStartOrAClock() async throws {
        for (ignoringGaps, edges) in [(true, gaplessEdges), (false, layoutEdges)] {
            let rig = try await staticGroupRig()
            try await playStatic(rig, ignoringGaps: ignoringGaps)
            defer { rig.sessions.sessions.forEach { $0.connection.disconnect() } }

            let snapshot = try XCTUnwrap(rig.coordinator.playbackSnapshot)
            XCTAssertEqual(snapshot.playback.virtualWidth, 2 * MatrixGeometry.cols + Self.gap)
            let home = snapshot.playback.homeFrame
            XCTAssertEqual(home, 54)
            XCTAssertEqual(snapshot.frameCount, snapshot.playback.textWidth + 54 + 1, "no blanks around the text")
            XCTAssertEqual(rig.a.lastBlobBytes, rig.b.lastBlobBytes, "both boards get the same bitmap")
            XCTAssertEqual(rig.a.lastBlobBytes, snapshot.bitmap.packedBytes())
            XCTAssertEqual(rig.a.lastBlobBeginMeta?["width"] as? Int, snapshot.bitmap.width)
            XCTAssertEqual(rig.a.lastBlobBeginMeta?["virtualWidth"] as? Int, 54)
            XCTAssertEqual(rig.b.lastBlobBeginMeta?["virtualWidth"] as? Int, 54)

            XCTAssertEqual(rig.a.sentScrollSeeks.count, 1)
            XCTAssertEqual(rig.b.sentScrollSeeks.count, 1)
            try assertHeld(rig, frame: 54, edges: edges)
            for transport in rig.transports {
                XCTAssertTrue(transport.sentGroupStartAtUs.isEmpty, "a held start sends no group_start")
                XCTAssertFalse(transport.receivedCmdNames.contains("group_start"))
                XCTAssertFalse(transport.receivedCmdNames.contains("clock_sample"), "nothing runs on a clock")
            }
            XCTAssertFalse(rig.coordinator.isPlaying)
            XCTAssertEqual(rig.coordinator.display, .staticText(ignoringGaps: ignoringGaps))
        }
    }

    func testStaticPlayOnAMirrorGroupAlwaysUsesTheFirstColumn() async throws {
        for ignoringGaps in [true, false] {
            let rig = try await staticGroupRig(mirror: true)
            try await playStatic(rig, ignoringGaps: ignoringGaps)
            defer { rig.sessions.sessions.forEach { $0.connection.disconnect() } }

            XCTAssertEqual(rig.coordinator.playbackSnapshot?.playback.virtualWidth, MatrixGeometry.cols)
            try assertHeld(rig, frame: MatrixGeometry.cols, edges: [0, 0])
            await rig.coordinator.showStatic(group: rig.group, ignoringGaps: ignoringGaps, move: .columns(12))
            try assertHeld(rig, frame: MatrixGeometry.cols + 12, edges: [0, 0])
            await rig.coordinator.showStatic(group: rig.group, ignoringGaps: !ignoringGaps, move: .keep)
            try assertHeld(rig, frame: MatrixGeometry.cols + 12, edges: [0, 0])
        }
    }

    // MARK: Steps

    func testStaticMovesSendTheSameAbsoluteFrameWithEachBoardsEdgeAndStayInRange() async throws {
        let rig = try await staticGroupRig()
        try await playStatic(rig)
        defer { rig.sessions.sessions.forEach { $0.connection.disconnect() } }
        let range = try XCTUnwrap(rig.coordinator.staticRange(group: rig.group, ignoringGaps: true))
        let textWidth = try XCTUnwrap(rig.coordinator.playbackSnapshot?.playback.textWidth)
        XCTAssertEqual(range, 54...(54 + textWidth - 2 * MatrixGeometry.cols))

        await rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .columns(12))
        try assertHeld(rig, frame: 66, edges: gaplessEdges)
        await rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .columns(1))
        try assertHeld(rig, frame: 67, edges: gaplessEdges)
        await rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .columns(-12))
        try assertHeld(rig, frame: 55, edges: gaplessEdges)
        await rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .columns(-1_000))
        try assertHeld(rig, frame: range.lowerBound, edges: gaplessEdges)
        await rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .columns(100_000))
        try assertHeld(rig, frame: range.upperBound, edges: gaplessEdges)
        await rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .columns(12))
        try assertHeld(rig, frame: range.upperBound, edges: gaplessEdges)
        await rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .home)
        try assertHeld(rig, frame: 54, edges: gaplessEdges)
        XCTAssertTrue(rig.transports.allSatisfy { $0.sentGroupStartAtUs.isEmpty })
    }

    func testOverlappingStaticMovesAreFoldedIntoOneFurtherSeek() async throws {
        let rig = try await staticGroupRig()
        try await playStatic(rig)
        defer { rig.sessions.sessions.forEach { $0.connection.disconnect() } }
        let before = rig.a.sentScrollSeeks.count

        async let first: Void = rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .columns(12))
        async let second: Void = rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .columns(12))
        async let third: Void = rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .columns(12))
        _ = await (first, second, third)

        try assertHeld(rig, frame: 54 + 36, edges: gaplessEdges)
        XCTAssertEqual(rig.a.sentScrollSeeks.count - before, 2, "the later taps share one seek")
        XCTAssertEqual(rig.b.sentScrollSeeks.count - before, 2)
    }

    // MARK: Selector after the send

    func testSwitchingBetweenScrollingAndStaticNeverUploadsAgain() async throws {
        let rig = try await staticGroupRig()
        try await rig.coordinator.play(group: rig.group, text: Self.staticGroupText, fps: 10, loop: true)
        defer { rig.sessions.sessions.forEach { $0.connection.disconnect() } }
        XCTAssertTrue(rig.coordinator.isPlaying)
        XCTAssertEqual(rig.coordinator.display, .scrolling)
        let uploads = rig.transports.map(\.blobBeginCount)

        // Scrolling -> static: held on home with gapless edges.
        await rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .home)
        XCTAssertFalse(rig.coordinator.isPlaying)
        try assertHeld(rig, frame: 54, edges: gaplessEdges)
        XCTAssertEqual(rig.coordinator.display, .staticText(ignoringGaps: true))
        XCTAssertEqual(rig.transports.map(\.blobBeginCount), uploads)
        XCTAssertTrue(rig.transports.allSatisfy { $0.receivedPauseScrollCount == 0 })
        let startsBefore = rig.transports.map { $0.sentGroupStartAtUs.count }

        // Static -> scrolling: a group_start from the held frame with the layout's edges.
        await rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .columns(12))
        await rig.coordinator.resume(group: rig.group)
        XCTAssertTrue(rig.coordinator.isPlaying)
        XCTAssertEqual(rig.coordinator.display, .scrolling)
        for (index, transport) in rig.transports.enumerated() {
            XCTAssertEqual(transport.sentGroupStartAtUs.count, startsBefore[index] + 1)
            XCTAssertEqual(transport.sentGroupStartFrames.last, 66, "the scroll continues from the held frame")
            XCTAssertEqual(transport.sentGroupStartViewportXs.last, layoutEdges[index])
        }
        XCTAssertEqual(rig.transports.map(\.blobBeginCount), uploads)

        // And back to static once more.
        await rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .home)
        try assertHeld(rig, frame: 54, edges: gaplessEdges)
        XCTAssertEqual(rig.transports.map(\.blobBeginCount), uploads)
    }

    /// A resume that lands while a static move is in flight is queued behind
    /// it, not dropped: the group ends scrolling with the layout's edges.
    func testResumeDuringAStaticMoveRunsAfterItAndEndsScrolling() async throws {
        let rig = try await staticGroupRig()
        try await playStatic(rig)
        defer { rig.sessions.sessions.forEach { $0.connection.disconnect() } }
        let startsBefore = rig.transports.map { $0.sentGroupStartAtUs.count }
        rig.a.holdCommands = ["scroll_seek"]

        let move = Task { @MainActor in
            await rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .columns(12))
        }
        await waitUntil { !(rig.a.heldCommands["scroll_seek"] ?? []).isEmpty }
        XCTAssertFalse((rig.a.heldCommands["scroll_seek"] ?? []).isEmpty, "the move never reached its seek")
        let resume = Task { @MainActor in await rig.coordinator.resume(group: rig.group) }
        try await Task.sleep(for: .milliseconds(50))
        rig.a.releaseCommandReplies("scroll_seek")
        await move.value
        await resume.value
        // The queued resume runs once the move is done, on its own task.
        await waitUntil(timeout: 5) { rig.coordinator.isPlaying && rig.transports.allSatisfy { !$0.sentGroupStartAtUs.isEmpty } }

        XCTAssertTrue(rig.coordinator.isPlaying, "the queued resume must not be dropped")
        XCTAssertEqual(rig.coordinator.display, .scrolling)
        for (index, transport) in rig.transports.enumerated() {
            XCTAssertEqual(transport.sentGroupStartAtUs.count, startsBefore[index] + 1)
            XCTAssertEqual(transport.sentGroupStartViewportXs.last, layoutEdges[index])
            XCTAssertEqual(transport.receivedCmdNames.last, "group_start", "the start follows the seek")
            XCTAssertEqual(transport.sentGroupStartFrames.last, 54 + 12)
        }
    }

    func testStepFromHeldStaticTextReturnsToScrollingEdges() async throws {
        let rig = try await staticGroupRig()
        try await playStatic(rig)
        defer { rig.sessions.sessions.forEach { $0.connection.disconnect() } }

        await rig.coordinator.step(group: rig.group, direction: 1)

        XCTAssertEqual(rig.coordinator.display, .scrolling)
        try assertHeld(rig, frame: 55, edges: layoutEdges)
    }

    func testTogglingTheGapWhileHeldResendsTheReclampedFrameWithLayoutEdges() async throws {
        let rig = try await staticGroupRig()
        try await playStatic(rig)
        defer { rig.sessions.sessions.forEach { $0.connection.disconnect() } }
        let textWidth = try XCTUnwrap(rig.coordinator.playbackSnapshot?.playback.textWidth)
        await rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .columns(100_000))
        let gaplessEnd = 54 + textWidth - 2 * MatrixGeometry.cols
        try assertHeld(rig, frame: gaplessEnd, edges: gaplessEdges)

        await rig.coordinator.showStatic(group: rig.group, ignoringGaps: false, move: .keep)

        // The display is wider with the gap, so the last position is one the text cannot reach any more.
        let layoutEnd = 54 + textWidth - (2 * MatrixGeometry.cols + Self.gap)
        XCTAssertLessThan(layoutEnd, gaplessEnd)
        try assertHeld(rig, frame: layoutEnd, edges: layoutEdges)
        XCTAssertEqual(rig.coordinator.display, .staticText(ignoringGaps: false))

        await rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .keep)
        try assertHeld(rig, frame: layoutEnd, edges: gaplessEdges)
        XCTAssertTrue(rig.transports.allSatisfy { $0.sentGroupStartAtUs.isEmpty })
    }

    // MARK: A member that comes back while the text is held

    private func reconnect(_ rig: StaticGroupRig, board: BoardSession, as transport: GroupFakeTransport) async {
        board.connection.disconnect()
        await waitUntil { board.connection.connectionState != .connected }
        transport.boardUUID = FakeBoardIdentity.uuid(board === rig.sessionA ? "A" : "B")
        _ = await board.connection.connect(using: transport)
    }

    func testReconnectedMemberIsUploadedAndHeldWithoutTouchingTheOtherBoard() async throws {
        let rig = try await staticGroupRig()
        try await playStatic(rig)
        defer { rig.sessions.sessions.forEach { $0.connection.disconnect() } }
        await rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .columns(24))
        let held = rig.coordinator.pausedFrame
        XCTAssertEqual(held, 54 + 24)
        let aSeeks = rig.a.sentScrollSeeks.count
        let aCommands = rig.a.receivedCmdNames
        let aUploads = rig.a.blobBeginCount

        // B restarts and has lost the text.
        let restarted = GroupFakeTransport()
        await reconnect(rig, board: rig.sessionB, as: restarted)

        // The one-second loop brings it back; there is no synchronous seam for the held pass.
        await waitUntil(timeout: 5) { !restarted.sentScrollSeeks.isEmpty && rig.coordinator.isLiveParticipant(rig.group.members[1]) }
        XCTAssertEqual(restarted.blobBeginCount, 1, "a board that lost the text is uploaded to")
        XCTAssertEqual(restarted.lastBlobBytes, rig.a.lastBlobBytes)
        let seek = try XCTUnwrap(restarted.sentScrollSeeks.last)
        XCTAssertEqual(seek.frame, held)
        XCTAssertEqual(seek.viewportX, gaplessEdges[1])
        XCTAssertTrue(seek.hold)
        XCTAssertTrue(restarted.sentGroupStartAtUs.isEmpty, "a held rejoin sends no group_start")
        XCTAssertFalse(restarted.receivedCmdNames.contains("clock_sample"))
        XCTAssertTrue(rig.coordinator.isLiveParticipant(rig.group.members[1]))
        XCTAssertTrue(rig.coordinator.isPaused)
        XCTAssertEqual(rig.coordinator.pausedFrame, held)
        XCTAssertEqual(rig.a.sentScrollSeeks.count, aSeeks, "the other board is not touched")
        XCTAssertEqual(rig.a.receivedCmdNames, aCommands)
        XCTAssertEqual(rig.a.blobBeginCount, aUploads)
    }

    func testStepDuringAHeldRejoinLeavesEveryBoardOnTheNewestFrame() async throws {
        let rig = try await staticGroupRig()
        try await playStatic(rig)
        defer { rig.sessions.sessions.forEach { $0.connection.disconnect() } }
        let restarted = GroupFakeTransport()
        // The rejoin's seek is parked, so a step can land while it is in flight.
        restarted.holdCommands = ["scroll_seek"]
        await reconnect(rig, board: rig.sessionB, as: restarted)
        await waitUntil(timeout: 5) { !(restarted.heldCommands["scroll_seek"] ?? []).isEmpty }
        XCTAssertFalse((restarted.heldCommands["scroll_seek"] ?? []).isEmpty, "the rejoin never reached its seek")

        let step = Task { @MainActor in
            await rig.coordinator.showStatic(group: rig.group, ignoringGaps: true, move: .columns(36))
        }
        try await Task.sleep(for: .milliseconds(100))
        restarted.releaseCommandReplies("scroll_seek")
        await step.value
        await waitUntil(timeout: 5) {
            restarted.sentScrollSeeks.last?.frame == rig.coordinator.pausedFrame
                && rig.coordinator.isLiveParticipant(rig.group.members[1])
        }

        XCTAssertEqual(rig.coordinator.pausedFrame, 54 + 36)
        for (index, transport) in [rig.a, restarted].enumerated() {
            let seek = try XCTUnwrap(transport.sentScrollSeeks.last)
            XCTAssertEqual(seek.frame, 54 + 36, "board \(index) must end on the newest frame")
            XCTAssertEqual(seek.viewportX, gaplessEdges[index])
            XCTAssertTrue(seek.hold)
            XCTAssertTrue(transport.sentGroupStartAtUs.isEmpty)
        }
        XCTAssertTrue(rig.coordinator.isPaused)
    }

    // MARK: Adoption of boards found holding the text

    private func heldMeta(timelineId: String, frameCount: Int, frameIndex: Int, edge: Int) -> [String: Any] {
        [
            "ok": true, "scrollTimelineId": timelineId, "hasSourceText": true,
            "sourceText": Self.staticGroupText, "frameCount": frameCount, "frameIndex": frameIndex,
            "scrollIntervalMs": 100, "firmwareScrollActive": true, "firmwareScrollPaused": true,
            "scrollLoop": true, "groupTimed": false, "virtualWidth": 54, "viewportX": edge,
        ]
    }

    func testBoardsFoundHeldWithGaplessEdgesAreAdoptedAsStaticTextWithoutAStart() async throws {
        let rig = try await staticGroupRig()
        try await rig.coordinator.play(group: rig.group, text: Self.staticGroupText, fps: 10, loop: true)
        let frameCount = try XCTUnwrap(rig.coordinator.playbackSnapshot?.frameCount)
        let timelineId = try XCTUnwrap(rig.a.lastBlobBeginMeta?["timelineId"] as? String)
        rig.coordinator.markSupersededByControl()
        for (index, transport) in rig.transports.enumerated() {
            transport.scrollMeta = heldMeta(timelineId: timelineId, frameCount: frameCount, frameIndex: 70,
                                            edge: gaplessEdges[index])
        }
        let uploads = rig.transports.map(\.blobBeginCount)
        let starts = rig.transports.map { $0.sentGroupStartAtUs.count }
        let relaunched = BoardGroupCoordinator(store: rig.store, sessions: rig.sessions)
        defer { rig.sessions.sessions.forEach { $0.connection.disconnect() } }

        let adopted = await relaunched.adoptRunningScroll(group: rig.group, loop: true)

        XCTAssertTrue(adopted)
        XCTAssertTrue(relaunched.isPaused)
        XCTAssertFalse(relaunched.isPlaying)
        XCTAssertEqual(relaunched.display, .staticText(ignoringGaps: true))
        XCTAssertEqual(relaunched.pausedFrame, 70)
        XCTAssertEqual(rig.transports.map(\.blobBeginCount), uploads, "adoption must not re-upload")
        XCTAssertEqual(rig.transports.map { $0.sentGroupStartAtUs.count }, starts, "a held adoption sends no group_start")
        let seeks = try rig.transports.map { try XCTUnwrap($0.sentScrollSeeks.last) }
        XCTAssertEqual(seeks.map(\.frame), [70, 70])
        XCTAssertEqual(seeks.map(\.viewportX), gaplessEdges.map { Optional($0) })
        XCTAssertTrue(seeks.allSatisfy(\.hold))
    }

    func testBoardsFoundHeldWithLayoutEdgesAreAdoptedPausedAsScrolling() async throws {
        let rig = try await staticGroupRig()
        try await rig.coordinator.play(group: rig.group, text: Self.staticGroupText, fps: 10, loop: true)
        let frameCount = try XCTUnwrap(rig.coordinator.playbackSnapshot?.frameCount)
        let timelineId = try XCTUnwrap(rig.a.lastBlobBeginMeta?["timelineId"] as? String)
        rig.coordinator.markSupersededByControl()
        for (index, transport) in rig.transports.enumerated() {
            transport.scrollMeta = heldMeta(timelineId: timelineId, frameCount: frameCount, frameIndex: 70,
                                            edge: layoutEdges[index])
        }
        let starts = rig.transports.map { $0.sentGroupStartAtUs.count }
        let relaunched = BoardGroupCoordinator(store: rig.store, sessions: rig.sessions)
        defer { rig.sessions.sessions.forEach { $0.connection.disconnect() } }

        let adopted = await relaunched.adoptRunningScroll(group: rig.group, loop: true)

        XCTAssertTrue(adopted)
        XCTAssertTrue(relaunched.isPaused)
        XCTAssertEqual(relaunched.display, .scrolling)
        XCTAssertEqual(rig.transports.map { $0.sentGroupStartAtUs.count }, starts)
        XCTAssertEqual(rig.transports.map { $0.sentScrollSeeks.last?.viewportX }, layoutEdges.map { Optional($0) })
    }
}
