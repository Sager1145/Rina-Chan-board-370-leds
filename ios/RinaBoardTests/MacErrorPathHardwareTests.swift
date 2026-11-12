import CoreBluetooth
import Foundation
import RinaCore
import XCTest
@testable import RinaBoard

#if targetEnvironment(macCatalyst)
/// Serial, opt-in physical negative tests for firmware 98f799e (commits
/// 18e4491 "Fix 44 bugs" and 98f799e "full error message support").
/// Disconnect the interactive app first. Production BLE only.
///
/// Every request here is one the firmware source rejects before it stores or
/// applies anything, or one it clamps (and the test then restores). No valid
/// Wi-Fi credential pair, AP change, reboot or scroll-timeline commit is ever
/// sent. Temporary saved faces are deleted again and the library is compared
/// with the original document.
@MainActor
final class MacErrorPathHardwareTests: XCTestCase {
    private static let tag = "[MacErrorPathHardwareTests]"
    private static var errorsExercised = 0
    private static var specificallyLocalized = 0
    private static var genericFallback = 0
    private static var boardCrashes = 0
    /// 46 bytes of 0x55 plus a last byte that keeps the six unused bits clear.
    private static let temporaryFrameHex = String(repeating: "55", count: 46) + "01"
    private static let temporaryFacePrefix = "errpath_"

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    private struct Original: Codable {
        let id: String
        let status: DeviceStatus
        let frameHex: String
        let faces: FaceDocument
        let scroll: ScrollMeta
        let wifi: WifiStatus
        let name: String?
        let customName: Bool?
        let bootID: String
        var isManual: Bool { status.renderer?.mode == "manual" }
    }
    @MainActor private final class Rig {
        let id: String
        let peripheralID: UUID
        let session: BoardSession
        let ble: BLETransport
        var original: Original?
        var touched = false
        /// Saved-faces generation the board must report; advanced only by a
        /// write this test expects to succeed.
        var expectedFacesGen: Int?
        var faceCountDelta = 0
        var temporaryFaceIDs: [String] = []
        init(id: String, peripheralID: String, sessions: BoardSessionStore) throws {
            self.id = id
            self.peripheralID = try XCTUnwrap(UUID(uuidString: peripheralID))
            session = sessions.session(for: id, name: "RinaBoard-\(id)")
            ble = try XCTUnwrap(session.bleTransport as? BLETransport)
        }
        var connection: BoardConnection { session.connection }
    }

    // MARK: - a. Wi-Fi credential validation

    func testWiFiCredentialValidationRejectsBeforeStoringOnBothBoards() async throws {
        try await runOnBothBoards("wifiCredentialValidation") { rig in
            let original = try XCTUnwrap(rig.original)
            // wifi_manager.cpp: stationCredentialsValid() runs first in
            // wifiManagerSetCredentials / wifiManagerSetHotspotCredentials and
            // returns before any prefs.putString or startStaSelection.
            try self.require((original.wifi.homeSsid ?? "").isEmpty && (original.wifi.hotspotSsid ?? "").isEmpty &&
                             original.wifi.staConnected != true,
                             "\(rig.id): refusing the Wi-Fi negative test: the board already has a station profile or is joined")
            let fakeSSID = "rina-test-nonexistent"
            let longSSID = "rina-test-nonexistent-ssid-33byte"
            try self.require(longSSID.utf8.count == 33, "33-byte SSID fixture is wrong")
            let cases: [(label: String, ssid: String, password: String)] = [
                ("password 1 char", fakeSSID, "s"),
                ("password 5 chars", fakeSSID, "short"),
                ("password 7 chars", fakeSSID, "shortpw"),
                ("password 65 chars", fakeSSID, String(repeating: "x", count: 65)),
                ("password 100 chars", fakeSSID, String(repeating: "x", count: 100)),
                // The SSID rule is only sent together with an invalid password,
                // so the pair is rejected even if the SSID rule were absent.
                ("ssid 33 bytes + password 5 chars", longSSID, "short"),
                ("ssid 33 bytes + password 65 chars", longSSID, String(repeating: "x", count: 65)),
                ("empty ssid + password 5 chars", "", "short")
            ]
            for hotspot in [false, true] {
                for item in cases {
                    try self.require(!self.firmwareWouldAccept(ssid: item.ssid, password: item.password),
                                     "\(rig.id): refusing to send a credential pair that passes firmware validation: \(item.label)")
                    let command: RinaCommand = hotspot
                        ? .wifiSetHotspotCredentials(ssid: item.ssid, password: item.password)
                        : .wifiSetCredentials(ssid: item.ssid, password: item.password)
                    let started = Date()
                    let reply: CommandReply = try await rig.connection.requestReliableDecoding(command)
                    let elapsedMs = Int(Date().timeIntervalSince(started) * 1000)
                    try self.require(reply.ok == false && reply.error == "invalid ssid or password",
                                     "\(rig.id): \(command.name) \(item.label) was not rejected: ok=\(reply.ok) error=\(reply.error ?? "nil")")
                    // Rejected at once: no join attempt sits behind the reply.
                    try self.require(elapsedMs < 3000, "\(rig.id): \(command.name) \(item.label) rejection took \(elapsedMs) ms")
                    try self.require(!BoardConnection.rejectionDetail(reply).isEmpty, "\(rig.id): production rejection detail is empty")
                    try self.record(rig, label: "\(command.name) \(item.label)", wire: "reply", code: reply.code,
                                    raw: reply.error ?? "", shown: RinaErrorText.boardMessage(reply.error, code: reply.code))
                    try await self.verifyWiFiUnchanged(rig, context: "\(command.name) \(item.label)")
                    try await self.verifyUnchanged(rig, context: "\(command.name) \(item.label)")
                    print("\(Self.tag) board=\(rig.id) wifiReject cmd=\(command.name) case=\"\(item.label)\" ssidBytes=\(item.ssid.utf8.count) passwordBytes=\(item.password.utf8.count) rejectMs=\(elapsedMs) stored=false")
                }
            }
            // The app's own call: `command()` turns the ok:false reply into a thrown error.
            var thrown: Error?
            do { _ = try await rig.connection.command(.wifiSetCredentials(ssid: fakeSSID, password: "short")) } catch { thrown = error }
            let productionError = try XCTUnwrap(thrown, "\(rig.id): command(wifi_set_credentials) with a 5-char password did not throw")
            let shown = RinaErrorText.message(for: productionError)
            try self.require(shown.contains(RinaErrorText.boardMessage("invalid ssid or password", code: nil)),
                             "\(rig.id): the thrown command error does not carry the localized Wi-Fi message: \(shown)")
            try self.record(rig, label: "command(wifi_set_credentials) thrown", wire: "reply", code: nil,
                            raw: "invalid ssid or password", shown: shown)
            try await self.verifyWiFiUnchanged(rig, context: "command(wifi_set_credentials)")

            // wifiManagerSetMode validates the mode string before it writes anything.
            let modeReply: CommandReply = try await rig.connection.requestReliableDecoding(.wifiSetMode(mode: "bogus"))
            try self.require(modeReply.ok == false && modeReply.error == "invalid mode",
                             "\(rig.id): wifi_set_mode bogus was not rejected: ok=\(modeReply.ok) error=\(modeReply.error ?? "nil")")
            try self.record(rig, label: "wifi_set_mode bogus", wire: "reply", code: modeReply.code,
                            raw: modeReply.error ?? "", shown: RinaErrorText.boardMessage(modeReply.error, code: modeReply.code))
            try await self.verifyWiFiUnchanged(rig, context: "wifi_set_mode bogus")
            try await self.verifyUnchanged(rig, context: "wifi_set_mode bogus")

            let wifi = try await rig.connection.refreshWifiStatus()
            try self.require((wifi.homeSsid ?? "").isEmpty && (wifi.hotspotSsid ?? "").isEmpty && wifi.staConnected != true &&
                             wifi.mode == original.wifi.mode && wifi.apActive == original.wifi.apActive,
                             "\(rig.id): the board no longer is profile-free in its original hotspot mode")
            print("\(Self.tag) board=\(rig.id) wifiValidation rejected=\(cases.count * 2 + 2) stationProfile=none mode=\(wifi.mode ?? "nil") apActive=\(String(describing: wifi.apActive)) staConnected=\(String(describing: wifi.staConnected))")
            print("\(Self.tag) note board=\(rig.id) wifi_set_ap is not exercised (AP settings must not change); a 33-byte SSID is only sent with an invalid password")
        }
    }

    // MARK: - b. Malformed and out-of-range commands

