import CoreGraphics
import Foundation

/// The pan and zoom arithmetic of the magnified board preview, free of any
/// view or recogniser so its limits can be tested directly.
///
/// The transform the preview applies is `scale` about the viewport's centre,
/// then `offset` in screen points. Every function here keeps that transform
/// inside the limits: zoom between `minScale` and `maxScale`, and a pan that
/// never shows an empty edge of the board.
public enum BoardZoomMath {
    public static let minScale: CGFloat = 1
    public static let maxScale: CGFloat = 4

    /// Scale limited to `minScale`...`maxScale`.
    public static func clampedScale(_ scale: CGFloat) -> CGFloat {
        guard scale.isFinite else { return minScale }
        return min(max(scale, minScale), maxScale)
    }

    /// The most the magnified board can be moved from centre: half of what it
    /// overhangs the viewport on each axis. Zero at 1x.
    public static func slack(scale: CGFloat, viewport: CGSize) -> CGSize {
        CGSize(width: max((scale - 1) * viewport.width / 2, 0),
               height: max((scale - 1) * viewport.height / 2, 0))
    }

    /// `offset` limited so the board still covers the viewport.
    public static func clampedOffset(_ offset: CGSize, scale: CGFloat, viewport: CGSize) -> CGSize {
        let slack = slack(scale: scale, viewport: viewport)
        return CGSize(width: min(max(offset.width, -slack.width), slack.width),
                      height: min(max(offset.height, -slack.height), slack.height))
    }

    /// `offset` moved by `delta` screen points (a scroll or drag), clamped.
    public static func panned(offset: CGSize, by delta: CGSize, scale: CGFloat, viewport: CGSize) -> CGSize {
        clampedOffset(CGSize(width: offset.width + delta.width, height: offset.height + delta.height),
                      scale: scale, viewport: viewport)
    }

    /// Multiplies the scale by `factor`, clamped, keeping the board point under
    /// `anchor` (in the viewport's own space, origin top-left) under it.
    public static func zoomed(scale: CGFloat, offset: CGSize, by factor: CGFloat, about anchor: CGPoint,
                              viewport: CGSize) -> (scale: CGFloat, offset: CGSize) {
        guard scale > 0, factor.isFinite, factor > 0 else {
            return (clampedScale(scale), clampedOffset(offset, scale: clampedScale(scale), viewport: viewport))
        }
        let newScale = clampedScale(scale * factor)
        let applied = newScale / scale
        let centre = CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        // The point under the anchor, relative to the centre, scales by
        // `applied`; the offset makes up the difference.
        let moved = CGSize(
            width: (anchor.x - centre.x) - (anchor.x - centre.x - offset.width) * applied,
            height: (anchor.y - centre.y) - (anchor.y - centre.y - offset.height) * applied)
        return (newScale, clampedOffset(moved, scale: newScale, viewport: viewport))
    }

    /// The zoom factor for a mouse wheel or trackpad scroll of `delta` points
    /// (positive scrolls the content down) while a zoom modifier is held.
    public static func wheelZoomFactor(forScrollDelta delta: CGFloat) -> CGFloat {
        exp(-delta * 0.01)
    }
}
