import XCTest
import RinaCore
@testable import RinaBoard

/// "Show numbers" on fake boards: what each board is sent when the switch is
/// turned on or off, runs out, and when something changes while it is on.
/// The rules themselves are tested in RinaCore (`GroupNumberDisplayTests`).
@MainActor
final class GroupNumberPresenterTests: XCTestCase {
    private var rig: PeerOutputRig!
    private var numbers: GroupNumberPresenter!
    private var nowMs: Int64 = 10_000

    override func setUp() async throws {
        rig = PeerOutputRig(defaults: makeIsolatedDefaults())
        nowMs = 10_000
        numbers = GroupNumberPresenter(store: rig.groups, sessions: rig.sessions) { [unowned self] in self.nowMs }
    }

    override func tearDown() async throws {
        numbers.hideAll()
        numbers = nil
        rig = nil
    }

    private func group(_ ids: [String], connecting: Bool = true) async throws -> BoardGroup {
        if connecting { for id in ids { await rig.connect(id) } }
        return try rig.target(ids)
    }

    private func live(_ group: BoardGroup) -> BoardGroup { rig.groups.groups.first { $0.id == group.id }! }

    /// What the board was last sent: its number and for how long.
    private func last(_ id: String) -> [Int]? {
        let transport = rig.transport(id)
        guard let number = transport.lastCmdField("identify", "number") as? Int,
              let ttlMs = transport.lastCmdField("identify", "ttlMs") as? Int else { return nil }
        return [number, ttlMs]
    }

    private func sends(_ id: String) -> Int { rig.transport(id).receivedCmdNames.filter { $0 == "identify" }.count }

    private func waitFor(_ id: String, _ expected: [Int], file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntilTrue("\(id) was last sent \(String(describing: last(id))), not \(expected)",
                            file: file, line: line) { self.last(id) == expected }
    }

    /// On the real clock the time left is three seconds less the moment it
    /// took to send: the number, and close to all of its time.
    private func waitForNumber(_ id: String, _ number: Int, file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntilTrue("\(id) was not shown \(number) for about three seconds", file: file, line: line) {
            guard let sent = self.last(id) else { return false }
            return sent[0] == number && (2500...3000).contains(sent[1])
        }
    }

    /// Lets work that is already due run, before asserting that nothing was sent.
    private func settle() async {
        for _ in 0..<20 { try? await Task.sleep(for: .milliseconds(2)) }
    }

    // MARK: On, off, expiry

    func testTurningOnSendsEachBoardItsPositionForThreeSeconds() async throws {
        let group = try await group(["A", "B", "C"])
        XCTAssertNil(numbers.show(group))
        XCTAssertTrue(numbers.isOn(group.id))
        await waitFor("A", [1, 3000])
        await waitFor("B", [2, 3000])
        await waitFor("C", [3, 3000])
    }

    func testTurningOffCancelsOnEveryBoard() async throws {
        let group = try await group(["A", "B"])
        numbers.show(group)
        await waitFor("B", [2, 3000])
        nowMs += 1000
        numbers.hide(group.id)
        XCTAssertFalse(numbers.isOn(group.id))
        await waitFor("A", [1, 0])
        await waitFor("B", [1, 0])
    }

    func testAfterThreeSecondsTheSwitchIsOffAndTheBoardsAreLeftToEndThemselves() async throws {
        let group = try await group(["A", "B"])
        numbers.show(group)
        await waitFor("B", [2, 3000])
        nowMs += 3000
        numbers.refresh()
        XCTAssertFalse(numbers.isOn(group.id))
        await settle()
        XCTAssertEqual(sends("A"), 1)
        XCTAssertEqual(sends("B"), 1)
    }

