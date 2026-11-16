import XCTest
@testable import RinaBoard
@testable import RinaCore

/// Step 2 of the global multi-board design: every output lease is taken and
/// given up through the arbiter, which records the activity each board is a
/// member of. The policy is unchanged: the latest request wins.
@MainActor
final class BoardOutputArbiterTests: XCTestCase {
    private let arbiter = BoardOutputArbiter()

    private func board() -> BoardConnection { BoardConnection(arbiter: arbiter) }

    private func connectedBoard(_ id: String) async -> (BoardConnection, GroupControlFakeTransport) {
        let transport = GroupControlFakeTransport()
        transport.boardUUID = id
        let connection = board()
        _ = await connection.connect(using: transport)
        return (connection, transport)
    }

    // MARK: - Requests

    func testARequestIsGrantedAndRecorded() {
        let a = board()
        let grant = arbiter.request(.video, on: a, by: .user)

        XCTAssertTrue(a.output.isCurrent(grant.token))
        XCTAssertEqual(a.output.source, .video)
        XCTAssertEqual(arbiter.activity(on: a),
                       OutputActivity(id: grant.activityID, source: .video, initiator: .user))
        XCTAssertEqual(arbiter.activities.map(\.id), [grant.activityID])
        XCTAssertTrue(arbiter.members(of: grant.activityID).elementsEqual([a]) { $0 === $1 })
    }

    func testABoardNobodyAskedForHasNoActivity() {
        let a = board()
        XCTAssertNil(arbiter.activity(on: a))
        XCTAssertTrue(arbiter.activities.isEmpty)
    }

    func testTheLatestRequestWinsAndTellsTheRequestItReplaces() {
        let a = board()
        var stoppedVideo = 0
        let video = arbiter.request(.video, on: a, by: .user) { _ in stoppedVideo += 1 }

        let face = arbiter.request(.manual, on: a, by: .watch)

        XCTAssertEqual(stoppedVideo, 1)
        XCTAssertFalse(a.output.isCurrent(video.token))
        XCTAssertTrue(a.output.isCurrent(face.token))
        XCTAssertEqual(arbiter.activity(on: a),
                       OutputActivity(id: face.activityID, source: .manual, initiator: .watch))
        XCTAssertEqual(arbiter.activities.map(\.id), [face.activityID], "the replaced activity has ended")
    }

    /// An automatic request is not held back yet either.
    func testAnAutomaticRequestStillTakesABoardFromAUserActivity() {
        let a = board()
        arbiter.request(.video, on: a, by: .user)
        let grant = arbiter.request(.text, on: a, by: .automatic)
        XCTAssertTrue(a.output.isCurrent(grant.token))
        XCTAssertEqual(arbiter.activity(on: a)?.initiator, .automatic)
    }

    func testAskingAgainRestartsTheLease() {
        let a = board()
        var stopped = 0
        let first = arbiter.request(.manual, on: a, by: .user) { _ in stopped += 1 }
        let second = arbiter.request(.manual, on: a, by: .user)

        XCTAssertNotEqual(first.token, second.token)
        XCTAssertNotEqual(first.activityID, second.activityID)
        XCTAssertEqual(stopped, 1)
    }

    func testAContinuingRequestKeepsTheLeaseAndTheActivity() {
        let a = board()
        var stopped = 0, continuedStopped = 0
        let first = arbiter.request(.manual, on: a, by: .user) { _ in stopped += 1 }
        let second = arbiter.request(.manual, on: a, by: .automatic, continuing: true) { _ in continuedStopped += 1 }

        XCTAssertEqual(first, second)
        XCTAssertEqual(stopped, 0)
        XCTAssertEqual(arbiter.activity(on: a)?.initiator, .user, "whoever started the activity")

        // Both requests send under the one lease, so both hear of its end.
        arbiter.request(.video, on: a, by: .user)
        XCTAssertEqual(stopped, 1)
        XCTAssertEqual(continuedStopped, 1)
    }

    /// The end of a lease reaches only the board that held it: the
    /// activity's other boards are not told to stop.
    func testABoardLeavingAnActivityTellsOnlyItsOwnRequest() {
        let a = board(), b = board()
        let activity = UUID()
        var left: [BoardConnection] = []
        arbiter.request(.video, on: a, by: .user, activity: activity) { left.append($0) }
        arbiter.request(.video, on: b, by: .user, activity: activity) { left.append($0) }

        arbiter.request(.text, on: b, by: .user)

        XCTAssertTrue(left.elementsEqual([b]) { $0 === $1 })
        XCTAssertEqual(arbiter.activity(on: a)?.id, activity)
        XCTAssertTrue(arbiter.members(of: activity).elementsEqual([a]) { $0 === $1 })
    }

