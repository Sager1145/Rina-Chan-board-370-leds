import XCTest
@testable import RinaCore

/// `DeviceInfo.bootId`/`.caps` and `BoardCapability` (BOARD_GROUP_SPEC.md
/// §1.1/§2), plus the group-command reply structs and the `scroll_bitmap`
/// END reply's `virtualWidth`/`viewportX` echoes (§1.4).
final class BoardGroupMessagesTests: XCTestCase {
    // MARK: - DeviceInfo / BoardCapability

    func testDeviceInfoDecodesBootIdAndCaps() throws {
        let json = """
        {"ok":true,"device":"rina","fw":"2.0.0","bootId":"a1b2c3d4",\
        "caps":["identify","clock_sample","scroll_view","group_start"]}
        """
        let info = try JSONDecoder().decode(DeviceInfo.self, from: Data(json.utf8))
        XCTAssertEqual(info.bootId, "a1b2c3d4")
        XCTAssertEqual(info.caps, ["identify", "clock_sample", "scroll_view", "group_start"])
        XCTAssertTrue(info.supports(.identify))
        XCTAssertTrue(info.supports(.clockSample))
        XCTAssertTrue(info.supports(.scrollView))
        XCTAssertTrue(info.supports(.groupStart))
    }

    /// Old firmware answers `get_info` without `bootId`/`caps` at all —
    /// decoding must still succeed, and every capability must read as unsupported.
    func testDeviceInfoDecodesWithoutBootIdOrCapsOldFirmware() throws {
        let json = """
        {"ok":true,"device":"rina","fw":"1.9.0","build":"x","ledBackend":"rmt",\
        "ledDma":false,"heapFree":100000,"psramFree":0,"psramSize":0,"uptimeMs":1000,"proto":1}
        """
        let info = try JSONDecoder().decode(DeviceInfo.self, from: Data(json.utf8))
        XCTAssertNil(info.bootId)
        XCTAssertNil(info.caps)
        XCTAssertFalse(info.supports(.identify))
        XCTAssertFalse(info.supports(.clockSample))
        XCTAssertFalse(info.supports(.scrollView))
        XCTAssertFalse(info.supports(.groupStart))
    }

    /// A board that reports only a subset of caps (e.g. mid-rollout firmware).
    func testDeviceInfoPartialCaps() throws {
        let json = """
        {"ok":true,"bootId":"deadbeef","caps":["identify"]}
        """
        let info = try JSONDecoder().decode(DeviceInfo.self, from: Data(json.utf8))
        XCTAssertTrue(info.supports(.identify))
        XCTAssertFalse(info.supports(.groupStart))
    }

    func testBoardCapabilityRawValuesMatchSpec() {
        XCTAssertEqual(BoardCapability.identify.rawValue, "identify")
        XCTAssertEqual(BoardCapability.clockSample.rawValue, "clock_sample")
        XCTAssertEqual(BoardCapability.scrollView.rawValue, "scroll_view")
        XCTAssertEqual(BoardCapability.groupStart.rawValue, "group_start")
        XCTAssertEqual(BoardCapability.group60Fps.rawValue, "group_60fps")
        XCTAssertEqual(BoardCapability.applyFaceFrame.rawValue, "apply_face_frame")
        XCTAssertEqual(BoardCapability.facesGen.rawValue, "faces_gen")
        XCTAssertEqual(BoardCapability.groupTimeline.rawValue, "group_timeline")
    }

    /// `apply_saved_face` carries `frameHex` on current firmware and omits it
    /// on older firmware. Both documents must decode.
    func testCommandReplyDecodesFrameHexWhenPresentAndAbsent() throws {
        let hex = String(repeating: "0a", count: 47)
        let withHex = """
        {"ok":true,"autoFaceId":"face-1","autoFaceIndex":1,\
        "frameEncoding":"packed-lsb-first","frameHex":"\(hex)"}
        """
        let present = try JSONDecoder().decode(CommandReply.self, from: Data(withHex.utf8))
        XCTAssertTrue(present.ok)
        XCTAssertEqual(present.autoFaceId, "face-1")
        XCTAssertEqual(present.autoFaceIndex, 1)
        XCTAssertEqual(present.frameEncoding, "packed-lsb-first")
        XCTAssertEqual(present.frameHex, hex)

        let withoutHex = """
        {"ok":true,"autoFaceId":"face-2","autoFaceIndex":0}
        """
        let absent = try JSONDecoder().decode(CommandReply.self, from: Data(withoutHex.utf8))
        XCTAssertTrue(absent.ok)
        XCTAssertEqual(absent.autoFaceId, "face-2")
        XCTAssertEqual(absent.autoFaceIndex, 0)
        XCTAssertNil(absent.frameHex)
    }

    /// RinaLink v1.3: `renderer.facesGen` decodes into `RendererStatus`.
    func testRendererStatusDecodesFacesGen() throws {
        let json = """
        {"color":"#ff0000","facesGen":9}
        """
        let renderer = try JSONDecoder().decode(RendererStatus.self, from: Data(json.utf8))
        XCTAssertEqual(renderer.facesGen, 9)
    }

    /// Old firmware omits `facesGen` entirely — decoding must still succeed.
    func testRendererStatusDecodesWithoutFacesGen() throws {
        let json = """
        {"color":"#ff0000"}
        """
        let renderer = try JSONDecoder().decode(RendererStatus.self, from: Data(json.utf8))
        XCTAssertNil(renderer.facesGen)
    }

    // MARK: - scroll_bitmap END reply echoes (§1.4)

    func testScrollUploadReplyDecodesViewportEchoes() throws {
        let json = """
        {"ok":true,"frames":150,"width":250,"virtualWidth":110,"viewportX":22}
        """
        let reply = try JSONDecoder().decode(ScrollUploadReply.self, from: Data(json.utf8))
        XCTAssertEqual(reply.width, 250)
        XCTAssertEqual(reply.virtualWidth, 110)
        XCTAssertEqual(reply.viewportX, 22)
    }

    /// Single-board (non-group) uploads never send the viewport fields.
    func testScrollUploadReplyDecodesWithoutViewportFields() throws {
        let json = """
        {"ok":true,"frames":150,"width":250}
        """
        let reply = try JSONDecoder().decode(ScrollUploadReply.self, from: Data(json.utf8))
        XCTAssertEqual(reply.width, 250)
        XCTAssertNil(reply.virtualWidth)
        XCTAssertNil(reply.viewportX)
    }

    // MARK: - Reply structs (§1.2/§1.3/§1.5)

    func testClockSampleReplyDecodes() throws {
        let json = #"{"ok":true,"rxUs":1234567890123,"txUs":1234567890456,"bootId":"a1b2c3d4"}"#
        let reply = try JSONDecoder().decode(ClockSampleReply.self, from: Data(json.utf8))
        XCTAssertEqual(reply.rxUs, 1234567890123)
        XCTAssertEqual(reply.txUs, 1234567890456)
        XCTAssertEqual(reply.bootId, "a1b2c3d4")
    }

    func testGroupStartReplyBootMismatchIsGenericErrorReply() throws {
        // `ERR 409 boot_mismatch` decodes with the shared ErrorReply.
        let json = #"{"ok":false,"error":"boot_mismatch","code":409}"#
        let reply = try JSONDecoder().decode(ErrorReply.self, from: Data(json.utf8))
        XCTAssertEqual(reply.error, "boot_mismatch")
        XCTAssertEqual(reply.code, 409)
    }
}
