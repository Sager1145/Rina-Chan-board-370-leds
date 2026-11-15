import Foundation

/// The layout decisions of the notice drawn over a page's preview, and of the
/// page controls that would repeat it. Pure so they can be tested.
public enum NoticeLayoutRules {
    /// Below this measured preview height there is no room for more than one
    /// line (headline and button, the details one tap away).
    public static let compactPreviewHeight: Double = 240

    /// One line (headline, short button, details) instead of the stacked card.
    /// Always one line over the editable draft and in compact width.
    public static func usesCompactLayout(overDraft: Bool, isCompactWidth: Bool, previewHeight: Double) -> Bool {
        overDraft || isCompactWidth || previewHeight < compactPreviewHeight
    }

    /// What pressing the notice's button does, which decides its short title.
    public enum SwitchKind: Equatable {
        /// A board in another mode; one connected board with nothing
        /// protected needs no question, so the title names the result.
        case switchesMode(asks: Bool)
        /// Another device's run; always asks.
        case takesOver
        /// A stitch member; always asks.
        case leavesStitch
    }

    public static func switchKind(asks: Bool, leavesStitch: Bool, takesOver: Bool) -> SwitchKind {
        if takesOver { return .takesOver }
        if leavesStitch { return .leavesStitch }
        return .switchesMode(asks: asks)
    }

    /// The button's title: the page's full consequence sentence outside the
    /// compact line, the short title for the consequence inside it (the
    /// sentence lives in the details and the confirmation).
    public static func buttonTitle(full: String, short: String, compact: Bool) -> String {
        compact ? short : full
    }

    /// Whether a page's own full-width action (the one that carries the same
    /// switch title as the notice) is drawn. While the notice is on the
    /// preview and offers that action, the notice's button is the only one.
    public static func showsPageOwnSwitchAction(noticeOnPreview: Bool, switchPending: Bool) -> Bool {
        !(noticeOnPreview && switchPending)
    }

    /// The gap the last row keeps above the collapsed floating control-centre
    /// card, whose height the card itself defines (`ControlCenterCardStop`).
    public static let controlCenterCardGap: Double = 8

    /// The bottom inset a page's scroll content needs while the card floats
    /// over the tab; none when the card is not there.
    public static func bottomInset(cardIsFloating: Bool, cardHeight: Double) -> Double {
        cardIsFloating ? cardHeight + controlCenterCardGap : 0
    }
}
