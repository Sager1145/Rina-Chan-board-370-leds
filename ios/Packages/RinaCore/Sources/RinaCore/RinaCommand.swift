import Foundation

/// `SET_FRAME` playback tag (`RINALINK_PROTOCOL_V1.md` §3.2).
public enum Playback: UInt8, Sendable {
    case idle = 0
    case paused = 1
    case scroll = 2
    case auto = 3
}

/// Every `CMD` command from §3.4 of the protocol / the old `/api/command`.
/// `jsonObject` produces the `{"cmd": "...", ...fields}` dictionary; `encode()`
/// serializes that to the `Data` sent as a `CMD` (`0x01`) payload.
public enum RinaCommand: Sendable {
    case setColor(hex: String)
    case setBrightness(raw: Int)
    /// Draws one logical LED at half the board colour on top of whatever is
    /// showing (`nil` clears it) — the face editor's Apple Pencil hover. Owned
    /// by the sending client; the board clears it when that client leaves.
    /// `mirror`: a second LED shown with `led` (the other eye). Firmware
    /// older than the field ignores it and shows `led` alone.
    case setHintLED(led: Int?, mirror: Int? = nil)
    case setMode(mode: String)
    case setAutoInterval(ms: Int)
    case setScrollInterval(intervalMs: Int?, fps: Int?)
    case startScroll(intervalMs: Int?, fps: Int?, sourceText: String?)
    case scrollStep(direction: Int)
    /// Absolute jump on the bound scroll timeline. Play/pause state is kept
    /// unless `hold`, which always leaves the board paused on that frame
    /// (static text). `viewportX` also replaces the board's left edge inside
    /// the display.
    case scrollSeek(frameIndex: Int, viewportX: Int? = nil, hold: Bool = false)
    /// Loop preference: off pauses the scroll on its last frame.
    case setScrollLoop(loop: Bool)
    case pauseScroll
    case resumeScroll
    case stopScroll(restoreAuto: Bool?, clear: Bool?)
    case pause
    case resume
    /// `playback` is the firmware's `DEFAULT_PLAYBACK`-style string
    /// (`"idle"|"paused"|"scroll"|"auto"`), not the `SET_FRAME` binary enum —
    /// `apply_saved_face` reads it via `cstr(d, p, "playback", DEFAULT_PLAYBACK)`.
    /// `index` selects the face by its cached list position (unsafe once
    /// another client may have reordered the board's saved-faces list); `id`
    /// (RinaLink v1.3) resolves it by stable id instead — 404 `face_not_found`
    /// if missing. `expectedGen`/`expectedBootId` (v1.3) make the apply
    /// conditional: 409 `faces_conflict`/`boot_mismatch` with no side effects
    /// when they don't match the board's current saved-faces generation/boot.
    case applySavedFace(index: Int?, id: String? = nil, reason: String?, playback: String?,
                         expectedGen: Int? = nil, expectedBootId: String? = nil)
    case button(button: String)
    case terminateOtherActivities(targetMode: String?)
    case resetBatteryMin
    case resetBatteryMax
    case batteryOverlay(singleShot: Bool?)
    case reboot
    case getInfo
    case subscribe(preview: Bool?, status: Bool?, power: Bool?, log: Bool?)
    case logSubscribe(on: Bool)
    case wifiStatus
    case wifiScan
    case wifiScanResult
    case wifiSetCredentials(ssid: String, password: String)
    case wifiClearCredentials
    case wifiSetMode(mode: String)
    case wifiConnect
    case wifiSetAp(ssid: String, password: String, ip: String? = nil)
    // iPhone Personal Hotspot profile (RINALINK_PROTOCOL_V1 §8): a second
    // station credential set the board tries when `home` isn't visible.
    case wifiSetHotspotCredentials(ssid: String, password: String)
    case wifiClearHotspotCredentials
    // Incremental saved-face commands (RINALINK_PROTOCOL_V1 §7.2), replacing
    // whole-document `BLOB kind:"faces"` re-uploads for everyday edits.
    case faceRename(id: String, name: String)
    case faceReorder(ids: [String])
    case faceDelete(id: String)
    case faceUpsert(face: FaceUpsertPayload)
    case facesClearUser
    /// Sets (or, with an empty/omitted `name`, clears) the board's custom
    /// display name (`RINALINK_PROTOCOL_V1` `set_device_name`).
    case setDeviceName(name: String)
    // Board groups (BOARD_GROUP_SPEC.md §1.2/§1.3/§1.5).
    /// Overlay-draws a large digit (`number` 1…9) for `ttlMs` (0 cancels;
    /// missing → 5000); re-arms on repeat calls.
    case identify(number: Int, ttlMs: Int?)
    /// Cheap, never rate-limited round-trip timestamp exchange used to build a
    /// `ClockOffsetEstimator` sample.
    case clockSample
    /// Enters/re-anchors group-timed scroll playback: `atUs` is this board's
    /// own `esp_timer_get_time()` latch point, `bootId` must match the
    /// board's current boot, `startFrame` defaults to 0, `loop` defaults to `true`.
    /// `timelineId` (RinaLink v1.3): the board rejects with 409
    /// `timeline_mismatch` if its currently-loaded scroll timeline differs.
    case groupStart(atUs: Int64, bootId: String, intervalMs: Int, startFrame: Int?, loop: Bool?,
                    viewportX: Int? = nil, timelineId: String? = nil)

