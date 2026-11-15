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

    func testThreeColumnsNeedSubSubMenuAndRoom() {
        let minimum = SettingsColumnLayout.minimumColumnWidth
        XCTAssertEqual(SettingsColumnLayout.resolve(width: minimum * 3, pageHasSubSubMenu: true).count, 3)
        XCTAssertEqual(SettingsColumnLayout.resolve(width: minimum * 3 - 1, pageHasSubSubMenu: true).count, 2)
        XCTAssertEqual(SettingsColumnLayout.resolve(width: 3000, pageHasSubSubMenu: false).count, 2)
        XCTAssertEqual(SettingsColumnLayout.resolve(width: 3000, pageHasSubSubMenu: true, isDuo: true).count, 2)
    }

    func testSettingsColumnsAreEqualWidth() {
        for width: CGFloat in [1024, 1079, 1080, 1194, 1366] {
            for sub in [false, true] {
                let layout = SettingsColumnLayout.resolve(width: width, pageHasSubSubMenu: sub)
                let widths = layout.widths(total: width)
                XCTAssertEqual(Set(widths).count, 1)
                XCTAssertEqual(widths.reduce(0, +), width, accuracy: 0.001)
            }
        }
    }

    func testOnlyGroupsHasASubSubMenu() {
        XCTAssertTrue(SettingsColumnLayout.hasSubSubMenu(.groups))
        XCTAssertFalse(SettingsColumnLayout.hasSubSubMenu(.about))
    }
}