    func testMalformedAndOutOfRangeCommandsOnBothBoards() async throws {
        try await runOnBothBoards("malformedCommands") { rig in
            let original = try XCTUnwrap(rig.original)
            let renderer = try XCTUnwrap(original.status.renderer)
            let boot = original.bootID

            try await self.reject(rig, "unknown command", payload: self.json(["cmd": "definitely_not_a_command"]),
                                  code: 400, text: "unknown command: definitely_not_a_command")
            try await self.reject(rig, "unknown wifi_ command", payload: self.json(["cmd": "wifi_bogus"]),
                                  code: 400, text: "unknown command: wifi_bogus")
            try await self.reject(rig, "CMD without cmd field", payload: self.json(["hello": 1]),
                                  code: 400, text: "unknown command:", prefix: true)
            try await self.reject(rig, "CMD not JSON", payload: Data("this is not json".utf8),
                                  code: 400, text: "invalid JSON: ", prefix: true)
            try await self.reject(rig, "empty CMD payload", payload: Data(), code: 400, text: "empty CMD payload")

            let identifyText = "identify requires number 1..9 and ttlMs 0..30000"
            try await self.reject(rig, "identify number 0", payload: self.json(["cmd": "identify", "number": 0, "ttlMs": 1000]), code: 400, text: identifyText)
            try await self.reject(rig, "identify number 10", payload: self.json(["cmd": "identify", "number": 10, "ttlMs": 1000]), code: 400, text: identifyText)
            try await self.reject(rig, "identify ttlMs 30001", payload: self.json(["cmd": "identify", "number": 1, "ttlMs": 30001]), code: 400, text: identifyText)
            try await self.reject(rig, "identify ttlMs -1", payload: self.json(["cmd": "identify", "number": 1, "ttlMs": -1]), code: 400, text: identifyText)
            try await self.reject(rig, "identify without number", payload: self.json(["cmd": "identify"]), code: 400, text: identifyText)

            let groupText = "group_start requires atUs (u64), intervalMs 17..2000, startFrame 0..65535"
            try await self.reject(rig, "group_start wrong bootId",
                                  payload: self.json(["cmd": "group_start", "bootId": "00000000", "atUs": 1, "intervalMs": 50]),
                                  code: 409, text: "boot_mismatch")
            try await self.reject(rig, "group_start missing atUs",
                                  payload: self.json(["cmd": "group_start", "bootId": boot, "intervalMs": 50]), code: 400, text: groupText)
            try await self.reject(rig, "group_start atUs as string",
                                  payload: self.json(["cmd": "group_start", "bootId": boot, "atUs": "1", "intervalMs": 50]), code: 400, text: groupText)
            try await self.reject(rig, "group_start intervalMs 16",
                                  payload: self.json(["cmd": "group_start", "bootId": boot, "atUs": 1, "intervalMs": 16]), code: 400, text: groupText)
            try await self.reject(rig, "group_start intervalMs 2001",
                                  payload: self.json(["cmd": "group_start", "bootId": boot, "atUs": 1, "intervalMs": 2001]), code: 400, text: groupText)
            try await self.reject(rig, "group_start startFrame 65536",
                                  payload: self.json(["cmd": "group_start", "bootId": boot, "atUs": 1, "intervalMs": 50, "startFrame": 65536]), code: 400, text: groupText)
            try await self.reject(rig, "group_start startFrame -1",
                                  payload: self.json(["cmd": "group_start", "bootId": boot, "atUs": 1, "intervalMs": 50, "startFrame": -1]), code: 400, text: groupText)
            // A well-formed group_start would start playback on a resident
            // timeline, so it is only sent while the board has none; the
            // firmware then answers 409 no_timeline and changes nothing.
            let meta = try await rig.connection.getScrollMeta()
            let status = try await rig.connection.getStatus()
            if (meta.frameCount ?? 0) == 0, (status.renderer?.scrollFrameCount ?? 0) == 0 {
                try await self.reject(rig, "group_start without a timeline",
                                      payload: self.json(["cmd": "group_start", "bootId": boot, "atUs": 1, "intervalMs": 50]),
                                      code: 409, text: "no_timeline")
                try await self.reject(rig, "group_start startFrame 5 without a timeline",
                                      payload: self.json(["cmd": "group_start", "bootId": boot, "atUs": 1, "intervalMs": 50, "startFrame": 5]),
                                      code: 409, text: "no_timeline")
                print("\(Self.tag) note board=\(rig.id) \"startFrame exceeds frameCount-1\" is not reachable: it needs a resident scroll timeline (frameCount=0 here), and with none the firmware answers 409 no_timeline")
            } else {
                print("\(Self.tag) note board=\(rig.id) skipped well-formed group_start cases: a scroll timeline is resident (frameCount=\(meta.frameCount ?? -1)) and the command would start it")
            }

            try await self.reject(rig, "terminate_other_activities invalid targetMode",
                                  payload: self.json(["cmd": "terminate_other_activities", "targetMode": "bogus"]),
                                  code: 400, text: "invalid targetMode")
            // setMode() returns false before any change and handleCmd sends
            // the empty `err` string: the board gives a code and no text.
            try await self.reject(rig, "set_mode invalid mode", payload: self.json(["cmd": "set_mode", "mode": "bogus"]),
                                  code: 400, text: "")
            try await self.reject(rig, "set_color invalid hex", payload: self.json(["cmd": "set_color", "hex": "not-a-colour"]),
                                  code: 400, text: "color must be #RRGGBB", prefix: true)
            try await self.reject(rig, "set_hint_led led 370", payload: self.json(["cmd": "set_hint_led", "led": 370]),
                                  code: 400, text: "led must be -1 or 0..369")
            try await self.reject(rig, "set_hint_led mirror 999", payload: self.json(["cmd": "set_hint_led", "led": -1, "mirror": 999]),
                                  code: 400, text: "mirror must be -1 or 0..369")
            try await self.reject(rig, "set_device_name 25 bytes",
                                  payload: self.json(["cmd": "set_device_name", "name": String(repeating: "n", count: 25)]),
                                  code: 400, text: "name too long (max 24 bytes)")
            try await self.reject(rig, "apply_saved_face unknown id",
                                  payload: self.json(["cmd": "apply_saved_face", "id": "errpath_missing_face"]),
                                  code: 404, text: "saved face not found: errpath_missing_face")

            // SET_FRAME: all three are rejected before takeOverExternalFrame().
            let truncatedFrame: [UInt8] = [0, 0] + [UInt8](repeating: 0, count: 10)
            var dirtyFrame = [UInt8](repeating: 0, count: 2 + PackedFrame.byteCount)
            dirtyFrame[dirtyFrame.count - 1] = 0xFF
            try await self.reject(rig, "SET_FRAME 1-byte payload", type: .setFrame, payload: Data([0]),
                                  code: 400, text: "SET_FRAME payload too short")
            try await self.reject(rig, "SET_FRAME truncated frame", type: .setFrame, payload: Data(truncatedFrame),
                                  code: 400, text: "SET_FRAME payload truncated")
            try await self.reject(rig, "SET_FRAME unused bits set", type: .setFrame,
                                  payload: Data(dirtyFrame),
                                  code: 400, text: "packed frame has non-zero unused bits")

            // Accepted and clamped, not rejected (led_renderer.cpp setBrightness,
            // faces.cpp setAutoInterval). Each is put back at once.
            let minBrightness = renderer.brightnessMin ?? 10
            let maxBrightness = renderer.brightnessMax ?? 200
            let originalBrightness = try XCTUnwrap(renderer.brightness)
            for (raw, expected) in [(0, minBrightness), (-5, minBrightness), (999, maxBrightness)] {
                _ = try await self.accept(rig, "set_brightness raw=\(raw)", payload: self.json(["cmd": "set_brightness", "raw": raw]))
                let seen = try await rig.connection.getStatus().renderer?.brightness
                _ = try await rig.connection.requestReliable(.setBrightness(raw: originalBrightness))
                try self.require(seen == expected, "\(rig.id): set_brightness raw=\(raw) gave \(String(describing: seen)), expected the clamp \(expected)")
                print("\(Self.tag) note board=\(rig.id) set_brightness raw=\(raw) is accepted and clamped to \(expected), not rejected; restored to \(originalBrightness)")
            }
            let originalInterval = try XCTUnwrap(renderer.autoIntervalMs)
            for (ms, expected) in [(100, 500), (999_999, 10_000)] {
                _ = try await self.accept(rig, "set_auto_interval ms=\(ms)", payload: self.json(["cmd": "set_auto_interval", "ms": ms]))
                let seen = try await rig.connection.getStatus().renderer?.autoIntervalMs
                _ = try await rig.connection.requestReliable(.setAutoInterval(ms: originalInterval))
                try self.require(seen == expected, "\(rig.id): set_auto_interval ms=\(ms) gave \(String(describing: seen)), expected the clamp \(expected)")
                print("\(Self.tag) note board=\(rig.id) set_auto_interval ms=\(ms) is accepted and clamped to \(expected), not rejected; restored to \(originalInterval)")
            }
            try await self.verifyUnchanged(rig, context: "after clamped brightness/interval were restored")

            // apply_saved_face without `id` is accepted: it applies `index`,
            // defaulting to the current face. Only sent when that is a no-op.
            let sorted = original.faces.sortedFaces
            if original.isManual, let index = renderer.autoFaceIndex, sorted.indices.contains(index),
               sorted[index].packedFrame?.hex94 == original.frameHex {
                let reply = try await self.accept(rig, "apply_saved_face without id", payload: self.json(["cmd": "apply_saved_face"]))
                try self.require(reply.autoFaceIndex == index && reply.frameHex?.lowercased() == original.frameHex.lowercased(),
                                 "\(rig.id): apply_saved_face without id applied index \(String(describing: reply.autoFaceIndex)), expected the current \(index)")
                try await Task.sleep(for: .milliseconds(150))
                try await self.verifyUnchanged(rig, context: "apply_saved_face without id")
                print("\(Self.tag) note board=\(rig.id) apply_saved_face without id is accepted (re-applies current index \(index)), not rejected; an out-of-range index wraps modulo the face count and was not sent")
            } else {
                print("\(Self.tag) note board=\(rig.id) skipped apply_saved_face without id: the shown frame is not the current saved face in manual mode, so the accepted command would change the output")
            }

            // e. The only ERR frame the firmware builds by hand is emitJson()'s
            // 507 literal, and in this build it carries "ok":false. No reply
            // can be made to exceed emitJson's 26 KB scratch or overflow its
            // document through a safe request (face_upsert now restarts its
            // reply instead), so the frame is decoded locally, not provoked.
            let literal = Data(#"{"ok":false,"code":507,"error":"JSON response exceeds capacity"}"#.utf8)
            let withoutOK = Data(#"{"code":507,"error":"JSON response exceeds capacity"}"#.utf8)
            for payload in [literal, withoutOK] {
                let decoded = RinaLinkError(errorFramePayload: payload)
                try self.require(decoded.ok == false && decoded.code == 507 && decoded.error == "JSON response exceeds capacity" &&
                                 !RinaErrorText.message(for: decoded).isEmpty, "507 literal did not decode")
            }
            print("\(Self.tag) note board=\(rig.id) ERR 507 \"JSON response exceeds capacity\" notReachableOnBoard=true decodedLocallyWithAndWithoutOk=true shown=\"\(RinaErrorText.message(for: RinaLinkError(errorFramePayload: withoutOK)))\" specific=\(RinaErrorText.isKnownBoardText("JSON response exceeds capacity"))")
            print("\(Self.tag) note board=\(rig.id) not exercised: \"unknown message type\" (the production encoder only sends defined types), button with an unknown code, start_scroll sourceText over 4096 bytes (cannot fit one CMD frame)")
        }
    }

    // MARK: - c. Saved faces

    func testSavedFaceErrorPathsAndReplyOverflowOnBothBoards() async throws {
        try await runOnBothBoards("savedFaces") { rig in
            let original = try XCTUnwrap(rig.original)
            let boot = original.bootID
            let hex = Self.temporaryFrameHex
            let gen0 = try XCTUnwrap(original.status.facesGeneration, "\(rig.id): status has no facesGeneration")
            let originalCount = original.faces.faces.count
            @MainActor func face(_ fields: [String: Any]) throws -> Data {
                try self.json(["cmd": "face_upsert", "face": fields])
            }
            let valid: [String: Any] = ["name": "errpath rejected", "type": "custom", "frameHex": hex]
            func validWith(_ extra: [String: Any]) -> [String: Any] { valid.merging(extra) { _, new in new } }

            // Rejected before the document is read or written.
            try await self.reject(rig, "face_delete without id", payload: self.json(["cmd": "face_delete"]), code: 400, text: "id is required")
            try await self.reject(rig, "face_rename without id", payload: self.json(["cmd": "face_rename", "name": "x"]), code: 400, text: "id is required")
            try await self.reject(rig, "face_rename empty name", payload: self.json(["cmd": "face_rename", "id": "errpath_missing", "name": ""]),
                                  code: 400, text: "name must be 1..64 chars")
            try await self.reject(rig, "face_reorder without ids", payload: self.json(["cmd": "face_reorder"]), code: 400, text: "ids array is required")
            try await self.reject(rig, "face_upsert without face object", payload: self.json(["cmd": "face_upsert"]), code: 400, text: "face object is required")
            try await self.reject(rig, "face_upsert type bogus", payload: face(validWith(["type": "bogus"])), code: 400, text: "face.type must be custom or parts")
            try await self.reject(rig, "face_upsert empty name", payload: face(validWith(["name": ""])), code: 400, text: "face.name must be 1..64 bytes")
            try await self.reject(rig, "face_upsert 65-byte name", payload: face(validWith(["name": String(repeating: "n", count: 65)])),
                                  code: 400, text: "face.name must be 1..64 bytes")
            try await self.reject(rig, "face_upsert short frameHex", payload: face(validWith(["frameHex": "abcd"])), code: 400, text: "face.frameHex must be 94 hex chars")
            try await self.reject(rig, "face_upsert non-hex frameHex", payload: face(validWith(["frameHex": String(repeating: "zz", count: 47)])),
                                  code: 400, text: "face.frameHex contains invalid hex digit")
            try await self.reject(rig, "face_upsert unused bits set", payload: face(validWith(["frameHex": String(repeating: "00", count: 46) + "ff"])),
                                  code: 400, text: "packed frame has non-zero unused bits")
            try await self.reject(rig, "face_upsert custom without frame", payload: face(["name": "errpath rejected", "type": "custom"]),
                                  code: 400, text: "face.frameBytes must be an array")
            try await self.reject(rig, "face_upsert parts without catalog", payload: face(["name": "errpath rejected", "type": "parts"]),
                                  code: 400, text: "unsupported parts catalog/version")
            try await self.reject(rig, "face_upsert createOnly without id", payload: self.json(["cmd": "face_upsert", "createOnly": true, "face": valid]),
                                  code: 400, text: "createOnly requires a stable face id")
            try await self.reject(rig, "face_upsert expect without name",
                                  payload: face(validWith(["id": "errpath_missing", "expect": ["frameHex": hex]])),
                                  code: 400, text: "face.expect.name is required")
            try await self.reject(rig, "face_upsert expect with bad frame",
                                  payload: face(validWith(["id": "errpath_missing", "expect": ["name": "x", "frameHex": "abcd"]])),
                                  code: 400, text: "face.expect: face.frameHex must be 94 hex chars")
            try await self.reject(rig, "face write with expectedBootId only",
                                  payload: self.json(["cmd": "face_delete", "id": "errpath_missing", "expectedBootId": boot]),
                                  code: 400, text: "expectedBootId and expectedGen must be supplied together")
            try await self.reject(rig, "face write with stale expectedGen",
                                  payload: self.json(["cmd": "face_delete", "id": "errpath_missing", "expectedBootId": boot, "expectedGen": gen0 + 7777]),
                                  code: 409, text: "saved faces changed; reload before writing")
            try await self.reject(rig, "face write with wrong expectedBootId",
                                  payload: self.json(["cmd": "face_delete", "id": "errpath_missing", "expectedBootId": "00000000", "expectedGen": gen0]),
                                  code: 409, text: "saved faces changed; reload before writing")

            // Rejected inside mutateFacesDocument, before validate/write.
            try await self.reject(rig, "face_delete unknown id (raw)", payload: self.json(["cmd": "face_delete", "id": "errpath_missing"]),
                                  code: 404, text: "unknown face id")
            try await self.reject(rig, "face_rename unknown id", payload: self.json(["cmd": "face_rename", "id": "errpath_missing", "name": "x"]),
                                  code: 404, text: "unknown face id")
            if originalCount != 1 {
                try await self.reject(rig, "face_reorder incomplete ids", payload: self.json(["cmd": "face_reorder", "ids": ["errpath_missing"]]),
                                      code: 400, text: "ids must list every face exactly once", prefix: true)
            }
            if let builtIn = original.faces.faces.first(where: { $0.type == .default }) {
                try await self.reject(rig, "face_rename default face", payload: self.json(["cmd": "face_rename", "id": builtIn.id, "name": "errpath"]),
                                      code: 400, text: "cannot rename a default face")
                try await self.reject(rig, "face_delete default face", payload: self.json(["cmd": "face_delete", "id": builtIn.id]),
                                      code: 400, text: "cannot delete a default face")
                try await self.reject(rig, "face_upsert over default face", payload: face(validWith(["id": builtIn.id])),
                                      code: 400, text: "cannot overwrite a default face")
            }

            // Reads with an invalid cursor.
            try await self.reject(rig, "GET_FACES offset as string", type: .getFaces, payload: self.json(["offset": "abc"]),
                                  aggregateMore: false, code: 400, text: "invalid faces read cursor")
            try await self.reject(rig, "GET_FACES negative offset", type: .getFaces, payload: self.json(["offset": -1]),
                                  aggregateMore: false, code: 400, text: "invalid faces read cursor")
            try await self.reject(rig, "GET_FACES gen as string", type: .getFaces, payload: self.json(["offset": 0, "gen": "x"]),
                                  aggregateMore: false, code: 400, text: "invalid faces read cursor")
            try await self.reject(rig, "GET_FACES not JSON", type: .getFaces, payload: Data("not json".utf8),
                                  aggregateMore: false, code: 400, text: "invalid faces read cursor")
            try await self.reject(rig, "GET_FACES stale gen", type: .getFaces, payload: self.json(["offset": 0, "gen": gen0 + 7777]),
                                  aggregateMore: false, code: 409, text: "saved_faces.json changed mid-transfer")
            let rejectedSoFar = try FaceDocument(jsonData: await rig.connection.getFaces())
            try self.require(rejectedSoFar == original.faces, "\(rig.id): a rejected face request changed the library")

            // A temporary face through the production API, then conflicts on it.
            let tmpID = "\(Self.temporaryFacePrefix)\(rig.id.suffix(4))_a"
            try self.require(!original.faces.faces.contains { $0.id == tmpID }, "\(rig.id): temporary id \(tmpID) already exists")
            rig.temporaryFaceIDs.append(tmpID)
            let created = try await rig.connection.faceUpsert(
                FaceUpsertPayload(id: tmpID, name: "errpath temp", type: "custom", frameHex: hex), createOnly: true)
            try self.require(created.ok == true && created.count == originalCount + 1, "\(rig.id): temporary face was not created: \(created)")
            rig.faceCountDelta = 1
            rig.expectedFacesGen = try XCTUnwrap(created.gen)
            try await self.verifyUnchanged(rig, context: "temporary face created")

            try await self.rejectOp(rig, "face_upsert createOnly on existing id", code: 409, text: "face id already exists") {
                let reply = try await rig.connection.faceUpsert(
                    FaceUpsertPayload(id: tmpID, name: "errpath duplicate", type: "custom", frameHex: hex), createOnly: true)
                return "reply \(reply)"
            }
            let conflictText = "face changed since it was loaded; reload before overwriting"
            try await self.rejectOp(rig, "face_upsert stale expect name", code: 409, text: conflictText) {
                let reply = try await rig.connection.faceUpsert(FaceUpsertPayload(
                    id: tmpID, name: "errpath overwritten", type: "custom", frameHex: hex,
                    expect: FaceExpectation(name: "not the stored name", frameHex: hex)))
                return "reply \(reply)"
            }
            try await self.rejectOp(rig, "face_upsert stale expect frame", code: 409, text: conflictText) {
                let reply = try await rig.connection.faceUpsert(FaceUpsertPayload(
                    id: tmpID, name: "errpath overwritten", type: "custom", frameHex: hex,
                    expect: FaceExpectation(name: "errpath temp", frameHex: String(repeating: "00", count: 47))))
                return "reply \(reply)"
            }
            try await self.rejectOp(rig, "face_upsert stale expectedGen (production API)", code: 409,
                                    text: "saved faces changed; reload before writing") {
                let reply = try await rig.connection.faceUpsert(
                    FaceUpsertPayload(id: tmpID, name: "errpath overwritten", type: "custom", frameHex: hex),
                    expectedBootId: boot, expectedGen: (created.gen ?? 0) + 7777)
                return "reply \(reply)"
            }
            var document = try FaceDocument(jsonData: await rig.connection.getFaces())
            var stored = try XCTUnwrap(document.faces.first { $0.id == tmpID }, "\(rig.id): temporary face missing")
            try self.require(stored.name == "errpath temp" && stored.packedFrame?.hex94 == hex && document.faces.count == originalCount + 1,
                             "\(rig.id): a rejected overwrite changed the temporary face")
            // Positive control: the matching expectation is accepted.
            let overwritten = try await rig.connection.faceUpsert(FaceUpsertPayload(
                id: tmpID, name: "errpath temp 2", type: "custom", frameHex: hex,
                expect: FaceExpectation(name: "errpath temp", frameHex: hex)))
            try self.require(overwritten.ok == true, "\(rig.id): overwrite with the matching expectation failed: \(overwritten)")
            rig.expectedFacesGen = try XCTUnwrap(overwritten.gen)
            let deleted = try await rig.connection.faceDelete(id: tmpID)
            try self.require(deleted.ok == true && deleted.count == originalCount, "\(rig.id): temporary face delete failed: \(deleted)")
            rig.faceCountDelta = 0
            rig.expectedFacesGen = try XCTUnwrap(deleted.gen)
            rig.temporaryFaceIDs.removeAll { $0 == tmpID }
            try await self.rejectOp(rig, "face_delete of the deleted id (production API)", code: 404, text: "unknown face id") {
                let reply = try await rig.connection.faceDelete(id: tmpID)
                return "reply \(reply)"
            }

            // face_upsert without an id is accepted: the board assigns one.
            let assigned = try await rig.connection.faceUpsert(FaceUpsertPayload(name: "errpath auto id", type: "custom", frameHex: hex))
            try self.require(assigned.ok == true, "\(rig.id): face_upsert without id failed: \(assigned)")
            rig.faceCountDelta = 1
            rig.expectedFacesGen = try XCTUnwrap(assigned.gen)
            document = try FaceDocument(jsonData: await rig.connection.getFaces())
            let originalIDs = Set(original.faces.faces.map(\.id))
            let createdWithoutID = document.faces.first { $0.name == "errpath auto id" && !originalIDs.contains($0.id) }
            let assignedID = try XCTUnwrap(assigned.face?.id ?? createdWithoutID?.id,
                                           "\(rig.id): the face created without an id was not found")
            rig.temporaryFaceIDs.append(assignedID)
            let assignedDelete = try await rig.connection.faceDelete(id: assignedID)
            try self.require(assignedDelete.ok == true, "\(rig.id): deleting \(assignedID) failed")
            rig.faceCountDelta = 0
            rig.expectedFacesGen = try XCTUnwrap(assignedDelete.gen)
            rig.temporaryFaceIDs.removeAll { $0 == assignedID }
            print("\(Self.tag) note board=\(rig.id) face_upsert without id is accepted (board assigned \(assignedID)), not rejected; the rejected form is createOnly without id")

            // 18e4491: a committed upsert whose reply would overflow drops
            // `face` from the reply instead of returning ERR 507. The reply
            // document holds 3072 bytes; a 64-byte name plus a 2600-byte
            // `savedAt` (stored as sent, protocol.cpp handleFaceUpsert) cannot
            // be copied into it next to the 47-entry frameBytes array.
            let bigID = "\(Self.temporaryFacePrefix)\(rig.id.suffix(4))_big"
            let bigName = "errpath-overflow-" + String(repeating: "n", count: 64 - "errpath-overflow-".utf8.count)
            let padding = String(repeating: "p", count: 2600)
            let bigStatus = try await rig.connection.getStatus()
            let bigGen = try XCTUnwrap(bigStatus.facesGeneration)
            let bigFace: [String: Any] = ["id": bigID, "name": bigName, "type": "custom", "frameHex": hex, "savedAt": padding]
            let bigPayload = try self.json([
                "cmd": "face_upsert", "createOnly": true, "expectedBootId": boot, "expectedGen": bigGen, "face": bigFace
            ])
            try self.require(bigName.utf8.count == 64 && bigPayload.count <= RinaLinkFrameConstants.maxPayloadBytes,
                             "\(rig.id): padded face request does not fit one frame (\(bigPayload.count) bytes)")
            rig.temporaryFaceIDs.append(bigID)
            let bigReply: FaceOpReply
            do {
                let frame = try await rig.connection.send(type: .cmd, payload: bigPayload)
                bigReply = try JSONDecoder().decode(FaceOpReply.self, from: frame.payload)
            } catch let error as RinaLinkError {
                throw Failure(message: "\(rig.id): padded face_upsert returned ERR \(String(describing: error.code)) \"\(error.error)\" instead of a committed ok reply")
            }
            try self.require(bigReply.ok == true && bigReply.count == originalCount + 1 && bigReply.gen != nil,
                             "\(rig.id): padded face_upsert did not commit: \(bigReply)")
            rig.faceCountDelta = 1
            rig.expectedFacesGen = bigReply.gen
            try self.require(bigReply.face == nil,
                             "\(rig.id): the padded reply still carried `face`, so the reply did not overflow and the 18e4491 path was not exercised")
            // The app's read-back: a reply without `face` is confirmed from GET_FACES.
            document = try FaceDocument(jsonData: await rig.connection.getFaces())
            stored = try XCTUnwrap(document.faces.first { $0.id == bigID }, "\(rig.id): the committed padded face is missing from the read-back")
            try self.require(stored.name == bigName && stored.type == .custom && stored.packedFrame?.hex94 == hex &&
                             stored.savedAt?.count == padding.count && document.faces.count == originalCount + 1,
                             "\(rig.id): the read-back padded face differs from what was sent")
            try await self.verifyUnchanged(rig, context: "padded face committed")
            let bigDelete = try await rig.connection.faceDelete(id: bigID)
            try self.require(bigDelete.ok == true && bigDelete.count == originalCount, "\(rig.id): deleting the padded face failed: \(bigDelete)")
            rig.faceCountDelta = 0
            rig.expectedFacesGen = try XCTUnwrap(bigDelete.gen)
            rig.temporaryFaceIDs.removeAll { $0 == bigID }
            print("\(Self.tag) board=\(rig.id) upsertReplyOverflow requestBytes=\(bigPayload.count) nameBytes=64 savedAtBytes=\(padding.count) ok=true err507=false faceInReply=false readbackRecovered=true deleted=true")

            let finalDocument = try FaceDocument(jsonData: await rig.connection.getFaces())
            try self.require(finalDocument == original.faces, "\(rig.id): the saved-face library differs from the original after the face tests")
            print("\(Self.tag) board=\(rig.id) savedFaces libraryEqualsOriginal=true faces=\(finalDocument.faces.count) temporaryFacesLeft=0 generation=\(gen0)->\(rig.expectedFacesGen ?? -1)")
        }
    }

    // MARK: - d. Blob framing

    func testBlobFramingErrorsOnBothBoards() async throws {
        try await runOnBothBoards("blobFraming") { rig in
            let original = try XCTUnwrap(rig.original)
            let boot = original.bootID
            let gen0 = try XCTUnwrap(original.status.facesGeneration, "\(rig.id): status has no facesGeneration")
            func chunk(_ offset: UInt32, _ bytes: [UInt8]) -> Data {
                var payload = Data()
                var little = offset.littleEndian
                withUnsafeBytes(of: &little) { payload.append(contentsOf: $0) }
                payload.append(contentsOf: bytes)
                return payload
            }
            let zeroFrame = [UInt8](repeating: 0, count: PackedFrame.byteCount)
            var dirtyFrame = zeroFrame
            dirtyFrame[dirtyFrame.count - 1] = 0xFF

            // No session: all of these are sent through BoardConnection.send,
            // the same call the production uploader uses for each blob frame.
            try await self.reject(rig, "BLOB_CHUNK without a session", type: .blobChunk, payload: chunk(0, zeroFrame),
                                  code: 400, text: "no active blob session")
            try await self.reject(rig, "BLOB_END without a session", type: .blobEnd, payload: self.json([:]),
                                  code: 400, text: "no active blob session")
            try await self.reject(rig, "BLOB_BEGIN empty payload", type: .blobBegin, payload: Data(), code: 400, text: "empty BLOB_BEGIN payload")
            try await self.reject(rig, "BLOB_BEGIN not JSON", type: .blobBegin, payload: Data("not json".utf8), code: 400, text: "invalid BLOB_BEGIN JSON")
            try await self.reject(rig, "BLOB_BEGIN without totalBytes", type: .blobBegin, payload: self.json(["kind": "scroll"]),
                                  code: 400, text: "invalid totalBytes")
            try await self.reject(rig, "BLOB_BEGIN totalBytes -1", type: .blobBegin, payload: self.json(["kind": "scroll", "totalBytes": -1]),
                                  code: 400, text: "invalid totalBytes")
            try await self.reject(rig, "BLOB_BEGIN totalBytes as string", type: .blobBegin, payload: self.json(["kind": "scroll", "totalBytes": "94"]),
                                  code: 400, text: "invalid totalBytes")
            try await self.reject(rig, "BLOB_BEGIN unknown kind", type: .blobBegin, payload: self.json(["kind": "bogus", "totalBytes": 47]),
                                  code: 400, text: "unknown blob kind")
            try await self.reject(rig, "scroll totalBytes not a multiple of 47", type: .blobBegin, payload: self.json(["kind": "scroll", "totalBytes": 48]),
                                  code: 400, text: "scroll totalBytes/totalFrames mismatch")
            try await self.reject(rig, "scroll totalFrames below totalBytes", type: .blobBegin,
                                  payload: self.json(["kind": "scroll", "totalBytes": 94, "totalFrames": 1]),
                                  code: 400, text: "scroll totalBytes/totalFrames mismatch")
            try await self.reject(rig, "scroll 3073 frames", type: .blobBegin,
                                  payload: self.json(["kind": "scroll", "totalBytes": 47 * 3073]), code: 413, text: "too many scroll frames")
            try await self.reject(rig, "scroll_bitmap width 21", type: .blobBegin,
                                  payload: self.json(["kind": "scroll_bitmap", "width": 21, "rows": 18, "totalBytes": 54]),
                                  code: 400, text: "scroll_bitmap width out of range")
            try await self.reject(rig, "scroll_bitmap width 3094", type: .blobBegin,
                                  payload: self.json(["kind": "scroll_bitmap", "width": 3094, "rows": 18, "totalBytes": 18 * 387]),
                                  code: 400, text: "scroll_bitmap width out of range")
            try await self.reject(rig, "scroll_bitmap rows 17", type: .blobBegin,
                                  payload: self.json(["kind": "scroll_bitmap", "width": 100, "rows": 17, "totalBytes": 17 * 13]),
                                  code: 400, text: "scroll_bitmap rows must be 18")
            try await self.reject(rig, "scroll_bitmap totalBytes mismatch", type: .blobBegin,
                                  payload: self.json(["kind": "scroll_bitmap", "width": 100, "rows": 18, "totalBytes": 1]),
                                  code: 400, text: "scroll_bitmap totalBytes mismatch")
            try await self.reject(rig, "scroll_bitmap virtualWidth without viewportX", type: .blobBegin,
                                  payload: self.json(["kind": "scroll_bitmap", "width": 100, "rows": 18, "totalBytes": 18 * 13, "virtualWidth": 44]),
                                  code: 400, text: "scroll_bitmap viewportX/virtualWidth must both be present")
            try await self.reject(rig, "scroll_bitmap virtualWidth 201", type: .blobBegin,
                                  payload: self.json(["kind": "scroll_bitmap", "width": 300, "rows": 18, "totalBytes": 18 * 38, "virtualWidth": 201, "viewportX": 0]),
                                  code: 400, text: "scroll_bitmap virtualWidth out of range")
            try await self.reject(rig, "scroll_bitmap viewportX beyond virtualWidth", type: .blobBegin,
                                  payload: self.json(["kind": "scroll_bitmap", "width": 100, "rows": 18, "totalBytes": 18 * 13, "virtualWidth": 44, "viewportX": 23]),
                                  code: 400, text: "scroll_bitmap viewportX out of range")
            try await self.reject(rig, "scroll_bitmap width below virtualWidth", type: .blobBegin,
                                  payload: self.json(["kind": "scroll_bitmap", "width": 30, "rows": 18, "totalBytes": 18 * 4, "virtualWidth": 44, "viewportX": 0]),
                                  code: 400, text: "scroll_bitmap width must be >= virtualWidth")
            print("\(Self.tag) note board=\(rig.id) scroll_bitmap \"too many scroll frames\" is not reachable: the width limit 3093 gives at most 3072 frames; the 413 is taken from kind scroll")
            try await self.reject(rig, "faces blob over 256 KiB", type: .blobBegin,
                                  payload: self.json(["kind": "faces", "totalBytes": 256 * 1024 + 1]), code: 413, text: "faces document too large")
            try await self.reject(rig, "faces blob with stale expectedGen", type: .blobBegin,
                                  payload: self.json(["kind": "faces", "totalBytes": 16, "expectedBootId": boot, "expectedGen": gen0 + 7777]),
                                  code: 409, text: "saved faces changed; reload before writing")
            try await self.reject(rig, "faces blob with expectedGen only", type: .blobBegin,
                                  payload: self.json(["kind": "faces", "totalBytes": 16, "expectedGen": gen0]),
                                  code: 400, text: "expectedBootId and expectedGen must be supplied together")

            // A two-frame scroll session that is never completed: the frames
            // stay in the session's own buffer and reach the timeline only at
            // a complete BLOB_END, which is never sent.
            let beginFrame = try await rig.connection.send(type: .blobBegin, payload: self.json(["kind": "scroll", "totalBytes": 94, "totalFrames": 2]))
            let begin = try JSONDecoder().decode(BlobBeginReply.self, from: beginFrame.payload)
            try self.require(begin.ok == true && begin.offset == 0, "\(rig.id): two-frame scroll BLOB_BEGIN was not accepted: \(begin)")
            try await self.reject(rig, "BLOB_CHUNK 2-byte payload", type: .blobChunk, payload: Data([0, 0]),
                                  code: 400, text: "BLOB_CHUNK payload too short")
            let wrongOffset = try await self.reject(rig, "BLOB_CHUNK at offset 47 before 0", type: .blobChunk, payload: chunk(47, zeroFrame),
                                                    code: 400, text: "unexpected chunk offset")
            try self.require(wrongOffset.expectedOffset == 0, "\(rig.id): expectedOffset was \(String(describing: wrongOffset.expectedOffset)), expected 0")
            try await self.reject(rig, "scroll chunk of 46 bytes", type: .blobChunk, payload: chunk(0, [UInt8](repeating: 0, count: 46)),
                                  code: 400, text: "scroll chunk must be a multiple of 47 bytes")
            try await self.reject(rig, "chunk beyond declared size", type: .blobChunk, payload: chunk(0, [UInt8](repeating: 0, count: 141)),
                                  code: 413, text: "chunk exceeds declared blob size")
            try await self.reject(rig, "scroll chunk with unused bits set", type: .blobChunk,
                                  payload: chunk(0, dirtyFrame),
                                  code: 400, text: "invalid scroll frame: packed frame has non-zero unused bits")
            // Resync exactly as uploadBlobSerial does: resend at expectedOffset.
            let resyncFrame = try await rig.connection.send(type: .blobChunk, payload: chunk(UInt32(try XCTUnwrap(wrongOffset.expectedOffset)), zeroFrame))
            let resync = try JSONDecoder().decode(BlobChunkReply.self, from: resyncFrame.payload)
            try self.require(resync.ok == true && resync.offset == 47 && resync.frames == 1, "\(rig.id): chunk at expectedOffset was not accepted: \(resync)")
            let repeated = try await self.reject(rig, "BLOB_CHUNK repeated at offset 0", type: .blobChunk, payload: chunk(0, zeroFrame),
                                                 code: 400, text: "unexpected chunk offset")
            try self.require(repeated.expectedOffset == 47, "\(rig.id): expectedOffset was \(String(describing: repeated.expectedOffset)), expected 47")
            try await self.reject(rig, "BLOB_END with one of two frames", type: .blobEnd, payload: self.json(["start": false]),
                                  code: 400, text: "incomplete blob upload")
            try await self.reject(rig, "BLOB_CHUNK after the failed end", type: .blobChunk, payload: chunk(47, zeroFrame),
                                  code: 400, text: "no active blob session")
            let abortFrame = try await rig.connection.send(type: .blobAbort, payload: Data(), timeout: 2)
            let abort = try JSONDecoder().decode(CommandReply.self, from: abortFrame.payload)
            try self.require(abort.ok, "\(rig.id): BLOB_ABORT was not acknowledged")
            let meta = try await rig.connection.getScrollMeta()
            try self.require((meta.frameCount ?? 0) == (original.scroll.frameCount ?? 0) && meta.firmwareScrollActive != true &&
                             meta.scrollTimelineId == original.scroll.scrollTimelineId,
                             "\(rig.id): the abandoned upload changed the scroll timeline")
            print("\(Self.tag) board=\(rig.id) blobSession expectedOffsetAfterWrongOffset=0 resyncChunkAccepted=true expectedOffsetAfterRepeat=47 incompleteEndRejected=true timelineFrames=\(meta.frameCount ?? 0) committed=false")
            print("\(Self.tag) note board=\(rig.id) the production uploader's own resync branch (BoardConnection.uploadBlobSerial) is not provoked: it only fires when the board's offset moves under a running upload, and completing an upload would commit a scroll timeline that only a reboot clears. The same 400 + expectedOffset reply is decoded here by the production RinaLinkError path and the resend at expectedOffset is accepted.")
        }
    }

    // MARK: - Scaffold

    private func runOnBothBoards(_ scenario: String, _ body: @MainActor (Rig) async throws -> Void) async throws {
        let environment = ProcessInfo.processInfo.environment
        func enabled(_ key: String) -> Bool {
            environment[key] == "1" || environment["TEST_RUNNER_\(key)"] == "1"
        }
        guard enabled("RINA_MAC_HARDWARE_TESTS"), enabled("RINA_MAC_ERROR_PATH_TESTS") else {
            throw XCTSkip("Set TEST_RUNNER_RINA_MAC_HARDWARE_TESTS=1 and TEST_RUNNER_RINA_MAC_ERROR_PATH_TESTS=1; run serially")
        }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("rina-error-path-\(UUID())")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessions = BoardSessionStore()
        let rigs = [
            try Rig(id: "80B54EF48E09", peripheralID: "6F2161EE-AFE4-5C51-758C-B358FA08DDDE", sessions: sessions),
            try Rig(id: "80B54EF74801", peripheralID: "3747C06D-B6B5-815B-9B46-B77CF2070CCE", sessions: sessions)
        ]
        let scanner = try XCTUnwrap(sessions.scanner as? BLETransport)
        let exercisedBefore = Self.errorsExercised
        var testError: Error?
        do {
            try await connect(rigs, scanner: scanner)
            for rig in rigs {
                let status = try await rig.connection.getStatus()
                let scroll = try await rig.connection.getScrollMeta()
                let info = try await rig.connection.requestReliable(.getInfo)
                let wifi = try await rig.connection.refreshWifiStatus()
                let renderer = try XCTUnwrap(status.renderer)
                try require(["manual", "auto"].contains(renderer.mode ?? "") && scroll.firmwareScrollActive != true &&
                            renderer.firmwareScrollActive != true && renderer.firmwareScrollPaused != true && renderer.groupTimed != true &&
                            !["video", "performance", "lipSync", "text"].contains(renderer.outputMode ?? ""),
                            "\(rig.id): admission requires idle manual or auto output; active original media cannot be backed up")
                try require(status.wifi?.staConnected != true && wifi.staConnected != true, "\(rig.id): this suite requires the agreed AP-only state")
                let faces = try FaceDocument(jsonData: await rig.connection.getFaces())
                try require(!faces.faces.contains { $0.id.hasPrefix(Self.temporaryFacePrefix) },
                            "\(rig.id): a face with the temporary prefix \(Self.temporaryFacePrefix) already exists; refusing to run")
                rig.original = Original(id: rig.id, status: status, frameHex: try await rig.connection.getFrame().hex94, faces: faces,
                                        scroll: scroll, wifi: wifi, name: info.name, customName: info.customName,
                                        bootID: try XCTUnwrap(info.bootId))
                rig.expectedFacesGen = status.facesGeneration
                print("\(Self.tag) board=\(rig.id) scenario=\(scenario) original mode=\(renderer.mode ?? "nil") faceIndex=\(renderer.autoFaceIndex ?? -1) faceCount=\(renderer.autoFaceCount ?? -1) brightness=\(renderer.brightness ?? -1) color=\(renderer.color ?? "nil") intervalMs=\(renderer.autoIntervalMs ?? -1) wifiMode=\(wifi.mode ?? "nil") homeSsidEmpty=\((wifi.homeSsid ?? "").isEmpty) scrollFrames=\(scroll.frameCount ?? 0) bootId=\(info.bootId ?? "nil") facesGen=\(status.facesGeneration ?? -1)")
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(rigs.compactMap(\.original)).write(to: scratch.appendingPathComponent("originals.json"), options: .atomic)
            for rig in rigs {
                rig.touched = true
                try await body(rig)
                try await verifyUnchanged(rig, context: "end of \(scenario)")
                try await verifyWiFiUnchanged(rig, context: "end of \(scenario)")
                let originalFaces = try XCTUnwrap(rig.original).faces
                let faces = try FaceDocument(jsonData: await rig.connection.getFaces())
                try require(faces == originalFaces, "\(rig.id): saved faces differ from the original at the end of \(scenario)")
                print("\(Self.tag) board=\(rig.id) scenario=\(scenario) complete stateUnchanged=true bootIdUnchanged=true facesEqualOriginal=true")
            }
        } catch { testError = error }

        // Uncancelled cleanup still runs if a phase throws/cancels.
        let cleanup = Task.detached { @MainActor in
            scanner.stopScan()
            var failures: [String] = []
            for rig in rigs {
                if rig.touched, let original = rig.original {
                    do { try await self.restore(rig, original: original) }
                    catch { failures.append("\(rig.id): restoration: \(error.localizedDescription)") }
                }
                rig.connection.disconnect(userInitiated: true)
                do {
                    let terminal = try await rig.ble.disconnectAndWait(timeout: 8)
                    if !terminal { failures.append("\(rig.id): terminal BLE disconnect unconfirmed") }
                    print("\(Self.tag) board=\(rig.id) terminalDisconnectConfirmed=\(terminal)")
                } catch { failures.append("\(rig.id): disconnect: \(error.localizedDescription)") }
            }
            return failures
        }
        let cleanupFailures = await cleanup.value
        for failure in cleanupFailures { XCTFail(failure) }
        print("\(Self.tag) summary scenario=\(scenario) scenarioErrors=\(Self.errorsExercised - exercisedBefore) errorsExercised=\(Self.errorsExercised) specificallyLocalized=\(Self.specificallyLocalized) genericFallback=\(Self.genericFallback) boardCrashes=\(Self.boardCrashes)")
        if let testError { throw testError }
        try require(cleanupFailures.isEmpty, cleanupFailures.joined(separator: "; "))
    }

    private func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(message: message) }
    }
    private func wait(_ label: String, timeout: TimeInterval = 8,
                      condition: @MainActor () async throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            try Task.checkCancellation()
            if try await condition() { return }
            try require(Date() < deadline, "Timed out: \(label)")
            try await Task.sleep(for: .milliseconds(100))
        }
    }
    private func connect(_ rigs: [Rig], scanner: BLETransport) async throws {
        try await wait("Bluetooth scan readiness", timeout: 35) {
            try self.require(CBManager.authorization != .denied && CBManager.authorization != .restricted, "Mac host Bluetooth permission denied")
            if !scanner.isScanning { scanner.startScan() }
            return scanner.isScanning
        }
        try await wait("Exact two physical advertisements", timeout: 35) {
            rigs.allSatisfy { rig in scanner.discoveredPeripherals.contains { $0.advertisedName == "RinaBoard-\(rig.id)" } }
        }
        scanner.stopScan()
        for rig in rigs {
            // CoreBluetooth peripheral UUIDs are per host/app context, so the
            // hard-coded ones are not stable: resolve by the advertised name
            // (as MacExtraStressHardwareTests does); the handshake below still
            // proves the physical board id.
            rig.ble.peripheralIdentifier = try XCTUnwrap(scanner.discoveredPeripherals.first { $0.advertisedName == "RinaBoard-\(rig.id)" }?.id)
            try require(await rig.connection.connect(using: rig.ble), "\(rig.id): production BLE handshake: \(rig.connection.lastError ?? "failed")")
            try require(rig.connection.boardIdentity == rig.id && rig.connection.transportKind == .bluetooth, "\(rig.id): physical identity/carrier mismatch")
        }
    }
    private func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
    /// wifi_manager.cpp stationCredentialsValid(), byte for byte.
    private func firmwareWouldAccept(ssid: String, password: String) -> Bool {
        let ssidBytes = ssid.utf8.count
        let passwordBytes = password.utf8.count
        return ssidBytes >= 1 && ssidBytes <= 32 && (passwordBytes == 0 || (passwordBytes >= 8 && passwordBytes <= 64))
    }