    public var name: String {
        switch self {
        case .setColor: return "set_color"
        case .setBrightness: return "set_brightness"
        case .setHintLED: return "set_hint_led"
        case .setMode: return "set_mode"
        case .setAutoInterval: return "set_auto_interval"
        case .setScrollInterval: return "set_scroll_interval"
        case .startScroll: return "start_scroll"
        case .scrollStep: return "scroll_step"
        case .scrollSeek: return "scroll_seek"
        case .setScrollLoop: return "set_scroll_loop"
        case .pauseScroll: return "pause_scroll"
        case .resumeScroll: return "resume_scroll"
        case .stopScroll: return "stop_scroll"
        case .pause: return "pause"
        case .resume: return "resume"
        case .applySavedFace: return "apply_saved_face"
        case .button: return "button"
        case .terminateOtherActivities: return "terminate_other_activities"
        case .resetBatteryMin: return "reset_battery_min"
        case .resetBatteryMax: return "reset_battery_max"
        case .batteryOverlay: return "battery_overlay"
        case .reboot: return "reboot"
        case .getInfo: return "get_info"
        case .subscribe: return "subscribe"
        case .logSubscribe: return "log_subscribe"
        case .wifiStatus: return "wifi_status"
        case .wifiScan: return "wifi_scan"
        case .wifiScanResult: return "wifi_scan_result"
        case .wifiSetCredentials: return "wifi_set_credentials"
        case .wifiClearCredentials: return "wifi_clear_credentials"
        case .wifiSetMode: return "wifi_set_mode"
        case .wifiConnect: return "wifi_connect"
        case .wifiSetAp: return "wifi_set_ap"
        case .wifiSetHotspotCredentials: return "wifi_set_hotspot_credentials"
        case .wifiClearHotspotCredentials: return "wifi_clear_hotspot_credentials"
        case .faceRename: return "face_rename"
        case .faceReorder: return "face_reorder"
        case .faceDelete: return "face_delete"
        case .faceUpsert: return "face_upsert"
        case .facesClearUser: return "faces_clear_user"
        case .setDeviceName: return "set_device_name"
        case .identify: return "identify"
        case .clockSample: return "clock_sample"
        case .groupStart: return "group_start"
        }
    }

