import UIKit
import XCTest
@testable import RinaBoard

/// The board's two-finger zoom must count fingers only: an Apple Pencil
/// drawing on the board plus one finger is not a pinch.
@MainActor
final class BoardPreviewZoomTouchTypeTests: XCTestCase {
    func testTwoFingerTransformAcceptsDirectTouchesOnly() {
        let recognizer = TwoFingerTransformRecognizer(target: nil, action: nil)
        XCTAssertEqual(recognizer.allowedTouchTypes,
                       [NSNumber(value: UITouch.TouchType.direct.rawValue)])
        XCTAssertFalse(recognizer.allowedTouchTypes.contains(NSNumber(value: UITouch.TouchType.pencil.rawValue)))
    }

    /// Catalyst trackpad scroll and the wheel arrive as scroll events, not
    /// touches: the pan takes continuous and discrete scrolls and no touch,
    /// so one finger on a phone never pans.
    func testScrollPanTakesScrollEventsAndNoTouches() {
        let view = TwoFingerTransformTracker.TrackerView(frame: .zero)
        XCTAssertEqual(view.scrollPan.allowedScrollTypesMask, .all)
        XCTAssertTrue(view.scrollPan.allowedTouchTypes.isEmpty)
    }

    /// A scroll view's own pan (the page's list) waits for the board's scroll
    /// pan and never recognizes alongside it; other recognizers are untouched.
    func testScrollPanKeepsTheListsPanFromRecognizingAlongside() {
        let view = TwoFingerTransformTracker.TrackerView(frame: .zero)
        let list = UIScrollView()  // the pan's view is weak: keep the scroll view alive
        let listPan = list.panGestureRecognizer
        XCTAssertTrue(view.gestureRecognizer(view.scrollPan, shouldBeRequiredToFailBy: listPan))
        XCTAssertFalse(view.gestureRecognizer(view.scrollPan, shouldRecognizeSimultaneouslyWith: listPan))
        let tap = UITapGestureRecognizer()
        XCTAssertFalse(view.gestureRecognizer(view.scrollPan, shouldBeRequiredToFailBy: tap))
        XCTAssertTrue(view.gestureRecognizer(view.scrollPan, shouldRecognizeSimultaneouslyWith: tap))
        withExtendedLifetime(list) {}
    }
}
