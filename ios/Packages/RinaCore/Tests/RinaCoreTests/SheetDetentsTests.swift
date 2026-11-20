import XCTest
@testable import RinaCore

final class SheetDetentsTests: XCTestCase {
    /// An iPhone 17 page above its tab bar, and the row the sheet shows collapsed.
    private let phone = SheetDetents(collapsedHeight: 72, availableHeight: 700)

    // MARK: Heights

    func testThreeStopsAreCollapsedHalfAndFull() {
        XCTAssertEqual(phone.height(at: .collapsed), 72)
        XCTAssertEqual(phone.height(at: .half), 350)
        XCTAssertEqual(phone.height(at: .full), 700)
        XCTAssertEqual(phone.distinctStops, [.collapsed, .half, .full])
    }

    func testNoStopIsTallerThanThePageOrShorterThanTheRow() {
        for available in [0.0, 40, 72, 100, 200, 380, 700, 1200] {
            let detents = SheetDetents(collapsedHeight: 72, availableHeight: available)
            var previous = 0.0
            for stop in SheetStop.allCases {
                let height = detents.height(at: stop)
                XCTAssertLessThanOrEqual(height, available, "\(stop) in \(available)")
                XCTAssertGreaterThanOrEqual(height, detents.collapsedHeight, "\(stop) in \(available)")
                XCTAssertGreaterThanOrEqual(height, previous, "stops grow, \(available)")
                previous = height
            }
        }
    }

    func testHalfDropsOutWhenThereIsNoRoomForIt() {
        // 150 pt: half (75) is the collapsed row; full is far enough to be a stop.
        let tight = SheetDetents(collapsedHeight: 72, availableHeight: 150)
        XCTAssertEqual(tight.distinctStops, [.collapsed, .full])
        XCTAssertEqual(tight.resolved(.half), .collapsed)
        XCTAssertEqual(tight.next(after: .collapsed), .full)
        XCTAssertEqual(tight.next(after: .full), .collapsed)
        // 100 pt: nothing but the row.
        let none = SheetDetents(collapsedHeight: 72, availableHeight: 100)
        XCTAssertEqual(none.distinctStops, [.collapsed])
        XCTAssertEqual(none.resolved(.full), .collapsed)
        XCTAssertEqual(none.next(after: .collapsed), .collapsed)
        XCTAssertEqual(none.settle(height: 90, velocity: 2000), .collapsed)
    }

    // MARK: Following the finger

    func testTheSheetFollowsTheFingerOneToOneBetweenItsEnds() {
        XCTAssertEqual(phone.height(draggedFromHeight: 72, by: 100), 172)
        XCTAssertEqual(phone.height(draggedFromHeight: 350, by: -100), 250)
        XCTAssertEqual(phone.height(draggedFromHeight: 350, by: 350), 700)
        // Caught mid-settle at 500, not on a stop.
        XCTAssertEqual(phone.height(draggedFromHeight: 500, by: 20), 520)
    }

    func testTheRowNeverGoesBelowTheBottom() {
        XCTAssertEqual(phone.height(draggedFromHeight: 72, by: -300), 72)
        XCTAssertEqual(phone.height(draggedFromHeight: 350, by: -1000), 72)
    }

    func testPullingAboveFullStretchesWithGrowingResistance() {
        let small = phone.height(draggedFromHeight: 700, by: 20)
        let large = phone.height(draggedFromHeight: 700, by: 200)
        let huge = phone.height(draggedFromHeight: 700, by: 5000)
        XCTAssertGreaterThan(small, 700)
        XCTAssertLessThan(small, 720)
        XCTAssertGreaterThan(large, small)
        XCTAssertGreaterThan(huge, large)
        XCTAssertLessThan(huge, 700 + SheetDetents.maximumStretch)
    }

    // MARK: Settling

    func testASlowLiftGoesToTheNearestStop() {
        XCTAssertEqual(phone.settle(height: 80, velocity: 0), .collapsed)
        XCTAssertEqual(phone.settle(height: 200, velocity: 0), .collapsed)
        XCTAssertEqual(phone.settle(height: 230, velocity: 0), .half)
        XCTAssertEqual(phone.settle(height: 500, velocity: 0), .half)
        XCTAssertEqual(phone.settle(height: 540, velocity: 0), .full)
        XCTAssertEqual(phone.settle(height: 730, velocity: 0), .full)
        // Below the flick threshold the velocity only nudges the choice.
        XCTAssertEqual(phone.settle(height: 200, velocity: 100), .half)
        XCTAssertEqual(phone.settle(height: 200, velocity: -100), .collapsed)
    }

