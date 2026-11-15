import Foundation

/// Fixed constants shared by every transport and feature, mirrored from
/// `docs/RINALINK_PROTOCOL_V1.md` and `FEATURE_INVENTORY.md`.
public enum RinaLinkConstants {
    // BLE GATT
    public static let serviceUUID = "52494E41-0001-4C49-4E4B-000000000001"
    public static let rxCharacteristicUUID = "52494E41-0002-4C49-4E4B-000000000001"
    public static let txCharacteristicUUID = "52494E41-0003-4C49-4E4B-000000000001"
    public static let infoCharacteristicUUID = "52494E41-0004-4C49-4E4B-000000000001"

    // TCP / discovery
    public static let tcpPort: UInt16 = 5370
    public static let bonjourType = "_rinalink._tcp"
    public static let bonjourDomain = "local."

    // SoftAP ("hotspot" / direct)
    /// The legacy shared SSID advertised by pre-identity firmware (every
    /// board broadcast the same name). Current firmware advertises a
    /// per-board SSID starting with `apSSIDPrefix` instead.
    public static let apSSID = "RinaChanBoard-V2"
    /// Prefix shared by every board's unique SoftAP SSID
    /// (`RinaChanBoard-<12 uppercase hex>`), used to join whichever board's
    /// hotspot is in range without knowing its exact name in advance.
    public static let apSSIDPrefix = "RinaChanBoard-"
    public static let apPassword = "rinachan"
    public static let apIP = "192.168.1.14"

    // Limits (FEATURE_INVENTORY / RINALINK_PROTOCOL_V1 §3.3)
    public static let maxScrollFrames = 3072
    public static let maxScrollTextBytes = 4096
    public static let maxFaces = 128

    /// Mirrors `MAX_DEVICE_NAME_CHARS` in `esp32s3_firmware/src/config.h`.
    /// Counted in Unicode scalars, the unit the firmware counts (code points),
    /// so a name the app accepts is never rejected by the board.
    public static let maxDeviceNameChars = 16
    /// Mirrors `MAX_DEVICE_NAME_BYTES` in `esp32s3_firmware/src/config.h`:
    /// the UTF-8 *byte* budget that applies on top of the character limit.
    public static let maxDeviceNameBytes = 32
    /// Board group names share the board-name character limit.
    public static let maxGroupNameChars = 16
    /// Default BLE name of current firmware: "Rina-" + last 4 hex of the id.
    public static let bleDefaultNamePrefix = "Rina-"
    /// Default BLE name of older firmware ("RinaBoard-" + 12 hex) and the
    /// Bonjour instance-name prefix of every firmware.
    public static let legacyBoardNamePrefix = "RinaBoard-"
    /// Company id of the manufacturer data that carries the 6-byte board id
    /// in the advertisement (0xFFFF, the SIG value reserved for testing; only
    /// read from devices that also carry the RinaLink service UUID).
    public static let boardIdCompanyID: UInt16 = 0xFFFF

    public static let brightnessMin = 10
    public static let brightnessMax = 200
    public static let brightnessDefault = 50

    public static let autoIntervalMinMs = 500
    public static let autoIntervalMaxMs = 10000
    public static let autoIntervalDefaultMs = 3000

    public static let scrollFpsMin = 1
    public static let scrollFpsMax = 60
    public static let scrollFpsDefault = 10

    /// Legacy firmware's `group_start` rejects intervalMs below 20
    /// (protocol.cpp), so synced group scrolling on those boards tops out at
    /// 50 fps (51 fps also rounds to 20 ms). Firmware advertising the
    /// `group_60fps` cap (BOARD_GROUP_SPEC §1.1) instead accepts intervalMs
    /// down to `intervalMinMs` (17), i.e. up to `scrollFpsMax` (60) — see
    /// `BoardGroupCoordinator.maxFps(for:)`/`groupIntervalMs(forFps:)`.
    public static let groupStartIntervalMsMinLegacy = 20
    public static let groupScrollFpsMaxLegacy = 50

    public static let intervalMinMs = 17
    public static let intervalMaxMs = 1000

    public static let blobChunkMaxTCP = 4032

    /// Mirrors `RinaLinkFrameConstants.maxPayloadBytes` (the largest payload a
    /// single frame can carry); exposed here so transports/upload code that
    /// only import the constants surface don't need the codec's internal type.
    public static let maxPayloadBytes = RinaLinkFrameConstants.maxPayloadBytes
}