    func testAContinuingRequestForAnotherKindTakesTheBoard() {
        let a = board()
        let video = arbiter.request(.video, on: a, by: .user)
        let text = arbiter.request(.text, on: a, by: .user, continuing: true)

        XCTAssertNotEqual(video.token, text.token)
        XCTAssertEqual(arbiter.activity(on: a)?.source, .text)
    }

    /// A request hears of its lease's end inside the lease change itself.
    func testAReplacedRequestDoesNotSeeItsOldGrantWhileItIsTold() {
        let a = board()
        var seen: [OutputActivity?] = []
        arbiter.request(.video, on: a, by: .user) { [arbiter] in seen.append(arbiter.activity(on: $0)) }
        arbiter.request(.manual, on: a, by: .user)
        XCTAssertEqual(seen, [nil])
    }

    // MARK: - Activities across boards

    func testBoardsGrantedForOneActivityAreItsMembers() {
        let a = board(), b = board(), c = board()
        let activity = UUID()
        let grantA = arbiter.request(.group, on: a, by: .user, continuing: true, activity: activity)
        let grantB = arbiter.request(.group, on: b, by: .user, continuing: true, activity: activity)
        arbiter.request(.manual, on: c, by: .user)

        XCTAssertEqual(grantA.activityID, activity)
        XCTAssertEqual(grantB.activityID, activity)
        XCTAssertNotEqual(grantA.token, grantB.token, "each board has its own lease")
        XCTAssertEqual(Set(arbiter.members(of: activity).map(ObjectIdentifier.init)),
                       [ObjectIdentifier(a), ObjectIdentifier(b)])
        XCTAssertEqual(arbiter.activities.count, 2)
    }

    /// Rule R2: the old activity ends only on the boards that were asked for.
    func testTakingOneMemberLeavesTheActivityRunningOnTheOthers() {
        let a = board(), b = board()
        let activity = UUID()
        arbiter.request(.group, on: a, by: .user, continuing: true, activity: activity)
        let grantB = arbiter.request(.group, on: b, by: .user, continuing: true, activity: activity)

        let face = arbiter.request(.manual, on: a, by: .user)

        XCTAssertEqual(arbiter.activity(on: a)?.id, face.activityID)
        XCTAssertEqual(arbiter.activity(on: b)?.id, activity)
        XCTAssertTrue(b.output.isCurrent(grantB.token))
        XCTAssertTrue(arbiter.members(of: activity).elementsEqual([b]) { $0 === $1 })

        arbiter.request(.manual, on: b, by: .user)
        XCTAssertFalse(arbiter.activities.contains { $0.id == activity }, "no member is left")
    }

    func testABoardMovedToANewActivityKeepsItsLease() {
        let a = board(), b = board()
        let first = UUID(), second = UUID()
        let old = arbiter.request(.group, on: a, by: .user, continuing: true, activity: first)
        arbiter.request(.group, on: b, by: .user, continuing: true, activity: first)

        let new = arbiter.request(.group, on: a, by: .user, continuing: true, activity: second)

        XCTAssertEqual(old.token, new.token)
        XCTAssertEqual(arbiter.activity(on: a)?.id, second)
        XCTAssertEqual(arbiter.activity(on: b)?.id, first)
    }

    func testAMemberJoiningLaterDoesNotChangeWhoStartedTheActivity() {
        let a = board(), b = board()
        let activity = UUID()
        arbiter.request(.group, on: a, by: .user, continuing: true, activity: activity)
        arbiter.request(.group, on: b, by: .automatic, continuing: true, activity: activity)
        XCTAssertEqual(arbiter.activity(on: b)?.initiator, .user)
    }

    // MARK: - Release

    func testReleasingAGrantEndsItsActivity() {
        let a = board()
        var stopped = 0
        let grant = arbiter.request(.lipSync, on: a, by: .user) { _ in stopped += 1 }

        arbiter.release(grant.token, on: a)

        XCTAssertNil(a.output.source)
        XCTAssertEqual(stopped, 1)
        XCTAssertNil(arbiter.activity(on: a))
        XCTAssertTrue(arbiter.activities.isEmpty)
    }

    func testReleasingAStaleGrantLeavesTheNewerOneAlone() {
        let a = board()
        let old = arbiter.request(.text, on: a, by: .user)
        let new = arbiter.request(.video, on: a, by: .user)

        arbiter.release(old.token, on: a)

        XCTAssertTrue(a.output.isCurrent(new.token))
        XCTAssertEqual(arbiter.activity(on: a)?.id, new.activityID)
    }

