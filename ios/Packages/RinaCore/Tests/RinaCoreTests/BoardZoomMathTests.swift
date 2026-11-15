import XCTest
@testable import RinaCore

final class BoardZoomMathTests: XCTestCase {
    private let viewport = CGSize(width: 300, height: 100)

    func testScaleIsClampedToOneThroughFour() {
        XCTAssertEqual(BoardZoomMath.clampedScale(0.2), 1)
        XCTAssertEqual(BoardZoomMath.clampedScale(2.5), 2.5)
        XCTAssertEqual(BoardZoomMath.clampedScale(9), 4)
        XCTAssertEqual(BoardZoomMath.clampedScale(.nan), 1)
    }

    func testNoPanAtOneTimes() {
        let offset = BoardZoomMath.panned(offset: .zero, by: CGSize(width: 50, height: -20), scale: 1, viewport: viewport)
        XCTAssertEqual(offset, .zero)
    }

    func testPanStopsAtTheBoardEdges() {
        // At 3x the board overhangs by one viewport on each axis: half of it each side.
        let far = BoardZoomMath.panned(offset: .zero, by: CGSize(width: 1000, height: -1000), scale: 3, viewport: viewport)
        XCTAssertEqual(far, CGSize(width: 300, height: -100))
        let step = BoardZoomMath.panned(offset: CGSize(width: 10, height: 0), by: CGSize(width: 5, height: 5), scale: 3, viewport: viewport)
        XCTAssertEqual(step, CGSize(width: 15, height: 5))
    }

    func testZoomIsClampedAndReturnsToOne() {
        var state = (scale: CGFloat(1), offset: CGSize.zero)
        state = BoardZoomMath.zoomed(scale: state.scale, offset: state.offset, by: 100, about: CGPoint(x: 300, y: 0), viewport: viewport)
        XCTAssertEqual(state.scale, 4)
        state = BoardZoomMath.zoomed(scale: state.scale, offset: state.offset, by: 0.0001, about: CGPoint(x: 0, y: 0), viewport: viewport)
        XCTAssertEqual(state.scale, 1)
        XCTAssertEqual(state.offset, .zero)
    }

    func testZoomKeepsThePointUnderTheAnchor() {
        let anchor = CGPoint(x: 225, y: 50) // 75 right of centre
        let result = BoardZoomMath.zoomed(scale: 1, offset: .zero, by: 2, about: anchor, viewport: viewport)
        XCTAssertEqual(result.scale, 2)
        // The board point 75 right of centre now sits at 150; the offset pulls it back to 75.
        XCTAssertEqual(result.offset.width, -75, accuracy: 0.001)
        XCTAssertEqual(result.offset.height, 0, accuracy: 0.001)
    }

    func testZoomingOutPullsTheOffsetBackInsideTheBoard() {
        let out = BoardZoomMath.zoomed(scale: 4, offset: CGSize(width: 450, height: 150), by: 0.5, about: CGPoint(x: 150, y: 50), viewport: viewport)
        XCTAssertEqual(out.scale, 2)
        XCTAssertLessThanOrEqual(abs(out.offset.width), 150)
        XCTAssertLessThanOrEqual(abs(out.offset.height), 50)
    }

    func testWheelZoomDirection() {
        XCTAssertGreaterThan(BoardZoomMath.wheelZoomFactor(forScrollDelta: -10), 1)
        XCTAssertLessThan(BoardZoomMath.wheelZoomFactor(forScrollDelta: 10), 1)
        XCTAssertEqual(BoardZoomMath.wheelZoomFactor(forScrollDelta: 0), 1)
    }
}
