import XCTest
@testable import RinaBoard

/// Y4: the Board Expressions list must leave room for the floating search
/// field (empty state and last row), at least a 44 pt field plus its margins.
final class Y4PagesMetricsTests: XCTestCase {
    func testSearchFieldClearanceCoversTheFloatingField() {
        XCTAssertGreaterThanOrEqual(FaceLibraryView.searchFieldClearance, PillMetrics.height + 16)
    }
}
