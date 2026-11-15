import Foundation

extension ModeBanner {
    /// A banner that is about the page's own action: a board in another
    /// mode, or another device's run. This is what the notice overlay on the
    /// preview is drawn for, and what pauses the preview (`PreviewPause`).
    public var showsNotice: Bool {
        switch tone {
        case .switchNeeded, .mixed, .lockedByOtherDevice: return true
        case .neutral, .notConnected, .reading: return false
        }
    }
}

/// When a page's preview stands still (J9): while the mode notice is drawn
/// over it. Decided from the same banner as the notice (`showsNotice`), so
/// the two can never disagree; resumes by itself when the notice goes away.
public enum PreviewPause {
    /// Whether the page's on-board picture is paused: no animation, no
    /// live frames. Every page, the first one included.
    public static func isPaused(page: ContentPage, banner: ModeBanner) -> Bool {
        banner.showsNotice
    }

    /// Whether the page's draft preview is paused. The control page's draft
    /// is an editor, not an animation, so it keeps drawing what is edited.
    public static func isDraftPaused(page: ContentPage, banner: ModeBanner) -> Bool {
        page != .control && isPaused(page: page, banner: banner)
    }

    /// Whether one board's tile of a group preview is paused: only a board
    /// that is not in the page's mode (left the stitch, in another mode);
    /// the others keep scrolling. Another device's run holds every board, so
    /// then every member is paused (the notice is drawn over the whole preview).
    public static func isMemberPaused(banner: ModeBanner, boardID: String) -> Bool {
        if banner.tone == .lockedByOtherDevice { return true }
        return banner.lines.contains { $0.id == boardID && $0.relation == .other }
    }
}

/// Where the text page's group preview draws the mode notice (J9). A notice
/// about the whole group (every connected member out of the page's mode, or
/// another device's run) sits on the whole preview; when only some members
/// are out of mode, only their own tiles carry the one-line tile notice and
/// the others keep scrolling under no notice.
public enum GroupPreviewNotice: Equatable, Sendable {
    case none
    case wholePreview
    case perTile

    /// `drawsOneTile`: the preview draws a single board's tile (a mirror
    /// group shows one board of it), so a per-tile notice could land on a
    /// tile that is not drawn; the notice then sits on the whole preview.
    public static func resolve(banner: ModeBanner, drawsOneTile: Bool = false) -> GroupPreviewNotice {
        guard banner.showsNotice else { return .none }
        if banner.tone == .lockedByOtherDevice || drawsOneTile { return .wholePreview }
        let connected = banner.lines.filter { $0.relation != .offline }
        return connected.allSatisfy { $0.relation == .other } ? .wholePreview : .perTile
    }

    /// Whether `boardID`'s tile carries its own notice: only a paused member
    /// while the notice is per tile (under the whole-preview notice the tiles
    /// say nothing more).
    public static func showsTileNotice(banner: ModeBanner, boardID: String, drawsOneTile: Bool = false) -> Bool {
        resolve(banner: banner, drawsOneTile: drawsOneTile) == .perTile && PreviewPause.isMemberPaused(banner: banner, boardID: boardID)
    }
}

/// Holds the last live value while paused, so a frozen preview keeps the
/// picture it had instead of blanking. Not paused: passes the value through
/// and remembers it. Paused with nothing remembered: the first live value, kept from then on.
public struct PausedHold<Value> {
    private var held: Value?

    public init() {}

    public mutating func resolve(live: Value, paused: Bool) -> Value {
        if paused {
            if held == nil { held = live }
            return held!
        }
        held = live
        return live
    }
}
