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

    func testThirdColumnExistsOnlyWhileASubSubPageIsOpen() {
        let minimum = SettingsColumnLayout.minimumColumnWidth
        for width: CGFloat in [1024, minimum * 3, 3000] {
            XCTAssertEqual(SettingsColumnLayout.resolve(width: width).count, 2, "closed at \(width)")
        }
        XCTAssertEqual(SettingsColumnLayout.resolve(width: minimum * 3, subSubOpen: true).count, 3)
        XCTAssertEqual(SettingsColumnLayout.resolve(width: minimum * 3 - 1, subSubOpen: true).count, 2)
        XCTAssertEqual(SettingsColumnLayout.resolve(width: 3000, isDuo: true, subSubOpen: true).count, 2)
    }

    func testAccessibilityTextNeedsWiderColumns() {
        let large = SettingsColumnLayout.minimumColumnWidth * 3
        XCTAssertEqual(SettingsColumnLayout.resolve(width: large, dynamicTypeSize: .accessibility3,
                                                    subSubOpen: true).count, 2)
        XCTAssertEqual(SettingsColumnLayout.resolve(
            width: SettingsColumnLayout.accessibilityMinimumColumnWidth * 3,
            dynamicTypeSize: .accessibility3, subSubOpen: true).count, 3)
    }

    func testSettingsColumnsAreEqualWidth() {
        for width: CGFloat in [1024, 1079, 1080, 1194, 1366] {
            for open in [false, true] {
                let widths = SettingsColumnLayout.resolve(width: width, subSubOpen: open).widths(total: width)
                XCTAssertEqual(Set(widths).count, 1)
                XCTAssertEqual(widths.reduce(0, +), width, accuracy: 0.001)
            }
        }
    }
}
