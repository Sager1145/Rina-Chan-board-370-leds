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
}