    /// Builds the `{"cmd": "...", ...}` JSON object as a `[String: Any]`.
    public var jsonObject: [String: Any] {
        var fields: [String: Any] = ["cmd": name]
        switch self {
        case .setColor(let hex):
            fields["hex"] = hex
        case .setBrightness(let raw):
            fields["raw"] = raw
        case .setHintLED(let led, let mirror):
            fields["led"] = led ?? -1
            if led != nil, let mirror { fields["mirror"] = mirror }
        case .setMode(let mode):
            fields["mode"] = mode
        case .setAutoInterval(let ms):
            fields["ms"] = ms
        case .setScrollInterval(let intervalMs, let fps):
            if let intervalMs { fields["intervalMs"] = intervalMs }
            if let fps { fields["fps"] = fps }
        case .startScroll(let intervalMs, let fps, let sourceText):
            if let intervalMs { fields["intervalMs"] = intervalMs }
            if let fps { fields["fps"] = fps }
            if let sourceText { fields["sourceText"] = sourceText }
        case .scrollStep(let direction):
            fields["direction"] = direction
        case .scrollSeek(let frameIndex, let viewportX, let hold):
            fields["frameIndex"] = frameIndex
            if let viewportX { fields["viewportX"] = viewportX }
            if hold { fields["hold"] = true }
        case .setScrollLoop(let loop):
            fields["loop"] = loop
        case .pauseScroll, .resumeScroll, .pause, .resume, .resetBatteryMin, .resetBatteryMax,
             .reboot, .getInfo, .wifiStatus, .wifiScan, .wifiScanResult, .wifiClearCredentials, .wifiConnect,
             .wifiClearHotspotCredentials:
            break
        case .logSubscribe(let on):
            fields["on"] = on
        case .stopScroll(let restoreAuto, let clear):
            if let restoreAuto { fields["restoreAuto"] = restoreAuto }
            if let clear { fields["clear"] = clear }
        case .applySavedFace(let index, let id, let reason, let playback, let expectedGen, let expectedBootId):
            if let index { fields["index"] = index }
            if let id { fields["id"] = id }
            if let reason { fields["reason"] = reason }
            if let playback { fields["playback"] = playback }
            if let expectedGen { fields["expectedGen"] = expectedGen }
            if let expectedBootId { fields["expectedBootId"] = expectedBootId }
        case .button(let button):
            fields["button"] = button
        case .terminateOtherActivities(let targetMode):
            if let targetMode { fields["targetMode"] = targetMode }
        case .batteryOverlay(let singleShot):
            if let singleShot { fields["singleShot"] = singleShot }
        case .subscribe(let preview, let status, let power, let log):
            if let preview { fields["preview"] = preview }
            if let status { fields["status"] = status }
            if let power { fields["power"] = power }
            if let log { fields["log"] = log }
        case .wifiSetCredentials(let ssid, let password):
            fields["ssid"] = ssid
            fields["password"] = password
        case .wifiSetMode(let mode):
            fields["mode"] = mode
        case .wifiSetAp(let ssid, let password, let ip):
            fields["ssid"] = ssid
            fields["password"] = password
            if let ip { fields["ip"] = ip }
        case .wifiSetHotspotCredentials(let ssid, let password):
            fields["ssid"] = ssid
            fields["password"] = password
        case .faceRename(let id, let name):
            fields["id"] = id
            fields["name"] = name
        case .faceReorder(let ids):
            fields["ids"] = ids
        case .faceDelete(let id):
            fields["id"] = id
        case .faceUpsert(let face):
            fields["face"] = face.jsonObject
        case .facesClearUser:
            break
        case .setDeviceName(let name):
            fields["name"] = name
        case .identify(let number, let ttlMs):
            fields["number"] = number
            if let ttlMs { fields["ttlMs"] = ttlMs }
        case .clockSample:
            break
        case .groupStart(let atUs, let bootId, let intervalMs, let startFrame, let loop, let viewportX, let timelineId):
            fields["atUs"] = atUs
            fields["bootId"] = bootId
            fields["intervalMs"] = intervalMs
            if let startFrame { fields["startFrame"] = startFrame }
            if let loop { fields["loop"] = loop }
            if let viewportX { fields["viewportX"] = viewportX }
            if let timelineId { fields["timelineId"] = timelineId }
        }
        return fields
    }

