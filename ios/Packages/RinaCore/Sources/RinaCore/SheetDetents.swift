import Foundation

/// A resting position of a pull-up sheet, shortest first.
public enum SheetStop: Int, CaseIterable, Comparable, Sendable {
    /// Only the sheet's header row shows.
    case collapsed
    /// About half of the space the sheet may take.
    case half
    /// All of the space the sheet may take.
    case full

    public static func < (lhs: SheetStop, rhs: SheetStop) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// The geometry of a three-stop pull-up sheet: how tall it is at each stop,
/// how tall it is while a finger drags it, and where it comes to rest when
/// the finger lifts. Heights are in points and grow upward, so a drag toward
/// the top of the screen is a positive change and a positive velocity.
///
/// It is the whole of the sheet's behaviour that does not need a screen, so
/// the view only reads a finger and draws.
public struct SheetDetents: Equatable, Sendable {
    /// The height of the header row, which is all the collapsed sheet shows.
    public let collapsedHeight: Double
    /// The tallest the sheet may be: the page's height above the bottom bar
    /// (and above the keyboard while one is up).
    public let availableHeight: Double

    /// Stops closer together than this are one stop: with the keyboard up
    /// there may be no room for a half that differs from the other two.
    public static let minimumStopSeparation: Double = 44
    /// A lift faster than this (points per second) is a flick: it moves the
    /// sheet at least one stop the way the finger was going.
    public static let flickVelocity: Double = 300
    /// How far a lift's velocity carries the sheet, in seconds: the release
    /// point is projected this far along its velocity before the nearest
    /// stop is chosen, so a fast flick can pass a stop.
    public static let projectionTime: Double = 0.18
    /// The most the sheet stretches past its full height when pulled on.
    public static let maximumStretch: Double = 36

    public init(collapsedHeight: Double, availableHeight: Double) {
        self.availableHeight = max(0, availableHeight)
        self.collapsedHeight = min(max(0, collapsedHeight), self.availableHeight)
    }

    /// The sheet's height resting at `stop`. Never more than the available
    /// height and never less than the collapsed height.
    public func height(at stop: SheetStop) -> Double {
        switch stop {
        case .collapsed: return collapsedHeight
        case .half: return max(collapsedHeight, availableHeight / 2)
        case .full: return max(collapsedHeight, availableHeight)
        }
    }

    /// The stops that are far enough apart to be told from each other,
    /// shortest first. Collapsed and full always count; half drops out when
    /// it is too close to either.
    public var distinctStops: [SheetStop] {
        var stops: [SheetStop] = [.collapsed]
        let separation = Self.minimumStopSeparation
        if height(at: .full) - height(at: .collapsed) >= separation {
            if height(at: .half) - height(at: .collapsed) >= separation,
               height(at: .full) - height(at: .half) >= separation {
                stops.append(.half)
            }
            stops.append(.full)
        }
        return stops
    }

    /// `stop` if the sheet can rest there, otherwise the nearest stop it can.
    public func resolved(_ stop: SheetStop) -> SheetStop {
        let stops = distinctStops
        if stops.contains(stop) { return stop }
        let target = height(at: stop)
        return stops.min { abs(height(at: $0) - target) < abs(height(at: $1) - target) } ?? .collapsed
    }

    /// The sheet's height while a finger has dragged it `translation` points
    /// (positive is up) from the height it had when the finger landed, which
    /// is a stop's height or, when the finger caught it settling, anything
    /// between. It follows the finger one to one between the collapsed and
    /// full heights, never goes below collapsed (the header row must stay on
    /// screen), and stretches a little, with growing resistance, above full.
    public func height(draggedFromHeight start: Double, by translation: Double) -> Double {
        let raw = start + translation
        let top = height(at: .full)
        if raw <= collapsedHeight { return collapsedHeight }
        if raw <= top { return raw }
        let excess = raw - top
        let limit = Self.maximumStretch
        return top + limit * (1 - 1 / (excess / limit + 1))
    }

    /// Where the sheet rests after the finger lifts at `height` moving at
    /// `velocity` points per second (positive is up).
    ///
    /// A slow lift goes to the nearest stop. A flick goes at least one stop
    /// the way it was moving, and further when it is fast enough to carry
    /// past the next one. A flick against an end stays at that end.
    public func settle(height: Double, velocity: Double) -> SheetStop {
        let stops = distinctStops
        let projected = height + velocity * Self.projectionTime
        let nearest = stops.min { abs(self.height(at: $0) - projected) < abs(self.height(at: $1) - projected) }
            ?? .collapsed
        guard abs(velocity) >= Self.flickVelocity else { return nearest }
        if velocity > 0 {
            guard let next = stops.first(where: { self.height(at: $0) > height + 0.5 }) else { return stops.last ?? .collapsed }
            return max(nearest, next)
        }
        // Stretched past full, the sheet is at full: a flick down leaves it.
        let from = min(height, self.height(at: .full))
        guard let next = stops.last(where: { self.height(at: $0) < from - 0.5 }) else { return .collapsed }
        return min(nearest, next)
    }

    /// The stop a tap on the grabber goes to: up one at a time, and from the
    /// top back to collapsed.
    public func next(after stop: SheetStop) -> SheetStop {
        let stops = distinctStops
        guard let index = stops.firstIndex(of: resolved(stop)), index + 1 < stops.count else { return .collapsed }
        return stops[index + 1]
    }

    /// One stop taller, or the same stop at the top (VoiceOver's increment).
    public func taller(than stop: SheetStop) -> SheetStop {
        let stops = distinctStops
        guard let index = stops.firstIndex(of: resolved(stop)), index + 1 < stops.count else { return resolved(stop) }
        return stops[index + 1]
    }

    /// One stop shorter, or the same stop at the bottom (VoiceOver's decrement).
    public func shorter(than stop: SheetStop) -> SheetStop {
        let stops = distinctStops
        guard let index = stops.firstIndex(of: resolved(stop)), index > 0 else { return resolved(stop) }
        return stops[index - 1]
    }

    /// The settling spring's starting velocity, as a fraction of the distance
    /// left per second (what SwiftUI's `interpolatingSpring` takes), so the
    /// sheet leaves the finger at the finger's speed. Zero when there is no
    /// distance left, and bounded so a wild reading cannot overshoot the stop.
    public func springVelocity(from height: Double, to stop: SheetStop, velocity: Double) -> Double {
        let distance = self.height(at: stop) - height
        guard abs(distance) >= 1 else { return 0 }
        return min(max(velocity / distance, 0), 12)
    }

    /// How far the sheet is from collapsed toward half, 0...1: what fades
    /// the content in as the sheet leaves its collapsed stop.
    public func revealProgress(height: Double) -> Double {
        let span = min(120, self.height(at: .full) - collapsedHeight)
        guard span > 0 else { return 0 }
        return min(1, max(0, (height - collapsedHeight) / span))
    }
}
