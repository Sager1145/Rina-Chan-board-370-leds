import XCTest
import RinaCore
@testable import RinaBoard

/// M23 of the independent review: the board's settings buttons (B4, B5,
/// B3B1, B3B2, B6) are plain commands. They hold no lease, so they never
/// end the video, performance or lip sync that plays on the board (R5).
@MainActor
final class DebugSettingButtonTests: XCTestCase {
    private var rig: PageRig!

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    private func makeRigPlayingVideo() async throws -> PageRig {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        rig.look(at: "AAAA")
        rig.video.beginBoardOutputForTesting(connection: rig.current)
        XCTAssertEqual(rig.current.output.source, .video)
        return rig
    }

    func testTheBatteryScreenButtonLeavesTheVideoLeaseAlone() async throws {
        let rig = try await makeRigPlayingVideo()
        let lease = rig.current.output.session
        let debug = DebugViewModel()

        for single in [true, false] {
            let sent = await debug.runCommand(.batteryOverlay(singleShot: single), connection: rig.current)
            XCTAssertTrue(sent)
        }

        XCTAssertEqual(rig.current.output.source, .video)
        XCTAssertEqual(rig.current.output.session, lease)
        XCTAssertEqual(rig.boards.transport("AAAA").receivedCmdNames.filter { $0 == "battery_overlay" }.count, 2)
    }

    func testTheButtonCommandsForSettingsLeaveTheVideoLeaseAlone() async throws {
        let rig = try await makeRigPlayingVideo()
        let lease = rig.current.output.session
        let debug = DebugViewModel()

        for code in ["B4", "B5", "B3B1", "B3B2", "B6"] {
            let sent = await debug.runCommand(.button(button: code), connection: rig.current)
            XCTAssertTrue(sent, code)
        }
        XCTAssertEqual(rig.current.output.session, lease, "settings buttons take no lease")

        // The terminal, too.
        for code in ["B4", "B3B2"] {
            debug.monitorInput = #"{"cmd":"button","button":"\#(code)"}"#
            await debug.sendMonitorCommand(connection: rig.current)
        }
        XCTAssertEqual(rig.current.output.session, lease)
    }

    func testAPictureButtonStillTakesTheBoard() async throws {
        let rig = try await makeRigPlayingVideo()
        let debug = DebugViewModel()

        let sent = await debug.runCommand(.button(button: "B1"), connection: rig.current)

        XCTAssertTrue(sent)
        XCTAssertEqual(rig.current.output.source, .debug, "a button that changes the picture is output")
    }

    func testTheCatalogKnowsWhichButtonsAreSettings() {
        XCTAssertFalse(DebugCommandCatalog.takesOutputOwnership(commandName: "button",
                                                                payload: Data(#"{"cmd":"button","button":"b4"}"#.utf8)))
        XCTAssertTrue(DebugCommandCatalog.takesOutputOwnership(commandName: "button",
                                                               payload: Data(#"{"cmd":"button","button":"B2"}"#.utf8)))
        XCTAssertTrue(DebugCommandCatalog.takesOutputOwnership(commandName: "set_mode",
                                                               payload: Data(#"{"cmd":"set_mode"}"#.utf8)))
    }
}
