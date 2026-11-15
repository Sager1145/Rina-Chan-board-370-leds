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
    /// Whether the page's whole preview is paused: no animation, no live
    /// frames. The control page's draft is an editor, not an animation, so
    /// it keeps drawing what is edited.
    public static func isPaused(page: ContentPage, banner: ModeBanner) -> Bool {
        page != .control && banner.showsNotice
    }

    /// Whether one board's tile of a group preview is paused: only a board
    /// that is not in the page's mode (left the stitch, in another mode);
    /// the others keep scrolling.
    public static func isMemberPaused(banner: ModeBanner, boardID: String) -> Bool {
        banner.lines.contains { $0.id == boardID && $0.relation == .other }
    }
}

/// Holds the last live value while paused, so a frozen preview keeps the
/// picture it had instead of blanking. Not paused: passes the value through
/// and remembers it. Paused with nothing remembered: the live value.
public struct PausedHold<Value> {
    private var held: Value?

    public init() {}

    public mutating func resolve(live: Value, paused: Bool) -> Value {
        if paused { return held ?? live }
        held = live
        return live
    }
}
