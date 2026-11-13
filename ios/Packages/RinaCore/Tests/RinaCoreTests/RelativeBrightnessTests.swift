import XCTest
@testable import RinaCore

/// F1 (design 3.6 and 3.12): the master brightness slider of several units
/// moves them all by the same step and keeps their differences.
final class RelativeBrightnessTests: XCTestCase {
    private typealias Start = RelativeBrightness.Start
    private let range = 10...200

    private func starts(_ values: [Int]) -> [Start] { values.map { Start(value: $0, range: range) } }

    func testTheMasterPositionIsTheRoundedMean() {
        XCTAssertEqual(RelativeBrightness.mean([40, 160]), 100)
        XCTAssertEqual(RelativeBrightness.mean([40, 41]), 41)
        XCTAssertEqual(RelativeBrightness.mean([30]), 30)
        XCTAssertNil(RelativeBrightness.mean([]))
    }

    func testEveryUnitMovesByTheSameStepAndDifferencesStay() {
        let moved = RelativeBrightness.moved(starts(RelativeBrightness.fixture), by: 20)
        XCTAssertEqual(moved, [60, 120, 180])
        XCTAssertEqual(moved[1] - moved[0], 60)
        XCTAssertEqual(moved[2] - moved[1], 60)
    }

    func testNoUnitIsEverSetToAnotherUnitsValue() {
        for delta in stride(from: -190, through: 190, by: 5) {
            let moved = RelativeBrightness.moved(starts([60, 100, 140]), by: delta)
            let inRange = delta > -50 && delta < 60
            if inRange { XCTAssertEqual(Set(moved).count, 3, "delta \(delta)") }
        }
        // Dragging the master to a value does not give any unit that value.
        XCTAssertNotEqual(RelativeBrightness.moved(starts([40, 160]), by: 10).first, 100)
    }

    func testAUnitAtALimitStopsAndTheOthersGoOn() {
        let moved = RelativeBrightness.moved(starts([20, 100, 190]), by: 50)
        XCTAssertEqual(moved, [70, 150, 200], "the unit at 190 stops at 200, the others keep moving")
        let down = RelativeBrightness.moved(starts([20, 100, 190]), by: -50)
        XCTAssertEqual(down, [10, 50, 140])
    }

    func testDraggingBackWithinTheSameGestureRestoresTheDifferences() {
        let begin = starts([20, 100, 190])
        _ = RelativeBrightness.moved(begin, by: 150)   // squashed against the top
        XCTAssertEqual(RelativeBrightness.moved(begin, by: 0), [20, 100, 190], "the gesture's start snapshot is used")
        XCTAssertEqual(RelativeBrightness.moved(begin, by: 10), [30, 110, 200])
    }

    func testEachUnitKeepsItsOwnRange() {
        let mixed = [Start(value: 100, range: 10...150), Start(value: 100, range: 20...200)]
        XCTAssertEqual(RelativeBrightness.moved(mixed, by: 80), [150, 180])
        XCTAssertEqual(RelativeBrightness.moved(mixed, by: -120), [10, 20])
    }

    func testASingleUnitFollowsTheMasterExactly() {
        XCTAssertEqual(RelativeBrightness.moved(starts([77]), by: 23), [100])
    }
}

private extension RelativeBrightness {
    static let fixture = [40, 100, 160]
}
