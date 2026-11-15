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

    /// The button's title: the page's full consequence sentence outside the
    /// compact line, a short verb inside it (the sentence lives in the
    /// details and the confirmation). `short` is nil for a button that is
    /// already short (take over), which keeps `full`.
    public static func buttonTitle(full: String, short: String?, compact: Bool) -> String {
        compact ? (short ?? full) : full
    }

    /// Whether a page's own full-width action (the one that carries the same
    /// switch title as the notice) is drawn. While the notice is on the
    /// preview and offers that action, the notice's button is the only one.
    public static func showsPageOwnSwitchAction(noticeOnPreview: Bool, switchPending: Bool) -> Bool {
        !(noticeOnPreview && switchPending)
    }

    /// Height of the collapsed floating control-centre card (handle row plus
    /// the accessory row) and the gap the last row keeps above it, so a page's
    /// final row rests clear of the card.
    public static let controlCenterCardRestingHeight: Double = 84
    public static let controlCenterCardGap: Double = 8

    /// The bottom inset a page's scroll content needs while the card floats
    /// over the tab; none when the card is not there.
    public static func bottomInset(cardIsFloating: Bool) -> Double {
        cardIsFloating ? controlCenterCardRestingHeight + controlCenterCardGap : 0
    }
}
