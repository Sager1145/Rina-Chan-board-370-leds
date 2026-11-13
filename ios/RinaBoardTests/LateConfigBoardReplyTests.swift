import XCTest
import RinaCore
@testable import RinaBoard

/// S3 of the independent review: a reply to something asked of the old
/// config board is not written into the page of the new one.
@MainActor
final class LateConfigBoardReplyTests: XCTestCase {
    func testALateRenameReplyDoesNotLandInThePageOfTheNewConfigBoard() async throws {
        let defaults = makeIsolatedDefaults()
        let rig = PeerOutputRig(defaults: defaults)
        await rig.connect("AAAA")
        await rig.connect("BBBB")
        let a = rig.connection("AAAA"), b = rig.connection("BBBB")
        let workspace = SettingsWorkspace(initialSelection: .board)
        workspace.boardChanged(to: a)
        rig.transport("AAAA").holdCmds = ["set_device_name"]
        workspace.connection.boardNameInput = "A新名"

        let boards = BoardStore(defaults: defaults)
        let rename = Task {
            await workspace.connection.renameBoard(connection: a, boardStore: boards, groupStore: rig.groups,
                                                   ble: ConfigBoardBLE())
        }
        await waitUntilTrue("the rename never reached A") { rig.transport("AAAA").heldCount("set_device_name") == 1 }
        XCTAssertTrue(workspace.connection.isRenamingBoard)

        workspace.boardChanged(to: b)
        rig.transport("AAAA").releaseHeld("set_device_name")
        await rename.value

        XCTAssertNil(workspace.connection.boardNameStatus, "A's \"renamed\" must not show on B's page")
        XCTAssertFalse(workspace.connection.isRenamingBoard)
        XCTAssertNil(workspace.connection.lastErrorMessage)
    }

    func testALateWiFiProvisionReplyDoesNotMoveTheNewConfigBoardsStage() async throws {
        let rig = PeerOutputRig(defaults: makeIsolatedDefaults())
        await rig.connect("AAAA")
        await rig.connect("BBBB")
        let a = rig.connection("AAAA"), b = rig.connection("BBBB")
        let workspace = SettingsWorkspace(initialSelection: .board)
        workspace.boardChanged(to: a)
        rig.transport("AAAA").holdCmds = ["wifi_set_credentials"]

        let join = Task { await workspace.connection.connectNetwork(ssid: "home", password: "secret", connection: a) }
        await waitUntilTrue("the credentials never reached A") { rig.transport("AAAA").heldCount("wifi_set_credentials") == 1 }
        XCTAssertEqual(workspace.connection.homeProvisionStage, .sendingCredentials)

        workspace.boardChanged(to: b)
        XCTAssertEqual(workspace.connection.homeProvisionStage, .idle, "B's page starts clean")
        rig.transport("AAAA").releaseHeld("wifi_set_credentials")
        await join.value

        XCTAssertEqual(workspace.connection.homeProvisionStage, .idle, "A's progress is not B's")
    }
}
