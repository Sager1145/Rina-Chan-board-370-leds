import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// F1: an item that names a board of a group names the group too.
@MainActor
final class GroupNameOnItemsTests: XCTestCase {
    private var rig: PageRig!

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    private func makeRig(_ ids: [String]) async throws -> PageRig {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ids {
            await rig.boards.connect(id)
            try await rig.boards.connection(id).sendManualFrame(ledFrame(3), reason: "test")
        }
        rig.look(at: ids[0])
        return rig
    }

    func testBannerLinesNameTheTargetedGroupAndThePlace() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        try rig.boards.target(["AAAA", "BBBB"], mode: .stitched)
        rig.scope.refresh()
        let names = rig.scope.banner(for: .control).lines.map(\.name)
        XCTAssertEqual(names.count, 2)
        XCTAssertTrue(names[0].hasSuffix("测试组 1/2"), names[0])
        XCTAssertTrue(names[1].hasSuffix("测试组 2/2"), names[1])
    }

    func testAMirrorGroupNamesItWithoutAPlace() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.scope.refresh()
        let names = rig.scope.banner(for: .control).lines.map(\.name)
        XCTAssertTrue(names.allSatisfy { $0.hasSuffix(" · 测试组") }, "\(names)")
    }

    func testASingleBoardOutsideAnyGroupKeepsItsOwnName() async throws {
        let rig = try await makeRig(["AAAA"])
        rig.scope.refresh()
        XCTAssertFalse(rig.scope.boards[0].name.contains("·"))
    }

    func testAnEngagedStitchLabelsAMemberTheControlTargetDoesNotName() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        let group = try rig.boards.target(["AAAA", "BBBB"], mode: .stitched)
        try await rig.boards.coordinator.play(group: group, text: "AB", fps: 10, loop: true)
        rig.boards.selection.target = .single
        rig.look(at: "AAAA")
        rig.scope.refresh()
        XCTAssertTrue(rig.scope.boards[0].name.hasSuffix("测试组 1/2"), rig.scope.boards[0].name)
    }

    func testARunningMirrorGroupLabelsAMemberTheControlTargetDoesNotName() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        let group = try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        try await rig.boards.coordinator.play(group: group, text: "AB", fps: 10, loop: true)
        rig.boards.selection.target = .single
        rig.look(at: "AAAA")
        rig.scope.refresh()
        XCTAssertEqual(rig.runtimes.engagedGroups().map(\.id), [group.id])
        XCTAssertTrue(rig.scope.boards[0].name.hasSuffix(" · 测试组"), rig.scope.boards[0].name)
        // Arbitration still sees stitches only.
        XCTAssertTrue(rig.runtimes.engagedStitches().isEmpty)
    }
}

/// A3: a board's line says it is uploading while its group STARTS, not only
/// while it rejoins a stitch that plays.
@MainActor
final class StartingStitchLineTests: XCTestCase {
    private var rig: PageRig!

    override func setUp() async throws { BoardStatusProbe.reset() }
    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    private func startHeldStitch() async throws -> (group: BoardGroup, play: Task<Void, Error>) {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ["AAAA", "BBBB"] {
            await rig.boards.connect(id)
            try await rig.boards.connection(id).sendManualFrame(ledFrame(3), reason: "test")
        }
        let group = try rig.boards.target(["AAAA", "BBBB"], mode: .stitched)
        rig.look(at: "AAAA")
        rig.text.text = "Rina"
        rig.boards.transport("BBBB").holdsBlobBegin = true
        let coordinator = rig.boards.coordinator
        let play = Task { @MainActor in try await coordinator.play(group: group, text: "AB", fps: 10, loop: true) }
        await waitUntilTrue("the upload never started", timeout: 10) { rig.boards.transport("BBBB").blobBeginHeldCount > 0 }
        return (group, play)
    }

    private func finish(_ play: Task<Void, Error>) async throws {
        rig.boards.transport("BBBB").releaseBlobBegin()
        try await play.value
    }

    func testAMemberOffersUploadProgressWhileItsGroupStarts() async throws {
        let (_, play) = try await startHeldStitch()
        XCTAssertTrue(rig.boards.coordinator.isStarting)
        guard case .joining? = rig.boards.coordinator.joinOffer(boardID: FakeBoardIdentity.uuid("BBBB")) else {
            return XCTFail("no progress offered while the group starts: \(String(describing: rig.boards.coordinator.joinOffer(boardID: FakeBoardIdentity.uuid("BBBB"))))")
        }
        try await finish(play)
        XCTAssertNil(rig.boards.coordinator.joinOffer(boardID: FakeBoardIdentity.uuid("BBBB")), "playing: nothing to offer")
    }

    func testAControlCentreMemberRowDoesNotRepeatTheProgressItsStatusLineShows() async throws {
        let (group, play) = try await startHeldStitch()
        try rig.mount(List { GroupMemberStatusList(group: group) })
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("joinProgress"), 0)
        try await finish(play)
    }

    func testTheBannerLineShowsTheProgressOfTheBoardThatUploads() async throws {
        let (_, play) = try await startHeldStitch()
        try rig.mount(List { BoardStateCard(page: .text, action: {}) })
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("joinProgress"), 1)
        try await finish(play)
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("joinProgress"), 0)
    }
}
