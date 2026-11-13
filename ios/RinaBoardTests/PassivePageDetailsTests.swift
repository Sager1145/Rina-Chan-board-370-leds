import XCTest
import RinaCore
@testable import RinaBoard

/// S2 of the independent review: a Settings page shown without being opened
/// (the detail column beside the list) is about the board it shows now. The
/// fields and snapshots it holds from the board it showed before are
/// cleared locally, and nothing is asked of any board.
@MainActor
final class PassivePageDetailsTests: XCTestCase {
    func testBoardDetailsOfThePreviousBoardAreClearedWithoutAskingAnyBoard() async throws {
        let rig = PeerOutputRig(defaults: makeIsolatedDefaults())
        await rig.connect("AAAA")
        await rig.connect("BBBB")
        let a = rig.connection("AAAA"), b = rig.connection("BBBB")
        let model = ConnectionViewModel(startBonjourBrowsing: false)
        let keyA = ConnectionViewModel.BoardDetailsKey(connection: ObjectIdentifier(a), generation: a.connectionGeneration)
        let keyB = ConnectionViewModel.BoardDetailsKey(connection: ObjectIdentifier(b), generation: b.connectionGeneration)
        await model.loadBoardDetails(for: keyA, connection: a)
        model.boardNameInput = "A 的名字"
        let asked = rig.transport("BBBB").receivedCmdNames.count

        model.clearBoardDetails(unlessFor: keyB)

        XCTAssertEqual(model.boardNameInput, "", "Save Name must not send A's text to B")
        XCTAssertNil(model.boardFirmware)
        XCTAssertEqual(rig.transport("BBBB").receivedCmdNames.count, asked, "nothing was asked of B")

        // The same board again keeps what was typed.
        model.boardNameInput = "B 的新名字"
        model.clearBoardDetails(unlessFor: keyB)
        XCTAssertEqual(model.boardNameInput, "B 的新名字")

        // Opening the page for B loads its details as usual.
        await model.loadBoardDetails(for: keyB, connection: b)
        XCTAssertEqual(model.boardNameInput, "B 的新名字", "what the person typed is not overwritten")
    }

    func testTheDebugSnapshotsOfThePreviousBoardAreClearedWithoutAskingAnyBoard() async throws {
        let rig = PeerOutputRig(defaults: makeIsolatedDefaults())
        await rig.connect("AAAA")
        await rig.connect("BBBB")
        let a = rig.connection("AAAA")
        let debug = DebugViewModel()
        await debug.pageAppeared(sessionKey: "A", connection: a)
        XCTAssertNotNil(debug.statusUpdatedAt, "A's overview was loaded")
        let asked = rig.transport("BBBB").receivedCmdNames.count

        debug.pageShownPassively(sessionKey: "B")

        XCTAssertNil(debug.statusUpdatedAt)
        XCTAssertTrue(debug.statusRows.isEmpty)
        XCTAssertNil(debug.deviceInfo)
        XCTAssertEqual(rig.transport("BBBB").receivedCmdNames.count, asked)

        // The same board shown again keeps what it holds.
        debug.pageShownPassively(sessionKey: "B")
        // Opened for B, it loads B's own.
        await debug.pageAppeared(sessionKey: "B", connection: rig.connection("BBBB"))
        XCTAssertNotNil(debug.statusUpdatedAt)
    }
}
