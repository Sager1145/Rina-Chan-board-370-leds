import XCTest
@testable import RinaBoard

/// Rules from the iPhone walk fix pass (group Y3): measurements and
/// mappings that a layout change could quietly undo.
@MainActor
final class SettingsDebugRulesTests: XCTestCase {
    func testLogFilterChipsAreFullTouchTargets() {
        #if !targetEnvironment(macCatalyst)
        XCTAssertGreaterThanOrEqual(LogChipMetrics.tapHeight, 44)
        #endif
        XCTAssertLessThanOrEqual(LogChipMetrics.capsuleHeight, LogChipMetrics.tapHeight)
    }

    func testWiFiModePickerNeverHasNoValue() {
        for mode in ["off", "ap", "sta", "sta_or_ap"] {
            XCTAssertEqual(BoardNetworkSettingsView.displayedMode(mode), mode)
        }
        // A status with no mode, or one this app has no row for.
        XCTAssertEqual(BoardNetworkSettingsView.displayedMode(nil), BoardNetworkSettingsView.unknownMode)
        XCTAssertEqual(BoardNetworkSettingsView.displayedMode(""), BoardNetworkSettingsView.unknownMode)
        XCTAssertEqual(BoardNetworkSettingsView.displayedMode("mesh"), BoardNetworkSettingsView.unknownMode)
    }
}