    func testTheSwitchTurnsItselfOffOnTheRealClock() async throws {
        let real = GroupNumberPresenter(store: rig.groups, sessions: rig.sessions)
        let group = try await group(["A"])
        real.show(group)
        XCTAssertTrue(real.isOn(group.id))
        let started = Date()
        await waitUntilTrue("the switch stayed on", timeout: 6) { !real.isOn(group.id) }
        // Not early; how late depends on the machine.
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 2.9)
        XCTAssertEqual(sends("A"), 1)
    }

    func testRapidPressesEndInTheLastOne() async throws {
        let group = try await group(["A", "B"])
        for _ in 0..<3 {
            numbers.show(group)
            nowMs += 7
            numbers.hide(group.id)
            nowMs += 7
        }
        numbers.show(group)
        XCTAssertTrue(numbers.isOn(group.id))
        await waitFor("A", [1, 3000])
        await waitFor("B", [2, 3000])
        await settle()
        XCTAssertEqual(last("A"), [1, 3000])
        // Still on until three seconds after the last press, not the first.
        nowMs += 2999
        numbers.refresh()
        XCTAssertTrue(numbers.isOn(group.id))

        numbers.hide(group.id)
        numbers.show(group)
        numbers.hide(group.id)
        XCTAssertFalse(numbers.isOn(group.id))
        await waitFor("A", [1, 0])
        await waitFor("B", [1, 0])
        await settle()
        XCTAssertEqual(last("A"), [1, 0])
    }

    func testANumberAndItsCancelReachTheBoardInTheOrderDecided() async throws {
        let group = try await group(["A"])
        let board = rig.transport("A")
        board.holdCmds = ["identify"]
        numbers.show(group)
        await settle()
        // Off and on again while the board has not answered the first.
        numbers.hide(group.id)
        nowMs += 500
        numbers.show(group)
        nowMs += 500
        numbers.hide(group.id)
        await settle()
        // The fake board records a command when it answers it.
        board.holdCmds = []
        board.releaseHeld("identify")
        // The answer to the first is followed by the last decision only.
        await waitFor("A", [1, 0])
        await settle()
        XCTAssertEqual(sends("A"), 2, "one send at a time per board: the first number, then its cancel")
        XCTAssertFalse(numbers.isOn(group.id))
    }

    func testASendIsNotMadeUnderAnotherOutputsLease() async throws {
        let group = try await group(["A", "B"])
        let other = rig.connection("B").arbiter.request(.manual, on: rig.connection("B"), by: .user).token
        // Asked from code that sends under B's lease, as a page's output does.
        BoardOutputContext.$session.withValue(other) { _ = numbers.show(group) }
        await waitFor("A", [1, 3000])
        await waitFor("B", [2, 3000])
        XCTAssertTrue(numbers.isOn(group.id))
    }

    // MARK: Refusals

    func testRefusedOverTheGroupsStitch() async throws {
        let group = try await group(["A", "B"])
        numbers.isPlaybackLocked = { _ in true }
        XCTAssertEqual(numbers.refusal(for: group), .playing)
        XCTAssertEqual(numbers.show(group), .playing)
        XCTAssertFalse(numbers.isOn(group.id))
        await settle()
        XCTAssertEqual(sends("A"), 0)
        XCTAssertEqual(sends("B"), 0)
    }

    func testRefusedWithNoBoardConnected() async throws {
        let group = try await group(["A", "B"], connecting: false)
        XCTAssertEqual(numbers.refusal(for: group), .noBoards)
        XCTAssertEqual(numbers.show(group), .noBoards)
        XCTAssertFalse(numbers.isOn(group.id))
    }

    func testABoardInAnotherGroupsStitchIsLeftAlone() async throws {
        let group = try await group(["A", "B"])
        numbers.isHeldByAnotherGroup = { member, _ in member.physicalBoardID == FakeBoardIdentity.uuid("B") }
        XCTAssertNil(numbers.show(group))
        await waitFor("A", [1, 3000])
        await settle()
        XCTAssertEqual(sends("B"), 0)
    }

    // MARK: Changes while the numbers are up

    func testAReorderSendsTheNewNumbersForAnotherThreeSeconds() async throws {
        let group = try await group(["A", "B", "C"])
        numbers.show(group)
        await waitFor("C", [3, 3000])
        nowMs += 2000
        rig.groups.moveMember(groupID: group.id, from: 2, to: 0)
        XCTAssertEqual(live(group).members.map(\.physicalBoardID), ["C", "A", "B"].map(FakeBoardIdentity.uuid))
        await waitFor("C", [1, 3000])
        await waitFor("A", [2, 3000])
        await waitFor("B", [3, 3000])
        // Still on past the first three seconds, off after the new ones.
        nowMs += 1500
        numbers.refresh()
        XCTAssertTrue(numbers.isOn(group.id))
        nowMs += 1500
        numbers.refresh()
        XCTAssertFalse(numbers.isOn(group.id))
    }

    func testAnAddedMemberIsShownItsNumberForTheTimeLeft() async throws {
        let group = try await group(["A", "B"])
        await rig.connect("C")
        numbers.show(group)
        await waitFor("B", [2, 3000])
        nowMs += 1200
        try rig.groups.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("C"), displayName: "C"))
        await waitFor("C", [3, 1800])
        await settle()
        XCTAssertEqual(sends("A"), 1)
    }

    func testAReconnectedMemberIsShownItsNumberForTheTimeLeft() async throws {
        let group = try await group(["A", "B"])
        rig.drop("B")
        numbers.show(group)
        await waitFor("A", [1, 3000])
        nowMs += 1000
        let back = await rig.bringBack("B")
        await waitUntilTrue("B was not shown its number") {
            back.lastCmdField("identify", "number") as? Int == 2 && back.lastCmdField("identify", "ttlMs") as? Int == 2000
        }
        XCTAssertTrue(numbers.isOn(group.id))
    }

    func testARemovedMemberIsCancelledAndTheOnesBehindItMoveUp() async throws {
        let group = try await group(["A", "B", "C"])
        numbers.show(group)
        await waitFor("C", [3, 3000])
        nowMs += 1000
        rig.groups.removeMember(groupID: group.id, physicalBoardID: FakeBoardIdentity.uuid("B"))
        await waitFor("B", [1, 0])
        await waitFor("C", [2, 3000])
        await waitFor("A", [1, 3000])
    }

    func testAMemberGoingOfflineLeavesTheOthersAlone() async throws {
        let group = try await group(["A", "B"])
        numbers.show(group)
        await waitFor("B", [2, 3000])
        rig.drop("A")
        await settle()
        XCTAssertTrue(numbers.isOn(group.id))
        XCTAssertEqual(sends("B"), 1)
        rig.drop("B")
        await waitUntilTrue("the switch stayed on with no board") { !self.numbers.isOn(group.id) }
    }

    func testADeletedGroupIsCancelled() async throws {
        let group = try await group(["A", "B"])
        numbers.show(group)
        await waitFor("B", [2, 3000])
        rig.groups.remove(id: group.id)
        await waitUntilTrue("the switch stayed on") { !self.numbers.isOn(group.id) }
        await waitFor("A", [1, 0])
        await waitFor("B", [1, 0])
    }

    func testAnotherOutputTakingABoardEndsItsNumberOnly() async throws {
        let group = try await group(["A", "B"])
        numbers.show(group)
        await waitFor("B", [2, 3000])
        let board = rig.connection("A")
        board.arbiter.request(.manual, on: board, by: .user)
        await waitFor("A", [1, 0])
        XCTAssertTrue(numbers.isOn(group.id))
        XCTAssertEqual(sends("B"), 1)

        let other = rig.connection("B")
        other.arbiter.request(.text, on: other, by: .user)
        await waitFor("B", [1, 0])
        await waitUntilTrue("the switch stayed on with no board showing") { !self.numbers.isOn(group.id) }
    }

    func testABoardAlreadyPlayingIsShownItsNumberOverIt() async throws {
        let group = try await group(["A", "B"])
        let board = rig.connection("A")
        board.arbiter.request(.manual, on: board, by: .user)
        numbers.show(group)
        await waitFor("A", [1, 3000])
        await settle()
        XCTAssertEqual(last("A"), [1, 3000])
        XCTAssertTrue(numbers.isOn(group.id))
    }

    func testABoardThatRefusesIsNotCountedAsShowing() async throws {
        let group = try await group(["A", "B"])
        rig.transport("A").failCmds = ["identify"]
        rig.transport("B").failCmds = ["identify"]
        numbers.show(group)
        await waitUntilTrue("the switch stayed on though no board took the number") { !self.numbers.isOn(group.id) }
    }

    func testTheStitchLockingEndsTheNumbers() async throws {
        let group = try await group(["A", "B"])
        var locked = false
        numbers.isPlaybackLocked = { _ in locked }
        numbers.show(group)
        await waitFor("B", [2, 3000])
        locked = true
        numbers.refresh()
        XCTAssertFalse(numbers.isOn(group.id))
        await waitFor("A", [1, 0])
        await waitFor("B", [1, 0])
    }

    func testABoardRejoiningWhatItsGroupPlaysKeepsItsNumber() async throws {
        let group = try await group(["A", "B"])
        // An output on both boards, running before the numbers go up.
        let activity = UUID()
        for id in ["A", "B"] {
            rig.connection(id).arbiter.request(.manual, on: rig.connection(id), by: .user, activity: activity)
        }
        rig.drop("B")
        numbers.show(group)
        await waitFor("A", [1, 3000])
        nowMs += 1000
        let back = await rig.bringBack("B")
        await waitUntilTrue("B was not shown its number") { back.lastCmdField("identify", "ttlMs") as? Int == 2000 }
        // The board is given the output back: no new output took it.
        rig.connection("B").arbiter.request(.manual, on: rig.connection("B"), by: .automatic, activity: activity)
        await settle()
        XCTAssertEqual(back.lastCmdField("identify", "ttlMs") as? Int, 2000)
        // An output started now does take it.
        rig.connection("B").arbiter.request(.manual, on: rig.connection("B"), by: .user)
        await waitUntilTrue("B kept its number under a new output") { back.lastCmdField("identify", "ttlMs") as? Int == 0 }
    }

    // MARK: The control target

    func testNumbersAskedForTheTargetEndWhenItIsNoLongerTheTarget() async throws {
        let group = try await group(["A", "B"])
        numbers.targetedGroupID = { [rig] in rig!.selection.targetedGroup?.id }
        numbers.show(group, whileTargeted: true)
        await waitFor("B", [2, 3000])
        rig.selection.target = .single
        await waitUntilTrue("the switch stayed on") { !self.numbers.isOn(group.id) }
        await waitFor("A", [1, 0])
        await waitFor("B", [1, 0])
    }

    func testNumbersAskedForInTheEditorStayWhenTheTargetChanges() async throws {
        let group = try await group(["A", "B"])
        numbers.targetedGroupID = { [rig] in rig!.selection.targetedGroup?.id }
        numbers.show(group)
        await waitFor("B", [2, 3000])
        rig.selection.target = .single
        await settle()
        XCTAssertTrue(numbers.isOn(group.id))
        XCTAssertEqual(sends("A"), 1)
    }

    func testAnotherGroupBecomingTheTargetEndsTheFirstOnesNumbers() async throws {
        let first = try await group(["A", "B"])
        numbers.targetedGroupID = { [rig] in rig!.selection.targetedGroup?.id }
        numbers.show(first, whileTargeted: true)
        await waitFor("B", [2, 3000])
        _ = try await group(["C", "D"])
        await waitUntilTrue("the switch stayed on") { !self.numbers.isOn(first.id) }
        await waitFor("A", [1, 0])
    }

    // MARK: Two groups

    func testABoardInTwoGroupsShowsTheOneAskedLast() async throws {
        let first = try await group(["A", "S"])
        let second = try rig.target(["S", "C"])
        await rig.connect("C")
        numbers.show(first)
        await waitFor("S", [2, 3000])
        nowMs += 1000
        numbers.show(second)
        await waitFor("S", [1, 3000])
        await waitFor("C", [2, 3000])
        XCTAssertTrue(numbers.isOn(first.id))
        // The first group's time is up: its own board ends, the shared one stays.
        nowMs += 2000
        numbers.refresh()
        XCTAssertFalse(numbers.isOn(first.id))
        XCTAssertTrue(numbers.isOn(second.id))
        await settle()
        XCTAssertEqual(last("S"), [1, 3000])
    }

    func testTwoGroupsShowAndEndOnTheirOwn() async throws {
        let first = try await group(["A", "B"])
        let second = try await group(["C", "D"])
        numbers.show(first)
        await waitFor("B", [2, 3000])
        nowMs += 1000
        numbers.show(second)
        await waitFor("D", [2, 3000])
        await settle()
        XCTAssertEqual(sends("A"), 1)
        XCTAssertEqual(sends("B"), 1)
        numbers.hide(first.id)
        XCTAssertTrue(numbers.isOn(second.id))
        await waitFor("A", [1, 0])
        await settle()
        XCTAssertEqual(last("C"), [1, 3000])
        nowMs += 3000
        numbers.refresh()
        XCTAssertFalse(numbers.isOn(second.id))
    }

    // MARK: Through the playback pool, with a real stitch

    func testStartingTheStitchEndsTheNumbersAndRefusesThemWhileItPlays() async throws {
        let group = try await group(["A", "B"])
        let playback = rig.coordinator
        XCTAssertNil(playback.showNumbers(for: group))
        XCTAssertTrue(playback.isShowingNumbers(group.id))
        await waitForNumber("B", 2)

        try await playback.play(group: group, text: "AB", fps: 10, loop: true)
        await waitUntilTrue("the switch stayed on over the stitch") { !playback.isShowingNumbers(group.id) }
        await waitFor("A", [1, 0])
        await waitFor("B", [1, 0])

        XCTAssertEqual(playback.numbersRefusal(for: group), .playing)
        XCTAssertEqual(playback.showNumbers(for: group), .playing)
        await settle()
        XCTAssertEqual(last("A"), [1, 0])

        await playback.pause(group: group)
        XCTAssertEqual(playback.showNumbers(for: group), .playing)

        await playback.stop(group: group)
        XCTAssertNil(playback.numbersRefusal(for: group))
        XCTAssertNil(playback.showNumbers(for: group))
        await waitForNumber("A", 1)
        playback.hideAllNumbers()
    }
}
