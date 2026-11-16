import Foundation

/// Validation for the board's display name (`set_device_name`,
/// `docs/CONNECTION_API.md`). A name is at most `maxDeviceNameBytes` UTF-8
/// bytes, the most the BLE scan response carries whole, so the broadcast copy
/// is never cut. An empty (or whitespace-only) name is legal and means
/// "reset to the default". The name is display-only: it never identifies a
/// board.
public enum DeviceNameValidation: Sendable, Equatable {
    case valid
    case empty
    case tooLong(bytes: Int)
    case invalidCharacters
}

public enum DeviceNameValidator {
    /// Trims leading/trailing whitespace, then classifies the result.
    public static func validateDeviceName(_ name: String) -> DeviceNameValidation {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .empty
        }
        if trimmed.unicodeScalars.contains(where: BoardName.isControl) {
            return .invalidCharacters
        }
        let byteCount = trimmed.utf8.count
        if byteCount > RinaLinkConstants.maxDeviceNameBytes {
            return .tooLong(bytes: byteCount)
        }
        return .valid
    }
}

enum BoardName {
    static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || scalar.value == 0x7F
    }
}

/// Reads the board's display name from its BLE scan response.
public enum BoardAdvertisedName {
    /// The scan response carries one manufacturer-data field: company id
    /// `nameCompanyID` little-endian (`FF FF`) followed by the whole name,
    /// 1 to `maxDeviceNameBytes` bytes of UTF-8 without control characters.
    /// Anything else returns `nil`.
    public static func parse(manufacturerData data: Data?) -> String? {
        guard let data, data.count >= 3 else { return nil }
        let bytes = [UInt8](data)
        let company = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
        guard company == RinaLinkConstants.nameCompanyID else { return nil }
        let nameBytes = bytes[2...]
        guard nameBytes.count <= RinaLinkConstants.maxDeviceNameBytes,
              let name = String(bytes: nameBytes, encoding: .utf8),
              !name.unicodeScalars.contains(where: BoardName.isControl) else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// The board UUID (`docs/CONNECTION_API.md`, "Identity"): the only identity a
/// board has. The firmware derives it; the app only parses what the board
/// reports.
public enum BoardUUID {
    /// The canonical spelling (`UUID.uuidString`, uppercase) of a reported or
    /// saved uuid, or `nil` when the text is not a UUID (including a saved
    /// 12-hex hardware id from before the UUID).
    public static func canonical(_ text: String?) -> String? {
        text.flatMap { UUID(uuidString: $0)?.uuidString }
    }
}
