import XCTest
@testable import RinaBoard

/// Y4: the Board Expressions list leaves room for the floating search field
/// only where the field actually floats over the list.
final class Y4PagesMetricsTests: XCTestCase {
    func testClearanceCoversTheFloatingFieldWhenItFloats() {
        XCTAssertGreaterThanOrEqual(FaceLibraryView.bottomClearance(searchFloatsAtBottom: true),
                                    PillMetrics.height + 16)
    }

    func testNoDeadSpaceWhenSearchIsInTheNavigationBar() {
        XCTAssertEqual(FaceLibraryView.bottomClearance(searchFloatsAtBottom: false), 0)
    }
}
