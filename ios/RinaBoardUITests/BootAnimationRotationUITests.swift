import XCTest
import UIKit

@MainActor
final class BootAnimationRotationUITests: XCTestCase {
    func testLoaderTracksWindowDuringOrientationRequests() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-initialTab", "control", "-bootMinimumDisplay", "45",
                               "-disableStarAnimation", "YES"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        defer {
            app.terminate()
            XCUIDevice.shared.orientation = .portrait
        }
        let loader = app.descendants(matching: .any)["boot.loader"].firstMatch
        XCTAssertTrue(loader.waitForExistence(timeout: 10))
        let initialWindow = app.windows.firstMatch.frame
        // Duo's closed outer display intentionally remains portrait.
        let isDuoInner = UIDevice.current.userInterfaceIdiom == .phone
            && min(initialWindow.width, initialWindow.height) >= 600
        let canRotate = UIDevice.current.userInterfaceIdiom == .pad
            || min(initialWindow.width, initialWindow.height) >= 600
        var orientations: [UIDeviceOrientation] = [.landscapeLeft, .landscapeRight]
        // This Duo runtime leaves the window landscape for an upside-down
        // sensor request. iPad supports that additional interface direction.
        if UIDevice.current.userInterfaceIdiom == .pad { orientations.append(.portraitUpsideDown) }
        orientations.append(.portrait)
        for orientation in orientations {
            XCUIDevice.shared.orientation = orientation
            let coversWindow = NSPredicate { _, _ in
                guard loader.exists else { return false }
                let window = app.windows.firstMatch.frame
                let frame = loader.frame
                let expectsLandscape = canRotate && (orientation == .landscapeLeft || orientation == .landscapeRight)
                // Device Hub owns Duo's display rotation; XCUIDevice may
                // update only its sensor. Real Duo rotations/folds are driven
                // through Device Hub stress checks. iPad must actually rotate.
                if !isDuoInner && (window.width > window.height) != expectsLandscape { return false }
                return abs(frame.width - window.width) < 2 && abs(frame.height - window.height) < 2
            }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: coversWindow, object: app)],
                                         timeout: 5), .completed,
                           "orientation=\(orientation.rawValue), window=\(app.windows.firstMatch.frame), loader=\(loader.frame)")
            let capture = XCTAttachment(screenshot: app.screenshot())
            capture.name = "Boot-\(orientation.rawValue)"
            capture.lifetime = .keepAlways
            add(capture)
        }
    }

    func testDeveloperSectionCanExtendAndReplayLoader() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-initialTab", "settings", "-AppleLanguages", "(zh-Hans)",
                               "-disableStarAnimation", "YES"]
        app.launch()
        defer { app.terminate() }
        let loader = app.descendants(matching: .any)["boot.loader"].firstMatch
        XCTAssertTrue(loader.waitForNonExistence(timeout: 15))
        // The boot tools are app-only and sit under 通用 › 开发.
        let general = app.buttons["settings.category.application"]
        XCTAssertTrue(general.waitForExistence(timeout: 10))
        for _ in 0..<6 {
            if general.isHittable { break }
            app.swipeUp()
        }
        general.tap()
        XCTAssertTrue(app.descendants(matching: .any)["settings.detail.application"].waitForExistence(timeout: 5))
        let slider = app.sliders["debug.boot.minimumDisplay"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        // 开发 ends the page: bring it clear of the Control Center card. The
        // drag starts near the top, since one that starts on the slider
        // moves the slider instead of the page.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.1)))
        slider.adjust(toNormalizedSliderPosition: 0.25)
        XCTAssertNotEqual(slider.value as? String, "0", "The slider did not move")
        let replay = app.buttons["debug.boot.replay"]
        XCTAssertTrue(replay.isHittable)
        replay.tap()
        XCTAssertTrue(loader.waitForExistence(timeout: 3))
        XCTAssertFalse(loader.waitForNonExistence(timeout: 5), "The developer option must extend playback")
        XCTAssertTrue(loader.waitForNonExistence(timeout: 25))
        slider.adjust(toNormalizedSliderPosition: 0)
    }

}