    /// Serializes `jsonObject` to UTF-8 JSON `Data` for use as the `CMD` payload.
    public func encode() throws -> Data {
        try JSONSerialization.data(withJSONObject: jsonObject, options: [.sortedKeys])
    }

    /// What a command is to a set of selected boards. An exhaustive switch,
    /// so a new command cannot be sent to several boards before this is
    /// decided for it.
    public var syncClass: SyncClass {
        switch self {
        case .setColor, .setBrightness, .setAutoInterval, .setHintLED, .identify, .batteryOverlay:
            return .setting
        case .setMode, .pause, .resume, .terminateOtherActivities, .button, .applySavedFace,
             .setScrollInterval, .startScroll, .scrollStep, .scrollSeek, .setScrollLoop,
             .pauseScroll, .resumeScroll, .stopScroll, .groupStart:
            return .content
        case .faceUpsert, .faceDelete, .faceReorder, .faceRename, .facesClearUser, .setDeviceName:
            return .perBoardOnly
        case .clockSample, .getInfo, .subscribe, .logSubscribe, .reboot, .resetBatteryMin, .resetBatteryMax,
             .wifiStatus, .wifiScan, .wifiScanResult, .wifiSetCredentials, .wifiClearCredentials,
             .wifiSetMode, .wifiConnect, .wifiSetAp, .wifiSetHotspotCredentials, .wifiClearHotspotCredentials:
            return .maintenance
        }
    }
}

/// How a `RinaCommand` relates to several selected boards. See
/// `RinaCommand.syncClass`.
public enum SyncClass: Equatable, Sendable {
    /// Changes how a board shows things, not what it shows: needs no output
    /// grant and goes to every selected board.
    case setting
    /// Changes what a board shows: sent under an output grant.
    case content
    /// About one board's own data (its face library, its name): never sent
    /// to several boards at once.
    case perBoardOnly
    /// Link upkeep and diagnostics for one board.
    case maintenance
}

/// A snapshot of a face's content used as an edit baseline / optimistic-lock
/// check for `face_upsert`'s `expect` field: the firmware rejects the upsert
/// with 409 if the stored face no longer matches, meaning someone else
/// changed it since it was loaded for editing.
public struct FaceExpectation: Sendable, Equatable, Codable {
    public var name: String
    public var frameHex: String

    public init(name: String, frameHex: String) {
        self.name = name
        self.frameHex = frameHex
    }
}

/// `face_upsert`'s `{"face": {...}}` payload (§7.2): create when `id` is nil
/// (server assigns the id, appends with `order = max+1`), update in place
/// when `id` matches an existing non-default face.
public struct FaceUpsertPayload: Sendable, Equatable, Codable {
    public var id: String?
    public var name: String
    /// `"custom"` or `"parts"` (`SavedFace.Kind.rawValue`); defaults cannot be upserted.
    public var type: String
    /// 94-hex-char packed frame (`PackedFrame.hex94`).
    public var frameHex: String
    public var call: SavedFace.CallIds?
    /// Optimistic-lock check against the stored face's content as it was when
    /// this edit began; the board rejects with 409 if it no longer matches.
    public var expect: FaceExpectation?

    public init(
        id: String? = nil, name: String, type: String, frameHex: String, call: SavedFace.CallIds? = nil,
        expect: FaceExpectation? = nil
    ) {
        self.id = id
        self.name = name
        self.type = type
        self.frameHex = frameHex
        self.call = call
        self.expect = expect
    }

    var jsonObject: [String: Any] {
        var obj: [String: Any] = ["name": name, "type": type, "frameHex": frameHex]
        if let id { obj["id"] = id }
        if let call {
            var callObj: [String: Any] = [:]
            if let leye = call.leye { callObj["leye"] = leye }
            if let reye = call.reye { callObj["reye"] = reye }
            if let mouth = call.mouth { callObj["mouth"] = mouth }
            if let cheek = call.cheek { callObj["cheek"] = cheek }
            obj["call"] = callObj
        }
        if let expect {
            obj["expect"] = ["name": expect.name, "frameHex": expect.frameHex]
        }
        return obj
    }
}
