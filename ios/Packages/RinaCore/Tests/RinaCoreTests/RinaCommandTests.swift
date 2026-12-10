import XCTest
@testable import RinaCore

final class RinaCommandTests: XCTestCase {
    func testSetColorEncodesCmdAndHex() throws {
        let data = try RinaCommand.setColor(hex: "#ec3fc7").encode()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?["cmd"] as? String, "set_color")
        XCTAssertEqual(obj?["hex"] as? String, "#ec3fc7")
    }

    func testApplySavedFaceIncludesOptionalFields() throws {
        let data = try RinaCommand.applySavedFace(index: 3, id: nil, reason: "manual", playback: "idle").encode()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?["index"] as? Int, 3)
        XCTAssertEqual(obj?["reason"] as? String, "manual")
        XCTAssertEqual(obj?["playback"] as? String, "idle")
        XCTAssertNil(obj?["id"])
        XCTAssertNil(obj?["expectedGen"])
        XCTAssertNil(obj?["expectedBootId"])
    }

    func testApplySavedFaceByIdEncodesIdGenAndBootIdWithoutIndex() throws {
        let data = try RinaCommand.applySavedFace(index: nil, id: "face_07", reason: nil, playback: nil,
                                                  expectedGen: 5, expectedBootId: "abc123").encode()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?["id"] as? String, "face_07")
        XCTAssertEqual(obj?["expectedGen"] as? Int, 5)
        XCTAssertEqual(obj?["expectedBootId"] as? String, "abc123")
        XCTAssertNil(obj?["index"])
    }

    func testApplySavedFaceByIdWithoutExpectedGenOmitsIt() throws {
        let data = try RinaCommand.applySavedFace(index: nil, id: "face_07", reason: nil, playback: nil).encode()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?["id"] as? String, "face_07")
        XCTAssertNil(obj?["index"])
        XCTAssertNil(obj?["expectedGen"])
        XCTAssertNil(obj?["expectedBootId"])
    }

    func testApplySavedFaceEncodesIdWhenSetAndOmitsWhenNil() throws {
        let withId = try JSONSerialization.jsonObject(
            with: RinaCommand.applySavedFace(index: 3, id: "abc123", reason: nil, playback: nil).encode()
        ) as? [String: Any]
        XCTAssertEqual(withId?["index"] as? Int, 3)
        XCTAssertEqual(withId?["id"] as? String, "abc123")

        let withoutId = try JSONSerialization.jsonObject(
            with: RinaCommand.applySavedFace(index: 3, id: nil, reason: nil, playback: nil).encode()
        ) as? [String: Any]
        XCTAssertEqual(withoutId?["index"] as? Int, 3)
        XCTAssertNil(withoutId?["id"])
    }

    func testSetHintLEDEncodesLedAndMinusOneToClear() throws {
        let set = try JSONSerialization.jsonObject(with: RinaCommand.setHintLED(led: 57).encode()) as? [String: Any]
        XCTAssertEqual(set?["cmd"] as? String, "set_hint_led")
        XCTAssertEqual(set?["led"] as? Int, 57)
        let clear = try JSONSerialization.jsonObject(with: RinaCommand.setHintLED(led: nil).encode()) as? [String: Any]
        XCTAssertEqual(clear?["led"] as? Int, -1)
        XCTAssertNil(set?["mirror"])
    }

    func testSetHintLEDEncodesMirrorOnlyWithAnLED() throws {
        let pair = try JSONSerialization.jsonObject(with: RinaCommand.setHintLED(led: 57, mirror: 60).encode()) as? [String: Any]
        XCTAssertEqual(pair?["led"] as? Int, 57)
        XCTAssertEqual(pair?["mirror"] as? Int, 60)
        let clear = try JSONSerialization.jsonObject(with: RinaCommand.setHintLED(led: nil, mirror: 60).encode()) as? [String: Any]
        XCTAssertEqual(clear?["led"] as? Int, -1)
        XCTAssertNil(clear?["mirror"])
    }

    func testScrollSeekEncodesFrameIndex() throws {
        let data = try RinaCommand.scrollSeek(frameIndex: 42).encode()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?["cmd"] as? String, "scroll_seek")
        XCTAssertEqual(obj?["frameIndex"] as? Int, 42)
    }

    func testSetScrollLoopEncodesBool() throws {
        let data = try RinaCommand.setScrollLoop(loop: false).encode()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?["cmd"] as? String, "set_scroll_loop")
        XCTAssertEqual(obj?["loop"] as? Bool, false)
    }

    func testNoArgCommandOnlyHasCmdField() throws {
        let data = try RinaCommand.pauseScroll.encode()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?.count, 1)
        XCTAssertEqual(obj?["cmd"] as? String, "pause_scroll")
    }

    func testFaceRenameEncodesIdAndName() throws {
        let data = try RinaCommand.faceRename(id: "custom_1", name: "笑脸").encode()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?["cmd"] as? String, "face_rename")
        XCTAssertEqual(obj?["id"] as? String, "custom_1")
        XCTAssertEqual(obj?["name"] as? String, "笑脸")
    }

    func testFaceReorderEncodesIdsInOrder() throws {
        let data = try RinaCommand.faceReorder(ids: ["a", "b", "c"]).encode()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?["cmd"] as? String, "face_reorder")
        XCTAssertEqual(obj?["ids"] as? [String], ["a", "b", "c"])
    }

    func testFaceDeleteEncodesId() throws {
        let data = try RinaCommand.faceDelete(id: "custom_2").encode()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?["cmd"] as? String, "face_delete")
        XCTAssertEqual(obj?["id"] as? String, "custom_2")
    }

    func testFaceUpsertEncodesFaceUnderFaceKey() throws {
        let payload = FaceUpsertPayload(
            id: "custom_3", name: "新表情", type: "custom",
            frameHex: String(repeating: "00", count: PackedFrame.byteCount),
            call: nil
        )
        let data = try RinaCommand.faceUpsert(face: payload).encode()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?["cmd"] as? String, "face_upsert")
        let face = obj?["face"] as? [String: Any]
        XCTAssertEqual(face?["id"] as? String, "custom_3")
        XCTAssertEqual(face?["name"] as? String, "新表情")
        XCTAssertEqual(face?["type"] as? String, "custom")
        XCTAssertEqual(face?["frameHex"] as? String, String(repeating: "00", count: PackedFrame.byteCount))
    }

    /// The board decides whether a parts face is stored as a reference
    /// (`canonicalizeSavedFaces`), so the app always sends the pixels.
    func testPartsUpsertAlwaysCarriesBitmapAndCall() throws {
        let payload = FaceUpsertPayload(id: "user_stable", name: "Parts", type: "parts",
                                        frameHex: PackedFrame().hex94,
                                        call: .init(leye: "101", reye: "201", mouth: "301", cheek: "400"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: RinaCommand.faceUpsert(face: payload).encode()) as? [String: Any])
        let face = try XCTUnwrap(object["face"] as? [String: Any])
        XCTAssertEqual(face["frameHex"] as? String, PackedFrame().hex94)
        XCTAssertEqual((face["call"] as? [String: Any])?["mouth"] as? String, "301")
        XCTAssertNil(face["partsCatalog"])
        XCTAssertNil(face["partsVersion"])
    }

    /// Pending-save journals written before this change still decode.
    func testLegacyJournalPayloadWithReferenceFieldsDecodes() throws {
        let legacy = #"{"name":"Parts","type":"parts","frameHex":"\#(PackedFrame().hex94)","partsCatalog":"rina_expression_parts_370_runtime_v4","partsVersion":4,"partsReferenceOnly":true}"#
        let restored = try JSONDecoder().decode(FaceUpsertPayload.self, from: Data(legacy.utf8))
        XCTAssertEqual(restored.frameHex, PackedFrame().hex94)
        XCTAssertEqual(restored.type, "parts")
    }

    func testFaceOpReplyCarriesStoredFace() throws {
        let bytes = Array(repeating: "0", count: PackedFrame.byteCount).joined(separator: ",")
        let json = #"{"ok":true,"v":4,"gen":2,"count":12,"face":{"id":"user_a","name":"A","type":"parts","order":12,"#
            + #""call":{"leye":"101","reye":"201","mouth":"301","cheek":"400"},"partsCatalog":"rina_expression_parts_370_runtime_v4","#
            + #""partsVersion":4,"updatedAtMs":77,"frameBytes":["# + bytes + "]}}"
        let reply = try JSONDecoder().decode(FaceOpReply.self, from: Data(json.utf8))
        XCTAssertEqual(reply.gen, 2)
        XCTAssertEqual(reply.face?.id, "user_a")
        XCTAssertEqual(reply.face?.order, 12)
        XCTAssertEqual(reply.face?.packedFrame, PackedFrame())
        XCTAssertNil(try JSONDecoder().decode(FaceOpReply.self, from: Data(#"{"ok":true,"gen":1}"#.utf8)).face)
    }

    func testFaceUpsertWithoutIdOmitsIdField() throws {
        let payload = FaceUpsertPayload(name: "新表情", type: "parts", frameHex: String(repeating: "00", count: PackedFrame.byteCount))
        let data = try RinaCommand.faceUpsert(face: payload).encode()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let face = obj?["face"] as? [String: Any]
        XCTAssertNil(face?["id"])
    }

    func testFaceUpsertEncodesExpectWhenSetAndOmitsWhenNil() throws {
        let withExpect = FaceUpsertPayload(
            id: "custom_3", name: "新表情", type: "custom",
            frameHex: String(repeating: "00", count: PackedFrame.byteCount),
            expect: FaceExpectation(name: "旧表情", frameHex: String(repeating: "11", count: PackedFrame.byteCount))
        )
        let dataWithExpect = try RinaCommand.faceUpsert(face: withExpect).encode()
        let objWithExpect = try JSONSerialization.jsonObject(with: dataWithExpect) as? [String: Any]
        let faceWithExpect = objWithExpect?["face"] as? [String: Any]
        let expect = faceWithExpect?["expect"] as? [String: Any]
        XCTAssertEqual(expect?["name"] as? String, "旧表情")
        XCTAssertEqual(expect?["frameHex"] as? String, String(repeating: "11", count: PackedFrame.byteCount))

        let withoutExpect = FaceUpsertPayload(
            id: "custom_3", name: "新表情", type: "custom",
            frameHex: String(repeating: "00", count: PackedFrame.byteCount)
        )
        let dataWithoutExpect = try RinaCommand.faceUpsert(face: withoutExpect).encode()
        let objWithoutExpect = try JSONSerialization.jsonObject(with: dataWithoutExpect) as? [String: Any]
        let faceWithoutExpect = objWithoutExpect?["face"] as? [String: Any]
        XCTAssertNil(faceWithoutExpect?["expect"])
    }

    func testWifiSetHotspotCredentialsEncodesSsidAndPassword() throws {
        let data = try RinaCommand.wifiSetHotspotCredentials(ssid: "iPhone", password: "hunter2").encode()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?["cmd"] as? String, "wifi_set_hotspot_credentials")
        XCTAssertEqual(obj?["ssid"] as? String, "iPhone")
        XCTAssertEqual(obj?["password"] as? String, "hunter2")
    }

    func testWifiClearHotspotCredentialsOnlyHasCmdField() throws {
        let data = try RinaCommand.wifiClearHotspotCredentials.encode()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?.count, 1)
        XCTAssertEqual(obj?["cmd"] as? String, "wifi_clear_hotspot_credentials")
    }

    func testFacesClearUserOnlyHasCmdField() throws {
        let data = try RinaCommand.facesClearUser.encode()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?.count, 1)
        XCTAssertEqual(obj?["cmd"] as? String, "faces_clear_user")
    }

    func testSetDeviceNameEncodesCmdAndName() throws {
        let data = try RinaCommand.setDeviceName(name: "客厅").encode()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?.count, 2)
        XCTAssertEqual(obj?["cmd"] as? String, "set_device_name")
        XCTAssertEqual(obj?["name"] as? String, "客厅")
    }

    func testSetDeviceNameWithEmptyStringEncodesEmptyName() throws {
        let data = try RinaCommand.setDeviceName(name: "").encode()
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(obj?["cmd"] as? String, "set_device_name")
        XCTAssertEqual(obj?["name"] as? String, "")
    }
}

