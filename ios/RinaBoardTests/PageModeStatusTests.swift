import XCTest
import RinaCore
@testable import RinaBoard

/// R1: every page shows the mode of the boards it looks at, and a clear
/// notice when its own action would switch them. Reading it sends nothing.
/// R2: with one connected board that switch asks nothing, on every page.
@MainActor
final class PageModeStatusTests: XCTestCase {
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

    func testEveryPageExposesTheBoardsModeAndAMismatch() async throws {
        let rig = try await makeRig(["AAAA"])
        for page in ContentPage.allCases {
            let status = rig.scope.modeStatus(for: page)
            XCTAssertEqual(status.units.map(\.mode), [.manualFace], "\(page)")
            XCTAssertEqual(status.mismatch, page != .control, "\(page): a face is the control page's own mode")
        }
    }

    func testModeFollowsTheBoardAndBackOnTheOwnPage() async throws {
        let rig = try await makeRig(["AAAA"])
        try await rig.scrollText(on: "AAAA")
        XCTAssertEqual(rig.scope.modeStatus(for: .text).units.map(\.mode), [.textScroll])
        XCTAssertFalse(rig.scope.modeStatus(for: .text).mismatch)
        XCTAssertTrue(rig.scope.modeStatus(for: .control).mismatch)
    }

    func testAScopeOfSeveralUnitsExposesEachUnitsMode() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        try await rig.scrollText(on: "BBBB")
        try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.scope.refresh()
        let status = rig.scope.modeStatus(for: .text)
        XCTAssertEqual(status.summary, .mixed)
        XCTAssertEqual(status.units.count, 2)
        XCTAssertEqual(Set(status.units.map(\.id)), Set(["AAAA", "BBBB"].map(FakeBoardIdentity.uuid)))
        XCTAssertEqual(status.switching.map(\.id), ["AAAA"].map(FakeBoardIdentity.uuid))
    }

    func testAStitchedSetIsOneUnit() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        let group = try rig.boards.target(["AAAA", "BBBB"], mode: .stitched)
        rig.scope.refresh()
        let status = rig.scope.modeStatus(for: .text)
        XCTAssertEqual(status.units.count, 1)
        XCTAssertEqual(status.units.first?.name, group.name)
        XCTAssertEqual(status.units.first?.boardIDs.sorted(), ["AAAA", "BBBB"].map(FakeBoardIdentity.uuid))
    }

    func testWithTwoSavedBoardsAndOneConnectedNoPageActionAsks() async throws {
        let rig = try await makeRig(["AAAA"])
        rig.knownBoards.upsert(KnownBoard(id: "b.local", name: "B", preferredTransport: "wifi", lastHost: "b.local"))
        for action in PageAction.allCases where action.page != .control {
            var ran = false
            rig.confirmations.request(action) { ran = true }
            XCTAssertNil(rig.confirmations.pending, "\(action) asked with one connected board")
            XCTAssertTrue(ran, "\(action)")
        }
    }

    func testWithTwoConnectedBoardsACrossModeActionStillAsks() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        rig.confirmations.request(.sendText) {}
        XCTAssertNotNil(rig.confirmations.pending)
        rig.confirmations.cancel()
    }
}
