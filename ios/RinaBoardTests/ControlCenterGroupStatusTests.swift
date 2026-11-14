import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// F5: the control centre states the targeted group in ONE row (name and
/// kind), under no heading that says "control".
@MainActor
final class ControlCenterGroupStatusTests: XCTestCase {
    private var rig: PageRig!

    override func setUp() async throws { BoardStatusProbe.reset() }
    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    private func mount(mode: BoardGroup.Mode) async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        await rig.boards.connect("BBBB")
        try rig.boards.target(["AAAA", "BBBB"], mode: mode)
        rig.look(at: "AAAA")
        try rig.mount(BoardControlCenterView(isEmbedded: true))
        await rig.settle()
    }

    func testAGroupTargetShowsOneStatusRow() async throws {
        try await mount(mode: .stitched)
        XCTAssertEqual(BoardStatusProbe.count("groupStatusRow"), 1)
    }

    func testAMirrorGroupShowsOneStatusRowToo() async throws {
        try await mount(mode: .mirror)
        XCTAssertEqual(BoardStatusProbe.count("groupStatusRow"), 1)
    }
}
