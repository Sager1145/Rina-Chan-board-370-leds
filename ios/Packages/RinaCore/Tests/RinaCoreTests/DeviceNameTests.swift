import XCTest
@testable import RinaCore

/// Mirrors `esp32s3_firmware/test/host/device_name_policy_test.cpp`: the same
/// 27-byte limit and the same scan-response bytes.
final class DeviceNameValidatorTests: XCTestCase {
    func testTwentySevenAsciiIsValidTwentyEightIsTooLong() {
        XCTAssertEqual(DeviceNameValidator.validateDeviceName(String(repeating: "a", count: 27)), .valid)
        XCTAssertEqual(DeviceNameValidator.validateDeviceName(String(repeating: "a", count: 28)), .tooLong(bytes: 28))
    }

    func testNineCJKIsValidTenIsTooLong() {
        XCTAssertEqual(DeviceNameValidator.validateDeviceName(String(repeating: "客", count: 9)), .valid)
        XCTAssertEqual(DeviceNameValidator.validateDeviceName(String(repeating: "客", count: 10)), .tooLong(bytes: 30))
        XCTAssertEqual(DeviceNameValidator.validateDeviceName(String(repeating: "り", count: 9)), .valid)
    }

    func testSixEmojiIsValidSevenIsTooLong() {
        XCTAssertEqual(DeviceNameValidator.validateDeviceName(String(repeating: "😀", count: 6)), .valid)
        XCTAssertEqual(DeviceNameValidator.validateDeviceName(String(repeating: "😀", count: 7)), .tooLong(bytes: 28))
    }

    func testEmptyAndTrimmed() {
        XCTAssertEqual(DeviceNameValidator.validateDeviceName("  "), .empty)
        XCTAssertEqual(DeviceNameValidator.validateDeviceName("  " + String(repeating: "a", count: 27) + " "), .valid)
    }

    func testControlCharactersAreInvalid() {
        XCTAssertEqual(DeviceNameValidator.validateDeviceName("a\u{01}b"), .invalidCharacters)
        XCTAssertEqual(DeviceNameValidator.validateDeviceName("a\u{7F}b"), .invalidCharacters)
        XCTAssertEqual(DeviceNameValidator.validateDeviceName("a\tb"), .invalidCharacters)
    }
}

final class BoardAdvertisedNameTests: XCTestCase {
    func testParsesTheScanResponseExample() {
        // Scan response `0C FF FF FF 52 69 6E 61 2D 34 38 30 31`; CoreBluetooth
        // hands the field body (company id + name) to the app.
        let data = Data([0xFF, 0xFF, 0x52, 0x69, 0x6E, 0x61, 0x2D, 0x34, 0x38, 0x30, 0x31])
        XCTAssertEqual(BoardAdvertisedName.parse(manufacturerData: data), "Rina-4801")
    }

    func testParsesAWholeNineCJKName() {
        let name = String(repeating: "璃", count: 9)
        let data = Data([0xFF, 0xFF]) + Data(name.utf8)
        XCTAssertEqual(data.count, 29)
        XCTAssertEqual(BoardAdvertisedName.parse(manufacturerData: data), name)
    }

    func testRejectsAnythingElse() {
        XCTAssertNil(BoardAdvertisedName.parse(manufacturerData: nil))
        XCTAssertNil(BoardAdvertisedName.parse(manufacturerData: Data([0xFF, 0xFF])))
        XCTAssertNil(BoardAdvertisedName.parse(manufacturerData: Data([0x4C, 0x00, 0x41])))
        XCTAssertNil(BoardAdvertisedName.parse(manufacturerData: Data([0xFF, 0xFF]) + Data(String(repeating: "a", count: 28).utf8)))
        XCTAssertNil(BoardAdvertisedName.parse(manufacturerData: Data([0xFF, 0xFF, 0xE7, 0x92])))
        XCTAssertNil(BoardAdvertisedName.parse(manufacturerData: Data([0xFF, 0xFF, 0x41, 0x01])))
        XCTAssertNil(BoardAdvertisedName.parse(manufacturerData: Data([0xFF, 0xFF, 0x20, 0x20])))
    }
}

final class BoardUUIDTests: XCTestCase {
    func testCanonicalAcceptsAnyCaseAndRejectsHardwareIds() {
        XCTAssertEqual(BoardUUID.canonical("5c56f1c7-f2fa-52e4-b174-eeae7faf4069"),
                       "5C56F1C7-F2FA-52E4-B174-EEAE7FAF4069")
        XCTAssertEqual(BoardUUID.canonical("BD22B5CE-6ccd-5be6-9a7f-9afefd322f78"),
                       "BD22B5CE-6CCD-5BE6-9A7F-9AFEFD322F78")
        XCTAssertNil(BoardUUID.canonical("80B54EF74801"))
        XCTAssertNil(BoardUUID.canonical("Rina-4801"))
        XCTAssertNil(BoardUUID.canonical(nil))
    }
}
