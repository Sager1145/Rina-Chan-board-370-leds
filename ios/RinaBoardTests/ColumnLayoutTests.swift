import XCTest
import SwiftUI
import UIKit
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

/// M2: two `List` columns in `EqualColumnsLayout`, hosted at several window
/// widths: neither list's frame may extend past the container, and the right
/// one ends exactly at the trailing edge, however wide its rows want to be.
@MainActor
final class EqualColumnsHostedTests: XCTestCase {
    private final class Frames { var left = CGRect.zero; var right = CGRect.zero }

    func testListColumnsStayInsideTheContainer() {
        for width: CGFloat in [1024, 1040, 1100, 1350, 1568, 2000] {
            let frames = Frames()
            let wideRow = HStack {
                ForEach(0..<6, id: \.self) { _ in
                    Text("Live Preview").lineLimit(1).frame(maxWidth: .infinity)
                }
            }
            let view = EqualColumnsLayout(gap: 16) {
                List { wideRow }
                    .background(GeometryReader { proxy in
                        Color.clear.onAppear { frames.left = proxy.frame(in: .global) }
                    })
                List { wideRow }
                    .contentMargins(.trailing, 20, for: .scrollContent)
                    .background(GeometryReader { proxy in
                        Color.clear.onAppear { frames.right = proxy.frame(in: .global) }
                    })
            }
            let host = UIHostingController(rootView: view)
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 700))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            XCTAssertEqual(frames.left.width, frames.right.width, accuracy: 0.5, "width \(width)")
            XCTAssertEqual(frames.left.width, (width - 16) / 2, accuracy: 1, "width \(width)")
            XCTAssertLessThanOrEqual(frames.right.maxX, width + 0.5, "right column past the edge at \(width)")
            XCTAssertEqual(frames.right.maxX, width, accuracy: 1, "trailing margin at \(width)")
            XCTAssertGreaterThanOrEqual(frames.left.minX, -0.5)
        }
    }
}
