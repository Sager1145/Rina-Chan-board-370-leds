import Foundation

/// The layout decisions of the notice drawn over a page's preview, and of the
/// page controls that would repeat it. Pure so they can be tested.
public enum NoticeLayoutRules {
    /// The notice over a preview is a strip at its top edge on every
    /// platform, never taller than this share of the preview.
    public static let maxStripFraction: Double = 0.25
    /// The strip with one line (headline, button, details) and with the
    /// short reason under the headline, padding included.
    public static let oneLineStripHeight: Double = 46
    public static let twoLineStripHeight: Double = 60
    /// The minimal strip for a preview too short for a quarter to hold one
    /// line: headline and a mini button on one row with next to no padding.
    /// It is the only case taller than a quarter; the group preview's lift
    /// margin above the tiles absorbs most of it.
    public static let minimalStripHeight: Double = 26

    public enum StripLayout: Equatable, Sendable {
        case twoLine, oneLine, minimal
    }

    /// The strip's form: the reason line only while two lines still fit in a
    /// quarter of the preview, one line while one does, else the minimal row.
    public static func stripLayout(previewHeight: Double) -> StripLayout {
        let quarter = previewHeight * maxStripFraction
        if quarter >= twoLineStripHeight { return .twoLine }
        if quarter >= oneLineStripHeight { return .oneLine }
        return .minimal
    }

    /// The tallest the strip may be over a preview of this height.
    public static func maxStripHeight(previewHeight: Double) -> Double {
        stripLayout(previewHeight: previewHeight) == .minimal ? minimalStripHeight : previewHeight * maxStripFraction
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

    // MARK: What the notice says about its action

    /// The second line of the strip, and the body of the details: what the
    /// page's action would do, or why it cannot run now. A disabled action is
    /// never described as available.
    public enum ActionLine: Equatable, Sendable {
        /// The action is available: say what it would do.
        case consequence
        /// The action is off; this is why (the page's own reason).
        case reason(String)
        /// The action is off and the page gave no reason of its own.
        case unavailable
        /// The boards' modes have not been read yet.
        case reading
    }

    /// - Parameters:
    ///   - hasAction: the notice offers the page's action at all.
    ///   - isEnabled: the page says the action can run now.
    ///   - isReading: a board in scope has not said what it is doing yet,
    ///     which also disables the button.
    ///   - disabledReason: the page's words for why it cannot run.
    public static func actionLine(hasAction: Bool, isEnabled: Bool, isReading: Bool,
                                  disabledReason: String?) -> ActionLine {
        guard hasAction else { return .consequence }
        if !isEnabled {
            if let disabledReason, !disabledReason.isEmpty { return .reason(disabledReason) }
            return isReading ? .reading : .unavailable
        }
        return isReading ? .reading : .consequence
    }

    /// Whether the action's button can be pressed: the inverse of every case
    /// of `actionLine` that is not `.consequence`.
    public static func actionIsAvailable(hasAction: Bool, isEnabled: Bool, isReading: Bool) -> Bool {
        hasAction && isEnabled && !isReading
    }

    /// The details popover's title: the notice's own headline, without the
    /// trailing ellipsis of a truncated or "asks first" phrase ("…", "...").
    public static func detailsTitle(headline: String) -> String {
        var title = headline.trimmingCharacters(in: .whitespacesAndNewlines)
        while title.hasSuffix("…") || title.hasSuffix("...") {
            title = String(title.dropLast(title.hasSuffix("…") ? 1 : 3))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return title
    }

    // MARK: The board's picture while it stitches text

    /// What a short caption inside the On Board picture says when the board
    /// has no frame to draw.
    public enum OnBoardCaption: Equatable, Sendable {
        case none
        /// The board shows scrolling text from the Text page as part of a stitch.
        case stitchedText
    }

    /// The caption of the On Board picture: only for a board that stitches
    /// text, and only while the picture's own placeholder text (which already
    /// says what the board does) is not drawn.
    public static func onBoardCaption(mode: OutputArbitration.BoardMode, placeholderTextShown: Bool) -> OnBoardCaption {
        guard !placeholderTextShown, case .stitched = mode else { return .none }
        return .stitchedText
    }
}