    func testAFlickMovesAtLeastOneStopItsOwnWay() {
        // Barely off collapsed, flicked up: half, though collapsed is nearer.
        XCTAssertEqual(phone.settle(height: 90, velocity: 400), .half)
        // Barely under full, flicked down: half, though full is nearer.
        XCTAssertEqual(phone.settle(height: 680, velocity: -400), .half)
        // From half either way.
        XCTAssertEqual(phone.settle(height: 360, velocity: 500), .full)
        XCTAssertEqual(phone.settle(height: 340, velocity: -500), .collapsed)
        // Dragged up past half, then flicked back down: half, the stop below
        // the finger, not all the way to collapsed.
        XCTAssertEqual(phone.settle(height: 450, velocity: -400), .half)
    }

    func testAFastFlickCarriesPastTheMiddleStop() {
        XCTAssertEqual(phone.settle(height: 120, velocity: 3000), .full)
        XCTAssertEqual(phone.settle(height: 650, velocity: -3000), .collapsed)
        // An ordinary flick does not.
        XCTAssertEqual(phone.settle(height: 120, velocity: 800), .half)
        XCTAssertEqual(phone.settle(height: 650, velocity: -800), .half)
    }

    func testAFlickAgainstAnEndStaysThere() {
        XCTAssertEqual(phone.settle(height: 72, velocity: -2000), .collapsed)
        XCTAssertEqual(phone.settle(height: 700, velocity: 2000), .full)
        XCTAssertEqual(phone.settle(height: 725, velocity: 2000), .full)
        // Stretched past full and flicked down: one stop down, as from full.
        XCTAssertEqual(phone.settle(height: 725, velocity: -400), .half)
        XCTAssertEqual(phone.settle(height: 700, velocity: -400), .half)
    }

    // MARK: Stepping

    func testATapOnTheGrabberStepsThroughTheStopsAndWrapsToCollapsed() {
        XCTAssertEqual(phone.next(after: .collapsed), .half)
        XCTAssertEqual(phone.next(after: .half), .full)
        XCTAssertEqual(phone.next(after: .full), .collapsed)
    }

    func testVoiceOverStepsStopAtTheEnds() {
        XCTAssertEqual(phone.taller(than: .collapsed), .half)
        XCTAssertEqual(phone.taller(than: .half), .full)
        XCTAssertEqual(phone.taller(than: .full), .full)
        XCTAssertEqual(phone.shorter(than: .full), .half)
        XCTAssertEqual(phone.shorter(than: .half), .collapsed)
        XCTAssertEqual(phone.shorter(than: .collapsed), .collapsed)
    }

    // MARK: Spring

    func testTheSpringStartsAtTheFingersSpeedTowardTheStop() {
        // 278 pt left at 556 pt/s: twice the distance per second.
        XCTAssertEqual(phone.springVelocity(from: 72, to: .half, velocity: 556), 2, accuracy: 0.001)
        // Going down, both signs flip.
        XCTAssertEqual(phone.springVelocity(from: 350, to: .collapsed, velocity: -556), 2, accuracy: 0.001)
        // Moving away from the stop it settles on: no head start.
        XCTAssertEqual(phone.springVelocity(from: 300, to: .half, velocity: -200), 0)
        // Already there, or a wild reading: bounded.
        XCTAssertEqual(phone.springVelocity(from: 350, to: .half, velocity: 900), 0)
        XCTAssertEqual(phone.springVelocity(from: 345, to: .half, velocity: 9000), 12)
    }

    func testTheListFadesInAsTheSheetLeavesCollapsed() {
        XCTAssertEqual(phone.revealProgress(height: 72), 0)
        XCTAssertEqual(phone.revealProgress(height: 132), 0.5, accuracy: 0.001)
        XCTAssertEqual(phone.revealProgress(height: 350), 1)
        XCTAssertEqual(phone.revealProgress(height: 10), 0)
        XCTAssertEqual(SheetDetents(collapsedHeight: 72, availableHeight: 72).revealProgress(height: 72), 0)
    }
}
