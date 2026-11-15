import XCTest
@testable import RinaCore

/// Mirrors `esp32s3_firmware/test/host/device_name_policy_test.cpp`: the same
/// limits (16 characters, 32 UTF-8 bytes) and the same id encodings.
final class DeviceNameValidatorTests: XCTestCase {
    func testSixteenAsciiIsValidSeventeenIsTooMany() {
        XCTAssertEqual(DeviceNameValidator.validateDeviceName(String(repeating: "a", count: 16)), .valid)
        XCTAssertEqual(DeviceNameValidator.validateDeviceName(String(repeating: "a", count: 17)),
                       .tooManyCharacters(count: 17))
    }

    func testTenCJKIsValidElevenIsTooLong() {
        // 10 * 3 == 30 bytes, within 32; 11 * 3 == 33 bytes.
        XCTAssertEqual(DeviceNameValidator.validateDeviceName(String(repeating: "客", count: 10)), .valid)
        XCTAssertEqual(DeviceNameValidator.validateDeviceName(String(repeating: "客", count: 11)), .tooLong(bytes: 33))
    }

    func testEightFourByteEmojiIsValidNineIsTooLong() {
        XCTAssertEqual(DeviceNameValidator.validateDeviceName(String(repeating: "😀", count: 8)), .valid)
        XCTAssertEqual(DeviceNameValidator.validateDeviceName(String(repeating: "😀", count: 9)), .tooLong(bytes: 36))
    }

    func testCharacterLimitIsCheckedBeforeBytes() {
        XCTAssertEqual(DeviceNameValidator.validateDeviceName(String(repeating: "客", count: 17)),
                       .tooManyCharacters(count: 17))
    }

    func testWhitespaceOnlyNameIsEmptyAndOuterSpacesDoNotCount() {
        XCTAssertEqual(DeviceNameValidator.validateDeviceName("  "), .empty)
        XCTAssertEqual(DeviceNameValidator.validateDeviceName("  " + String(repeating: "a", count: 16) + " "), .valid)
    }

    func testCountsScalarsNotGraphemes() {
        // "é" as e + combining accent is one grapheme but two scalars.
        let name = String(repeating: "e\u{301}", count: 8)
        XCTAssertEqual(name.count, 8)
        XCTAssertEqual(BoardName.characterCount(name), 16)
        XCTAssertEqual(DeviceNameValidator.validateDeviceName(name + "x"), .tooManyCharacters(count: 17))
    }
}

final class BoardNameTests: XCTestCase {
    func testClampCutsToSixteenCharacters() {
        XCTAssertEqual(BoardName.clamp("Stage-Left-Board-2"), "Stage-Left-Board")
    }

    func testClampCutsOnScalarBoundaryWithinBytes() {
        // 11 CJK = 33 bytes: keeps 10 (30 bytes), never a partial character.
        XCTAssertEqual(BoardName.clamp(String(repeating: "客", count: 11)), String(repeating: "客", count: 10))
        // "ab" + 8 emoji = 2 + 32 bytes: keeps "ab" + 7 emoji (30 bytes).
        XCTAssertEqual(BoardName.clamp("ab" + String(repeating: "😀", count: 8)), "ab" + String(repeating: "😀", count: 7))
    }

    func testClampTrimsAfterCutting() {
        XCTAssertEqual(BoardName.clamp(" " + String(repeating: "a", count: 15) + " tail"), String(repeating: "a", count: 15))
    }

    func testDisplayMapsLegacyDefaultToShortDefault() {
        XCTAssertEqual(BoardName.display("RinaBoard-80B54EF74801"), "Rina-4801")
        XCTAssertEqual(BoardName.display("Rina-4801"), "Rina-4801")
        XCTAssertEqual(BoardName.display("客厅"), "客厅")
    }

    func testDefaultNameUsesLastFourHex() {
        XCTAssertEqual(BoardName.defaultName(boardID: "80b54ef74801"), "Rina-4801")
    }
}

final class BoardAdvertisementTests: XCTestCase {
    private let id = "80B54EF74801"

    func testManufacturerDataGivesFullID() {
        let data = Data([0xFF, 0xFF, 0x80, 0xB5, 0x4E, 0xF7, 0x48, 0x01])
        XCTAssertEqual(BoardAdvertisement.boardID(fromManufacturerData: data), id)
    }

    func testManufacturerDataWithWrongLengthOrCompanyIsNil() {
        XCTAssertNil(BoardAdvertisement.boardID(fromManufacturerData: nil))
        XCTAssertNil(BoardAdvertisement.boardID(fromManufacturerData: Data([0xFF, 0xFF, 0x80, 0xB5, 0x4E, 0xF7, 0x48])))
        XCTAssertNil(BoardAdvertisement.boardID(fromManufacturerData: Data([0xFF, 0xFF, 0x80, 0xB5, 0x4E, 0xF7, 0x48, 0x01, 0x00])))
        XCTAssertNil(BoardAdvertisement.boardID(fromManufacturerData: Data([0x4C, 0x00, 0x80, 0xB5, 0x4E, 0xF7, 0x48, 0x01])))
    }

    func testLegacyNameGivesIDButShortNameDoesNot() {
        XCTAssertEqual(BoardAdvertisement.boardID(fromLegacyName: "RinaBoard-80b54ef74801"), id)
        XCTAssertNil(BoardAdvertisement.boardID(fromLegacyName: "Rina-4801"))
        XCTAssertNil(BoardAdvertisement.boardID(fromLegacyName: "RinaBoard-80B54EF7480"))
        XCTAssertNil(BoardAdvertisement.boardID(fromLegacyName: "RinaBoard-80B54EF7480G"))
        XCTAssertNil(BoardAdvertisement.boardID(fromLegacyName: "客厅"))
        XCTAssertNil(BoardAdvertisement.boardID(fromLegacyName: nil))
    }

    func testOldAndNewFirmwareResolveToTheSameID() {
        let new = BoardAdvertisement.boardID(manufacturerData: Data([0xFF, 0xFF, 0x80, 0xB5, 0x4E, 0xF7, 0x48, 0x01]),
                                             localName: "Rina-4801")
        let newCustom = BoardAdvertisement.boardID(manufacturerData: Data([0xFF, 0xFF, 0x80, 0xB5, 0x4E, 0xF7, 0x48, 0x01]),
                                                   localName: "客厅")
        let old = BoardAdvertisement.boardID(manufacturerData: nil, localName: "RinaBoard-80B54EF74801")
        XCTAssertEqual(new, id)
        XCTAssertEqual(newCustom, id)
        XCTAssertEqual(old, id)
        XCTAssertNil(BoardAdvertisement.boardID(manufacturerData: nil, localName: "Rina-4801"))
    }
}