final class FaceDocumentTests: XCTestCase {
    func testDecodeAndSortByOrder() throws {
        let json = """
        {
          "format": "rina_packed_faces_370_v2",
          "version": 4,
          "faces": [
            {"id":"b","name":"B","type":"default","frameBytes":[\(Array(repeating: 0, count: 47).map(String.init).joined(separator: ","))],"order":2},
            {"id":"a","name":"A","type":"default","frameBytes":[\(Array(repeating: 0, count: 47).map(String.init).joined(separator: ","))],"order":1}
          ]
        }
        """.data(using: .utf8)!
        let doc = try FaceDocument(jsonData: json)
        XCTAssertEqual(doc.sortedFaces.map(\.id), ["a", "b"])
    }

    func testPackedFrameAccessor() throws {
        var bytes = [Int](repeating: 0, count: 47)
        bytes[0] = 1
        let face = SavedFace(id: "x", name: "X", type: .custom, frameBytes: bytes, order: 0)
        XCTAssertNotNil(face.packedFrame)
        XCTAssertTrue(face.packedFrame![0])
    }

    func testPackedFrameAccessorRejectsOutOfRangeBytes() {
        var bytes = [Int](repeating: 0, count: PackedFrame.byteCount)
        bytes[0] = 256
        let tooLarge = SavedFace(id: "large", name: "Large", type: .custom,
                                 frameBytes: bytes, order: 0)
        XCTAssertNil(tooLarge.packedFrame)

        bytes[0] = -1
        let negative = SavedFace(id: "negative", name: "Negative", type: .custom,
                                 frameBytes: bytes, order: 0)
        XCTAssertNil(negative.packedFrame)
    }

    func testEncodeRoundTrip() throws {
        var bytes = [Int](repeating: 0, count: 47)
        bytes[0] = 1
        let face = SavedFace(id: "x", name: "X", type: .custom, frameBytes: bytes, order: 0)
        let doc = FaceDocument(faces: [face])
        let data = try doc.encoded()
        let decoded = try FaceDocument(jsonData: data)
        XCTAssertEqual(decoded, doc)
    }
}
