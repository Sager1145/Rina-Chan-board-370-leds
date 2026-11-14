import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// One board-status row per window. The page's state card shows the board's
/// mode line only when the page owns it (the control centre is a pop-up, as
/// on iPhone); beside an embedded control centre it keeps just the notice
/// about its own action. Which layouts hand the row over is pinned by the
/// core lane's `BoardStatusPlacementSourceTests`.
@MainActor
final class BoardStatusOwnerTests: XCTestCase {
    private var rig: PageRig!

    override func setUp() async throws {
        BoardStatusProbe.reset()
    }

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    /// A board in the face mode, looked at from the text page: the page's
    /// action would switch it, so the notice is shown too.
    private func mountCard(owner: BoardStatusOwner?) async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        rig.look(at: "AAAA")
        let card = List { BoardStateCard(page: .text, action: {}) }
        if let owner {
            try rig.mount(card.environment(\.boardStatusOwner, owner))
        } else {
            try rig.mount(card)
        }
        await rig.settle()
    }

    func testDefaultOwnerIsThePageSoAPhoneShowsTheRowOnce() async throws {
        XCTAssertEqual(EnvironmentValues().boardStatusOwner, .page)
        try await mountCard(owner: nil)
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 1)
        XCTAssertEqual(BoardStatusProbe.count("notice"), 1)
    }

    func testBesideTheControlCenterThePageKeepsOnlyTheNotice() async throws {
        try await mountCard(owner: .controlCenter)
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 0, "the page repeats the control centre's row")
        XCTAssertEqual(BoardStatusProbe.count("notice"), 1, "the mismatch notice must stay in the page")
    }
}