    // MARK: - Rejections

    /// One table line per rejected request, and the running totals.
    private func record(_ rig: Rig, label: String, wire: String, code: Int?, raw: String, shown: String) throws {
        let specific = RinaErrorText.isKnownBoardText(raw)
        try require(!shown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(rig.id): \(label): the user-facing text is empty")
        try require(!shown.contains("RinaLinkError("), "\(rig.id): \(label): the user-facing text is a raw value dump: \(shown)")
        Self.errorsExercised += 1
        if specific { Self.specificallyLocalized += 1 } else { Self.genericFallback += 1 }
        print("\(Self.tag) error board=\(rig.id) case=\"\(label)\" wire=\(wire) code=\(code.map { "\($0)" } ?? "nil") raw=\"\(raw)\" shown=\"\(shown)\" specific=\(specific)")
    }

    /// Runs `operation`, which must end in a type 0xFF error frame decoded by
    /// the production broker into `RinaLinkError`. `operation` returns a
    /// description of what came back when the board accepted the request.
    @discardableResult
    private func rejectOp(_ rig: Rig, _ label: String, code: Int, text: String, prefix: Bool = false, verify: Bool = true,
                          _ operation: @MainActor () async throws -> String) async throws -> RinaLinkError {
        var caught: RinaLinkError?
        var accepted = ""
        do { accepted = try await operation() } catch let error as RinaLinkError { caught = error }
        guard let error = caught else {
            throw Failure(message: "\(rig.id): \(label): expected ERR \(code) \"\(text)\" but the board accepted the request: \(accepted)")
        }
        try require(error.ok == false && error.code == code,
                    "\(rig.id): \(label): expected code \(code), got \(String(describing: error.code)) \"\(error.error)\"")
        try require(prefix ? error.error.hasPrefix(text) : error.error == text,
                    "\(rig.id): \(label): expected error text \(prefix ? "starting with " : "")\"\(text)\", got \"\(error.error)\"")
        let shown = RinaErrorText.message(for: error)
        try require(shown == error.errorDescription, "\(rig.id): \(label): RinaErrorText and RinaLinkError.errorDescription disagree")
        try record(rig, label: label, wire: "ERR", code: error.code, raw: error.error, shown: shown)
        if verify { try await verifyUnchanged(rig, context: label) }
        return error
    }

    /// A raw frame through `BoardConnection.send`, the call every production
    /// request and blob frame goes through.
    @discardableResult
    private func reject(_ rig: Rig, _ label: String, type: RinaLinkMessageType = .cmd, payload: Data, aggregateMore: Bool = true,
                        code: Int, text: String, prefix: Bool = false, verify: Bool = true) async throws -> RinaLinkError {
        try await rejectOp(rig, label, code: code, text: text, prefix: prefix, verify: verify) {
            let frame = try await rig.connection.send(type: type, payload: payload, aggregateMore: aggregateMore)
            return String(data: frame.payload.prefix(200), encoding: .utf8) ?? "<\(frame.payload.count) bytes>"
        }
    }

    /// A raw CMD the firmware source accepts.
    private func accept(_ rig: Rig, _ label: String, payload: Data) async throws -> CommandReply {
        do {
            let frame = try await rig.connection.send(type: .cmd, payload: payload)
            let reply = try JSONDecoder().decode(CommandReply.self, from: frame.payload)
            try require(reply.ok, "\(rig.id): \(label): expected ok:true, got \(reply.error ?? "ok:false")")
            return reply
        } catch let error as RinaLinkError {
            throw Failure(message: "\(rig.id): \(label): the firmware source accepts this request, but the board answered ERR \(String(describing: error.code)) \"\(error.error)\"")
        }
    }

    // MARK: - State checks

    /// The board still answers, did not reboot, and shows what it showed.
    private func verifyUnchanged(_ rig: Rig, context: String) async throws {
        let original = try XCTUnwrap(rig.original)
        let status = try await rig.connection.getStatus()
        let info = try await rig.connection.requestReliable(.getInfo)
        if info.bootId != original.bootID {
            Self.boardCrashes += 1
            throw Failure(message: "\(rig.id): \(context): bootId changed \(original.bootID) -> \(info.bootId ?? "nil"); the board restarted")
        }
        let now = try XCTUnwrap(status.renderer)
        let then = try XCTUnwrap(original.status.renderer)
        try require(now.mode == then.mode && now.brightness == then.brightness && now.color?.uppercased() == then.color?.uppercased() &&
                    now.autoIntervalMs == then.autoIntervalMs && now.firmwareScrollActive != true && now.groupTimed != true &&
                    (now.scrollFrameCount ?? 0) == (then.scrollFrameCount ?? 0),
                    "\(rig.id): \(context): runtime state changed: mode=\(now.mode ?? "nil") brightness=\(now.brightness ?? -1) color=\(now.color ?? "nil") intervalMs=\(now.autoIntervalMs ?? -1) scrollActive=\(String(describing: now.firmwareScrollActive)) scrollFrames=\(now.scrollFrameCount ?? 0)")
        try require(now.autoFaceCount == then.autoFaceCount.map { $0 + rig.faceCountDelta },
                    "\(rig.id): \(context): face count is \(now.autoFaceCount ?? -1), expected \((then.autoFaceCount ?? -1) + rig.faceCountDelta)")
        if let expected = rig.expectedFacesGen {
            try require(status.facesGeneration == expected,
                        "\(rig.id): \(context): saved-faces generation is \(status.facesGeneration ?? -1), expected \(expected): a rejected request wrote the library")
        }
        try require(info.name == original.name && info.customName == original.customName, "\(rig.id): \(context): the board name changed")
        try require(status.wifi?.mode == original.status.wifi?.mode && status.wifi?.homeSsid == original.status.wifi?.homeSsid &&
                    status.wifi?.hotspotSsid == original.status.wifi?.hotspotSsid && status.wifi?.apSsid == original.status.wifi?.apSsid &&
                    status.wifi?.staConnected != true,
                    "\(rig.id): \(context): Wi-Fi state changed")
        if original.isManual {
            try require(now.autoFaceIndex == then.autoFaceIndex, "\(rig.id): \(context): face index changed to \(now.autoFaceIndex ?? -1)")
            let frame = try await rig.connection.getFrame()
            try require(frame.hex94 == original.frameHex, "\(rig.id): \(context): the displayed frame changed")
        }
    }

    private func verifyWiFiUnchanged(_ rig: Rig, context: String) async throws {
        let original = try XCTUnwrap(rig.original).wifi
        let wifi = try await rig.connection.refreshWifiStatus()
        try require(wifi.mode == original.mode && wifi.homeSsid == original.homeSsid && wifi.hotspotSsid == original.hotspotSsid &&
                    wifi.staConnected != true && wifi.apActive == original.apActive && wifi.apSsid == original.apSsid &&
                    wifi.apIp == original.apIp && wifi.activeProfile == original.activeProfile,
                    "\(rig.id): \(context): Wi-Fi changed: mode=\(wifi.mode ?? "nil") homeSsid=\(wifi.homeSsid ?? "nil") hotspotSsid=\(wifi.hotspotSsid ?? "nil") staConnected=\(String(describing: wifi.staConnected)) apActive=\(String(describing: wifi.apActive))")
    }

    // MARK: - Restoration

    private func restore(_ rig: Rig, original: Original) async throws {
        let connection = rig.connection
        connection.output.invalidate()
        var failures: [String] = []
        func attempt(_ label: String, _ operation: () async throws -> Void) async {
            do { try await operation() } catch { failures.append("\(label): \(error.localizedDescription)") }
        }
        let renderer = try XCTUnwrap(original.status.renderer)
        await attempt("abort any blob session") {
            _ = try await connection.send(type: .blobAbort, payload: Data(), timeout: 2)
        }
        await attempt("station profiles") {
            // Only reached if the firmware stored a pair the source says it
            // rejects. Remove exactly what this test added and report it.
            let wifi = try await connection.refreshWifiStatus()
            var stored: [String] = []
            if (original.wifi.homeSsid ?? "").isEmpty, !(wifi.homeSsid ?? "").isEmpty {
                _ = try await connection.requestReliable(.wifiClearCredentials)
                stored.append("home")
            }
            if (original.wifi.hotspotSsid ?? "").isEmpty, !(wifi.hotspotSsid ?? "").isEmpty {
                _ = try await connection.requestReliable(.wifiClearHotspotCredentials)
                stored.append("hotspot")
            }
            try self.require(stored.isEmpty, "the board stored a rejected test credential pair (\(stored.joined(separator: ","))); it was cleared again")
        }
        let status = try? await connection.getStatus()
        await attempt("mode") {
            if status?.renderer?.mode != renderer.mode, let mode = renderer.mode {
                _ = try await connection.requestReliable(.setMode(mode: mode))
            }
        }
        await attempt("brightness") {
            if status?.renderer?.brightness != renderer.brightness {
                _ = try await connection.requestReliable(.setBrightness(raw: XCTUnwrap(renderer.brightness)))
            }
        }
        await attempt("color") {
            if status?.renderer?.color?.uppercased() != renderer.color?.uppercased() {
                _ = try await connection.requestReliable(.setColor(hex: XCTUnwrap(renderer.color)))
            }
        }
        await attempt("auto interval") {
            if status?.renderer?.autoIntervalMs != renderer.autoIntervalMs {
                _ = try await connection.requestReliable(.setAutoInterval(ms: XCTUnwrap(renderer.autoIntervalMs)))
            }
        }
        await attempt("temporary faces and original full face JSON") {
            var document = try FaceDocument(jsonData: await connection.getFaces())
            let strays = document.faces.filter { face in
                (face.id.hasPrefix(Self.temporaryFacePrefix) || rig.temporaryFaceIDs.contains(face.id)) &&
                    !original.faces.faces.contains { $0.id == face.id }
            }
            for stray in strays {
                _ = try await connection.faceDelete(id: stray.id)
                print("\(Self.tag) board=\(rig.id) cleanup deletedTemporaryFace=\(stray.id)")
            }
            if !strays.isEmpty { document = try FaceDocument(jsonData: await connection.getFaces()) }
            if document != original.faces {
                try await connection.saveFaces(document: original.faces)
            }
        }
        await attempt("original name") {
            let info = try await connection.requestReliable(.getInfo)
            if info.name != original.name || info.customName != original.customName {
                _ = try await connection.requestReliable(.setDeviceName(name: original.customName == true ? (original.name ?? "") : ""))
            }
        }
        if original.isManual {
            await attempt("saved face index") {
                let current = try await connection.getStatus()
                if current.renderer?.autoFaceIndex != renderer.autoFaceIndex,
                   let index = renderer.autoFaceIndex, original.faces.sortedFaces.indices.contains(index) {
                    _ = try await connection.requestReliable(.applySavedFace(index: index, id: original.faces.sortedFaces[index].id,
                                                                             reason: "error_path_restore", playback: "idle"))
                }
            }
            await attempt("original frame") {
                let frame = try XCTUnwrap(PackedFrame(hex94: original.frameHex))
                if try await connection.getFrame() != frame {
                    try await Task.sleep(for: .milliseconds(200))
                    _ = try await connection.setFrame(frame, playback: .idle, reason: renderer.lastReason ?? "error_path_restore")
                    try self.require(try await connection.getFrame() == frame, "Original displayed frame differs")
                }
            }
        }
        await attempt("final readback") {
            let status = try await connection.getStatus()
            let info = try await connection.requestReliable(.getInfo)
            let scroll = try await connection.getScrollMeta()
            let wifi = try await connection.refreshWifiStatus()
            let faces = try FaceDocument(jsonData: await connection.getFaces())
            try self.require(status.renderer?.brightness == renderer.brightness && status.renderer?.color?.uppercased() == renderer.color?.uppercased() &&
                             status.renderer?.autoIntervalMs == renderer.autoIntervalMs && status.renderer?.mode == renderer.mode &&
                             status.renderer?.autoFaceCount == renderer.autoFaceCount && status.renderer?.firmwareScrollActive != true &&
                             (!original.isManual || status.renderer?.autoFaceIndex == renderer.autoFaceIndex),
                             "Original runtime face/brightness/color/interval/mode restoration failed")
            try self.require(faces == original.faces && info.name == original.name && info.customName == original.customName,
                             "Full saved-face JSON/name differs from the original")
            try self.require((scroll.frameCount ?? 0) == (original.scroll.frameCount ?? 0) && scroll.firmwareScrollActive != true,
                             "Scroll timeline differs from the original")
            try self.require(wifi.mode == original.wifi.mode && wifi.homeSsid == original.wifi.homeSsid &&
                             wifi.hotspotSsid == original.wifi.hotspotSsid && wifi.apSsid == original.wifi.apSsid && wifi.staConnected != true,
                             "Original Wi-Fi state differs")
            if info.bootId != original.bootID {
                Self.boardCrashes += 1
                throw Failure(message: "bootId changed \(original.bootID) -> \(info.bootId ?? "nil"); the board restarted during the test")
            }
            print("\(Self.tag) board=\(rig.id) restored mode=\(status.renderer?.mode ?? "nil") faceIndex=\(status.renderer?.autoFaceIndex ?? -1) faceCount=\(status.renderer?.autoFaceCount ?? -1) brightness=\(status.renderer?.brightness ?? -1) color=\(status.renderer?.color ?? "nil") intervalMs=\(status.renderer?.autoIntervalMs ?? -1) wifiMode=\(wifi.mode ?? "nil") homeSsidEmpty=\((wifi.homeSsid ?? "").isEmpty) scrollFrames=\(scroll.frameCount ?? 0) bootIdUnchanged=true")
        }
        try require(failures.isEmpty, failures.joined(separator: "; "))
        print("\(Self.tag) board=\(rig.id) originalFacesNameWiFiRuntimeRestored=true")
    }
}
#endif
