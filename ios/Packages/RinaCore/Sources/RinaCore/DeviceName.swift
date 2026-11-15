import Foundation

/// Validation for the board's custom display name (`set_device_name`,
/// `RINALINK_PROTOCOL_V1` §3.4). The firmware enforces at most
/// `MAX_DEVICE_NAME_CHARS` Unicode code points and `MAX_DEVICE_NAME_BYTES`
/// UTF-8 bytes (mirrored in `RinaLinkConstants`); an empty (or
/// whitespace-only) name is legal and means "reset to the default".
public enum DeviceNameValidation: Sendable, Equatable {
    case valid
    case tooManyCharacters(count: Int)
    case tooLong(bytes: Int)
    case empty
}

public enum DeviceNameValidator {
    /// Trims leading/trailing whitespace, then classifies the result. The
    /// character limit is checked first, matching the firmware.
    public static func validateDeviceName(_ name: String) -> DeviceNameValidation {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .empty
        }
        let characterCount = BoardName.characterCount(trimmed)
        if characterCount > RinaLinkConstants.maxDeviceNameChars {
            return .tooManyCharacters(count: characterCount)
        }
        let byteCount = trimmed.utf8.count
        if byteCount > RinaLinkConstants.maxDeviceNameBytes {
            return .tooLong(bytes: byteCount)
        }
        return .valid
    }
}

public enum BoardName {
    /// The count the name limit applies to: Unicode scalars, which is what the
    /// firmware counts. Never fewer than the characters the user sees.
    public static func characterCount(_ name: String) -> Int {
        name.unicodeScalars.count
    }

    /// Trims, then keeps the longest scalar prefix within both limits (never
    /// splitting a scalar), then trims again.
    public static func clamp(_ name: String,
                             maxCharacters: Int = RinaLinkConstants.maxDeviceNameChars,
                             maxBytes: Int = RinaLinkConstants.maxDeviceNameBytes) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var scalars = String.UnicodeScalarView()
        var bytes = 0
        for scalar in trimmed.unicodeScalars {
            let size = String(scalar).utf8.count
            guard scalars.count < maxCharacters, bytes + size <= maxBytes else { break }
            scalars.append(scalar)
            bytes += size
        }
        return String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A board name as the app shows it: older firmware's default
    /// "RinaBoard-<12 hex>" becomes the current default "Rina-<last 4>", and
    /// anything else is clamped to the name limit.
    public static func display(_ name: String) -> String {
        if let id = BoardAdvertisement.boardID(fromLegacyName: name) {
            return defaultName(boardID: id)
        }
        return clamp(name)
    }

    /// The firmware's default name for a 12-hex board id: "Rina-" + last 4.
    public static func defaultName(boardID: String) -> String {
        RinaLinkConstants.bleDefaultNamePrefix + String(boardID.uppercased().suffix(4))
    }
}

/// Reads the board id from what a board advertises over BLE.
public enum BoardAdvertisement {
    /// Current firmware: manufacturer data is exactly the company id
    /// 0xFFFF (little-endian `FF FF`) followed by the six id bytes in MAC
    /// order. Anything else returns `nil`.
    public static func boardID(fromManufacturerData data: Data?) -> String? {
        guard let data, data.count == 8 else { return nil }
        let bytes = [UInt8](data)
        let company = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
        guard company == RinaLinkConstants.boardIdCompanyID else { return nil }
        return bytes[2...].map { String(format: "%02X", $0) }.joined()
    }

    /// Older firmware: the default name "RinaBoard-<12 hex>". The short
    /// "Rina-XXXX" default is never treated as an id.
    public static func boardID(fromLegacyName name: String?) -> String? {
        guard let name, name.hasPrefix(RinaLinkConstants.legacyBoardNamePrefix) else { return nil }
        return twelveHex(String(name.dropFirst(RinaLinkConstants.legacyBoardNamePrefix.count)))
    }

    /// Manufacturer data first (current firmware), then the legacy name.
    public static func boardID(manufacturerData: Data?, localName: String?) -> String? {
        boardID(fromManufacturerData: manufacturerData) ?? boardID(fromLegacyName: localName)
    }

    static func twelveHex(_ text: String) -> String? {
        guard text.count == 12, text.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return text.uppercased()
    }
}
