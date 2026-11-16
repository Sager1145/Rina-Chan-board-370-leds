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
    /// Prefix shared by every board's unique SoftAP SSID
    /// (`RinaChanBoard-<12 uppercase hex>`), used to join whichever board's
    /// hotspot is in range without knowing its exact name in advance.
    public static let apSSIDPrefix = "RinaChanBoard-"
    public static let apPassword = "rinachan"

    // Limits (FEATURE_INVENTORY / RINALINK_PROTOCOL_V1 §3.3)
    public static let maxScrollFrames = 3072
    public static let maxScrollTextBytes = 4096
    public static let maxFaces = 128

    /// Mirrors `MAX_DEVICE_NAME_BYTES` in `esp32s3_firmware/src/config.h`:
    /// the most name bytes the BLE scan response carries whole (31 - 2 for
    /// the field header - 2 for the company id). 27 ASCII characters, 9
    /// Chinese or Japanese characters, or 6 emoji.
    public static let maxDeviceNameBytes = 27
    /// Group names are never broadcast; they are limited to 32 characters
    /// (grapheme clusters) in the app only.
    public static let maxGroupNameChars = 32
    /// Company id of the scan-response manufacturer data that carries the
    /// board name (0xFFFF, the SIG value reserved for testing; only read from
    /// devices that also carry the RinaLink service UUID).
    public static let nameCompanyID: UInt16 = 0xFFFF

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
