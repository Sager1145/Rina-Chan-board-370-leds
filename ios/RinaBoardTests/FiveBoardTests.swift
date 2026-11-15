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
                try rig.groups.addMember(groupID: group.id, member: .init(physicalBoardID: id, displayName: id))
            }
            return rig.groups.groups.first { $0.id == group.id }!
        }

        func play(_ group: BoardGroup, text: String = "AB") async throws {
            try await rig.coordinator.play(group: group, text: text, fps: 10, loop: true)
        }

        func commands(_ id: String) -> [String] { rig.transport(id).receivedCmdNames }
        func stops(_ id: String) -> Int { commands(id).filter { $0 == "stop_scroll" }.count }
        func mode(_ id: String) -> OutputArbitration.BoardMode { runtimes.runtime(for: id).mode }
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
        XCTAssertEqual(five.runtimes.runtime(for: "AAAA").stitchSize, 3)
        XCTAssertEqual(five.runtimes.runtime(for: "EEEE").stitchSize, 2)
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
}
