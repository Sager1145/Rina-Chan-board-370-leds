import XCTest
@testable import RinaBoard

final class ColumnLayoutTests: XCTestCase {
    func testEqualWidthsAreIdenticalAndFillTheSpace() {
        for count in 1...4 {
            for total: CGFloat in [0, 320, 1000, 1366.5] {
                let w = EqualColumns.widths(total: total, count: count, gap: 16)
                XCTAssertEqual(w.count, count)
                XCTAssertEqual(Set(w).count, 1)
                XCTAssertGreaterThanOrEqual(w[0], 0)
                if total >= 48 { XCTAssertEqual(w.reduce(0, +) + 16 * CGFloat(count - 1), total, accuracy: 0.001) }
            }
        }
        XCTAssertTrue(EqualColumns.widths(total: 100, count: 0, gap: 0).isEmpty)
    }

    func testThreeColumnsNeedRoom() {
        let minimum = SettingsColumnLayout.minimumColumnWidth
        XCTAssertEqual(SettingsColumnLayout.resolve(width: minimum * 3).count, 3)
        XCTAssertEqual(SettingsColumnLayout.resolve(width: minimum * 3 - 1).count, 2)
        XCTAssertEqual(SettingsColumnLayout.resolve(width: 3000, isDuo: true).count, 2)
    }

    func testAccessibilityTextNeedsWiderColumns() {
        let large = SettingsColumnLayout.minimumColumnWidth * 3
        XCTAssertEqual(SettingsColumnLayout.resolve(width: large, dynamicTypeSize: .accessibility3).count, 2)
        XCTAssertEqual(SettingsColumnLayout.resolve(
            width: SettingsColumnLayout.accessibilityMinimumColumnWidth * 3,
            dynamicTypeSize: .accessibility3).count, 3)
    }

    func testSettingsColumnsAreEqualWidth() {
        for width: CGFloat in [1024, 1079, 1080, 1194, 1366] {
            let widths = SettingsColumnLayout.resolve(width: width).widths(total: width)
            XCTAssertEqual(Set(widths).count, 1)
            XCTAssertEqual(widths.reduce(0, +), width, accuracy: 0.001)
        }
    }
}