    func testReleasingABoardEndsWhateverItHolds() {
        let a = board(), b = board()
        let activity = UUID()
        arbiter.request(.automatic, on: a, by: .automatic, continuing: true, activity: activity)
        arbiter.request(.automatic, on: b, by: .automatic, continuing: true, activity: activity)

        arbiter.release(on: a)

        XCTAssertNil(a.output.source)
        XCTAssertNil(arbiter.activity(on: a))
        XCTAssertEqual(arbiter.activity(on: b)?.id, activity)
    }

    func testALostLinkReleasesTheBoard() async {
        let (a, transport) = await connectedBoard(FakeBoardIdentity.uuid("AAAA"))
        let grant = arbiter.request(.video, on: a, by: .user)

        transport.disconnect()
        await waitUntil { a.connectionState != .connected }

        XCTAssertFalse(a.output.isCurrent(grant.token))
        XCTAssertNil(arbiter.activity(on: a))
        XCTAssertTrue(arbiter.activities.isEmpty)
    }

    func testABoardThatIsGoneIsNoLongerAMember() {
        let activity = UUID()
        do {
            let a = board()
            arbiter.request(.group, on: a, by: .user, continuing: true, activity: activity)
        }
        XCTAssertTrue(arbiter.members(of: activity).isEmpty)
        let b = board()
        XCTAssertNil(arbiter.activity(on: b))
        arbiter.request(.manual, on: b, by: .user)
        XCTAssertFalse(arbiter.activities.contains { $0.id == activity })
    }

    // MARK: - Frames need a grant

    func testAFrameWithoutAGrantIsRefusedAndNotSent() async throws {
        let (a, transport) = await connectedBoard(FakeBoardIdentity.uuid("AAAA"))
        let framesBefore = transport.receivedFrameBytes.count

        do {
            _ = try await a.setFrame(PackedFrame(), playback: .idle, reason: "no_grant")
            XCTFail("a frame was sent with no output grant")
        } catch is OutputNotGrantedError {}

        XCTAssertNil(a.output.source, "sending a frame no longer takes the board")
        XCTAssertNil(arbiter.activity(on: a))
        XCTAssertEqual(transport.receivedFrameBytes.count, framesBefore)
    }

    func testAFrameIsSentUnderItsGrant() async throws {
        let (a, transport) = await connectedBoard(FakeBoardIdentity.uuid("AAAA"))
        var frame = PackedFrame()
        frame.set(5)
        let grant = arbiter.request(.manual, on: a, by: .user)

        _ = try await a.setFrame(frame, playback: .idle, reason: "granted", outputSession: grant.token)
        XCTAssertEqual(transport.receivedFrameBytes.last, frame.bytes)

        // Inside `withOutput` the grant travels with the task.
        frame.set(6)
        _ = try await a.withOutput(grant.token) {
            try await a.setFrame(frame, playback: .idle, reason: "granted")
        }
        XCTAssertEqual(transport.receivedFrameBytes.last, frame.bytes)
    }

    func testAFrameUnderAReplacedGrantIsNotSent() async {
        let (a, transport) = await connectedBoard(FakeBoardIdentity.uuid("AAAA"))
        let old = arbiter.request(.manual, on: a, by: .user)
        arbiter.request(.video, on: a, by: .user)
        let framesBefore = transport.receivedFrameBytes.count

        do {
            _ = try await a.setFrame(PackedFrame(), playback: .idle, reason: "stale", outputSession: old.token)
            XCTFail("a frame was sent under a replaced grant")
        } catch {}

        XCTAssertEqual(transport.receivedFrameBytes.count, framesBefore)
    }

    // MARK: - One arbiter per session store

    func testTheBoardsOfASessionStoreShareOneArbiter() {
        let sessions = BoardSessionStore()
        let a = sessions.session(for: "ble:\(UUID().uuidString)", name: "A").connection
        let b = sessions.session(for: "ble:\(UUID().uuidString)", name: "B").connection
        XCTAssertTrue(a.arbiter === b.arbiter)

        let activity = UUID()
        a.arbiter.request(.group, on: a, by: .user, continuing: true, activity: activity)
        b.arbiter.request(.group, on: b, by: .user, continuing: true, activity: activity)
        XCTAssertEqual(a.arbiter.members(of: activity).count, 2)
    }

    private func waitUntil(timeout: TimeInterval = 3, _ condition: @escaping () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}
