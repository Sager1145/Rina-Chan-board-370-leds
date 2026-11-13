import XCTest
import RinaCore
@testable import RinaBoard

/// S5 of the independent review: a line the Debug page writes about a
/// command goes under the board the command was sent to, not the board the
/// page is about when the reply arrives, and a switch of board is not a
/// connection-state change.
@MainActor
final class DebugLogBoardCaptureTests: XCTestCase {
    func testTheReplyLineIsFiledUnderTheBoardTheCommandWentTo() async throws {
        let rig = PeerOutputRig(defaults: makeIsolatedDefaults())
        await rig.connect("AAAA")
        let a = rig.connection("AAAA")
        let debug = DebugViewModel()
        let boardA = DebugLogBoard(id: UUID(), name: "A")
        let boardB = DebugLogBoard(id: UUID(), name: "B")
        debug.logBoard = boardA
        rig.transport("AAAA").holdCmds = ["set_color"]

        let sent = Task { await debug.runCommand(.setColor(hex: "#112233"), connection: a) }
        await waitUntilTrue("the command never reached A") { rig.transport("AAAA").heldCount("set_color") == 1 }
        // The page now shows B while A's reply is still on its way.
        debug.logBoard = boardB
        rig.transport("AAAA").releaseHeld("set_color")
        _ = await sent.value
        debug.logStore.flush()

        let lines = debug.logStore.entries.filter { $0.message.contains("set_color") }
        XCTAssertFalse(lines.isEmpty)
        XCTAssertTrue(lines.allSatisfy { $0.boardID == boardA.id }, "filed under A: \(lines.map { $0.boardName ?? "-" })")
    }

    func testASwitchOfBoardIsNotAConnectionStateChange() {
        let boardA = NSObject(), boardB = NSObject()
        defer { withExtendedLifetime((boardA, boardB)) {} }
        let a = ObjectIdentifier(boardA), b = ObjectIdentifier(boardB)
        XCTAssertTrue(DebugViewModel.isStateChange(from: (a, .disconnected), to: (a, .connected)))
        XCTAssertFalse(DebugViewModel.isStateChange(from: (a, .connected), to: (b, .disconnected)),
                       "the page now shows another board: nothing changed on either")
        XCTAssertFalse(DebugViewModel.isStateChange(from: (a, .connected), to: (a, .connected)))
    }
}
