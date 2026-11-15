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

    /// M2: at every window width down to the Mac minimum, two columns are
    /// exactly equal, start at the leading edge and end at the trailing edge.
    func testTwoColumnFramesFillAnyWindowWidth() {
        for width: CGFloat in [520, 1024, 1040, 1100, 1350, 1568, 2000] {
            let frames = EqualColumns.frames(in: CGRect(x: 0, y: 0, width: width, height: 600), count: 2, gap: 16)
            XCTAssertEqual(frames.count, 2)
            XCTAssertEqual(frames[0].width, frames[1].width, accuracy: 0.001)
            XCTAssertEqual(frames[0].width, (width - 16) / 2, accuracy: 0.001)
            XCTAssertEqual(frames[0].x, 0, accuracy: 0.001)
            XCTAssertEqual(frames[1].x + frames[1].width, width, accuracy: 0.001, "width \(width)")
            XCTAssertEqual(frames[1].x - (frames[0].x + frames[0].width), 16, accuracy: 0.001)
        }
    }
}
