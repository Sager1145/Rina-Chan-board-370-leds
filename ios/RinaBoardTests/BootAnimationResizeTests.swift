import UIKit
import XCTest
@testable import RinaBoard

@MainActor
final class BootAnimationResizeTests: XCTestCase {
    // Drives the actual UIKit/CA stage, including an outro scheduled before
    // its first layout, then the outer/inner Duo and iPad rotation sizes.
    func testRevealUsesFirstValidBoundsWithoutRestartingItsClock() throws {
        try assertResizeSequence(startingAt: .zero)
    }

    func testRevealKeepsItsFeatherWhenFoldedAndRotatedMidOutro() throws {
        try assertResizeSequence(startingAt: CGSize(width: 466, height: 678))
    }

    /// A resize inside a UIKit animation (rotation, fold, window resize)
    /// must move the loader's centre *with* that animation, on its curve, so
    /// the avatar is centred in every frame rather than jumping to the final
    /// centre while the stage is still the old size.
    func testCentreFollowsAnAnimatedResize() throws {
        let stage = BootStageView(frame: CGRect(x: 0, y: 0, width: 669, height: 951))
        stage.layoutIfNeeded()
        let avatar = try XCTUnwrap(Self.descendants(of: stage).first { $0.layer.cornerRadius == 53 })
        let group = try XCTUnwrap(avatar.superview)
        XCTAssertNotIdentical(group, stage, "Avatar sits in a centred group, not directly on the stage")

        UIView.animate(withDuration: 0.3) {
            stage.frame = CGRect(x: 0, y: 0, width: 951, height: 669)
            stage.layoutIfNeeded()
        }
        XCTAssertEqual(group.center, CGPoint(x: 475.5, y: 334.5))
        XCTAssertNotNil(group.layer.animation(forKey: "position"),
                        "The centre must ride the resize animation, not jump")
    }

    private static func descendants(of view: UIView) -> [UIView] {
        view.subviews + view.subviews.flatMap { descendants(of: $0) }
    }

    private func assertResizeSequence(startingAt size: CGSize) throws {
        let stage = BootStageView(frame: CGRect(origin: .zero, size: size))
        stage.setNeedsLayout()
        stage.layoutIfNeeded()
        stage.breathe(period: 1.62, since: Date())
        stage.runOutro(since: Date())
        let blur = try XCTUnwrap(stage.subviews.compactMap { $0 as? UIVisualEffectView }.first)
        let mask = try XCTUnwrap(blur.mask)
        let gradient = try XCTUnwrap(mask.layer as? CAGradientLayer)
        let original = try XCTUnwrap(gradient.animation(forKey: "reveal") as? CAKeyframeAnimation)
        for size in [CGSize(width: 466, height: 678), CGSize(width: 668, height: 950),
                     CGSize(width: 950, height: 668), CGSize(width: 834, height: 1194),
                     CGSize(width: 1194, height: 834), CGSize(width: 466, height: 678)] {
            stage.bounds.size = size
            stage.setNeedsLayout()
            stage.layoutIfNeeded()
            let animation = try XCTUnwrap(gradient.animation(forKey: "reveal") as? CAKeyframeAnimation)
            XCTAssertEqual(animation.beginTime, original.beginTime, accuracy: 0.001)
            XCTAssertEqual(animation.duration, original.duration)
            let stops = try XCTUnwrap(animation.values?.last as? [NSNumber])
            let extentX = (gradient.endPoint.x - 0.5) * size.width
            let extentY = (gradient.endPoint.y - 0.5) * size.height
            XCTAssertEqual(extentX, extentY, accuracy: 0.001, "Reveal must stay circular")
            XCTAssertEqual((stops[2].doubleValue - stops[1].doubleValue) * extentX,
                           100, accuracy: 0.001, "Resize must retain a 100 pt feather")
            XCTAssertGreaterThan(stops[1].doubleValue * extentX,
                                 hypot(size.width / 2, size.height / 2), "Reveal must clear every corner")
            XCTAssertEqual(blur.frame.size, size)
            XCTAssertEqual(mask.frame.size, size)
            let avatar = try XCTUnwrap(Self.descendants(of: stage).first { $0.layer.cornerRadius == 53 })
            XCTAssertEqual(avatar.bounds.size, CGSize(width: 106, height: 106))
            let centre = try XCTUnwrap(avatar.superview).convert(avatar.center, to: stage)
            XCTAssertEqual(centre.x, size.width / 2, accuracy: 0.001, "Avatar must stay centred")
            XCTAssertEqual(centre.y, size.height / 2, accuracy: 0.001, "Avatar must stay centred")
        }
    }
}
