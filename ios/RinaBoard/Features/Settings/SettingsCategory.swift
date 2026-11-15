import SwiftUI

/// The top-level groups of the Settings tab. The raw value is the route: it
/// never changes with the language, so a restored or launch-argument route
/// means the same page in every locale.
enum SettingsCategory: String, CaseIterable, Codable, Hashable, Identifiable {
    /// iOS 17–25 single column only — see `ControlCenterPlacement.settingsLink`.
    case controlCenter
    case connection
    case groups
    case board
    case network
    case debug
    case application
    case about
    case log

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .controlCenter: "面板控制中心"
        case .connection: "连接"
        case .groups: "多板组"
        case .board: "璃奈板信息"
        case .network: "连接方式与网络"
        case .debug: "调试工具"
        case .application: "通用"
        case .about: "关于"
        case .log: "日志"
        }
    }

    var systemImage: String {
        switch self {
        case .controlCenter: "slider.horizontal.below.rectangle"
        case .connection: "antenna.radiowaves.left.and.right"
        case .groups: "rectangle.split.3x1"
        case .board: "rectangle.grid.3x2"
        case .network: "wifi"
        case .debug: "ladybug"
        case .application: "gearshape"
        case .about: "info.circle"
        case .log: "list.bullet.rectangle"
        }
    }

    /// Which group of the category list the category is listed under.
    var section: SettingsCategorySection {
        switch self {
        case .controlCenter: .controlCenter
        case .connection, .groups: .boards
        case .board, .network, .debug: .thisBoard
        case .application, .about: .app
        case .log: .diagnostics
        }
    }

    /// A route saved before a page was folded into another still decodes, to
    /// the page that took it over.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let route = SettingsRoute(rawValue: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Unknown Settings route \(raw)"))
        }
        self = route.category
    }
}

/// Where Settings opens: a page, and whether the add-board sheet is up over
/// it. Adding a board used to be a page of its own (`addBoard`); it is now
/// an action of 连接, so its old route and launch argument open 连接 with
/// the sheet presented.
struct SettingsRoute: Equatable {
    var category: SettingsCategory
    var addsBoard = false

    init(category: SettingsCategory, addsBoard: Bool = false) {
        self.category = category
        self.addsBoard = addsBoard
    }

    /// A category's raw value, current or retired.
    init?(rawValue: String) {
        if rawValue == "addBoard" {
            self.init(category: .connection, addsBoard: true)
        } else if let category = SettingsCategory(rawValue: rawValue) {
            self.init(category: category)
        } else {
            return nil
        }
    }

    /// `-initialTab debug` / `-initialTab connect` / `-initialTab add-board`,
    /// the automated-simulator-run affordance `AppTab(launchArgument:)` maps
    /// onto the Settings tab. The arguments are older than the pages' current
    /// names and places in the list, and keep meaning the same things.
    init?(launchArgument raw: String?) {
        switch raw {
        case "debug": self.init(category: .debug)
        case "connect": self.init(category: .connection)
        case "add-board": self.init(category: .connection, addsBoard: true)
        default: return nil
        }
    }
}

/// The groups of the category list, in order. Everything under `.thisBoard`
/// acts on one board, the Settings config board (`SettingsBoardStore`); the
/// other groups are not tied to a board: the log under `.diagnostics` covers
/// every board and the app.
enum SettingsCategorySection: CaseIterable, Hashable {
    case controlCenter
    case boards
    case thisBoard
    case app
    case diagnostics

    var title: LocalizedStringKey? {
        switch self {
        case .controlCenter: nil
        case .boards: "璃奈板"
        case .thisBoard: "此璃奈板"
        // Its own catalog entry: "应用" is the debug log's source tag.
        case .app: "settingsSection.app"
        case .diagnostics: "诊断"
        }
    }
}

/// How the Settings tab lays out its categories and the selected page.
enum SettingsLayoutMode: Equatable {
    /// One column: the category list, pushing each page on a stack.
    case compact
    /// Two columns: the category list beside the selected page.
    case split
}

/// Picks the Settings layout from the width Settings actually has, never from
/// the device model or orientation, so an iPad window being resized, a folding
/// phone switching screens and a Mac window being dragged all go through the
/// same rule.
///
/// The two thresholds form a hysteresis band: a window dragged back and forth
/// across one edge does not flip between the layouts on every point. The band
/// deliberately contains no common full-screen width (744 iPad mini portrait,
/// 768, 810, 820, 834 …): inside it the layout depends on the previous one,
/// and a device that rests there would come back from a rotation in a
/// different layout than it started in.
enum SettingsLayoutPolicy {
    /// Widths for text at or below the default large size.
    static let enterSplitWidth: CGFloat = 800
    static let leaveSplitWidth: CGFloat = 770
    /// Accessibility text sizes need a wider page before half of it leaves the
    /// detail enough room to read.
    static let accessibilityEnterSplitWidth: CGFloat = 1024
    static let accessibilityLeaveSplitWidth: CGFloat = 960

    static func resolve(width: CGFloat,
                        horizontalSizeClass: UserInterfaceSizeClass?,
                        dynamicTypeSize: DynamicTypeSize,
                        previous: SettingsLayoutMode?,
                        duoWorkspace: Bool = false) -> SettingsLayoutMode {
        if duoWorkspace, width > 0, !dynamicTypeSize.isAccessibilitySize { return .split }
        // The other tabs' pages are one column in a compact width class
        // (`BoardPageColumns`); two columns here would not match them.
        guard horizontalSizeClass == .regular, width > 0 else { return .compact }
        let large = dynamicTypeSize.isAccessibilitySize
        let enter = large ? accessibilityEnterSplitWidth : enterSplitWidth
        let leave = large ? accessibilityLeaveSplitWidth : leaveSplitWidth
        switch previous {
        case .split: return width < leave ? .compact : .split
        case .compact, nil: return width >= enter ? .split : .compact
        }
    }
}

/// How many equal columns Settings shows beside each other, as a pure
/// function of the width and of whether a sub-sub page is open.
///
/// Two equal columns (categories | page) fill the window. A third column
/// exists only while a sub-sub page is open (today: the group editor) and the
/// width gives each of three columns its usable minimum; narrower, the sub-sub
/// page pushes inside the second column. Switching category never changes a
/// width, and no column ever shows the page another one shows.
struct SettingsColumnLayout: Equatable {
    /// The narrowest a column may be and still read as a settings page.
    static let minimumColumnWidth: CGFloat = 360
    /// Accessibility text sizes need wider columns before names stop wrapping.
    static let accessibilityMinimumColumnWidth: CGFloat = 480

    let count: Int

    static func minimumColumnWidth(dynamicTypeSize: DynamicTypeSize) -> CGFloat {
        dynamicTypeSize.isAccessibilitySize ? accessibilityMinimumColumnWidth : minimumColumnWidth
    }

    /// Whether the window is wide enough to give a sub-sub page a column of
    /// its own. It decides where the sub-sub page lives, never whether one is open.
    static func fitsThreeColumns(width: CGFloat, dynamicTypeSize: DynamicTypeSize = .large,
                                 isDuo: Bool = false) -> Bool {
        !isDuo && width >= minimumColumnWidth(dynamicTypeSize: dynamicTypeSize) * 3
    }

    static func resolve(width: CGFloat, dynamicTypeSize: DynamicTypeSize = .large,
                        isDuo: Bool = false, subSubOpen: Bool = false) -> SettingsColumnLayout {
        SettingsColumnLayout(count: subSubOpen
            && fitsThreeColumns(width: width, dynamicTypeSize: dynamicTypeSize, isDuo: isDuo) ? 3 : 2)
    }

    func widths(total: CGFloat) -> [CGFloat] { EqualColumns.widths(total: total, count: count, gap: 0) }
}

/// Stable Settings siblings, with active folds excluded from both panes.
///
/// The subviews are the category list, the page and the sub-sub page. The third
/// is always a child so it can grow in and out smoothly: `thirdReveal` (0...1,
/// animatable) is its share of a third. At 0 the first two split the width
/// equally; at 1 all three do; between, the first two stay equal. A fold wins
/// and always gives two panes.
struct SettingsColumnPlacement: Layout {
    let size: CGSize
    let division: CGRect?
    var thirdReveal: CGFloat = 0

    var animatableData: CGFloat {
        get { thirdReveal }
        set { thirdReveal = newValue }
    }

    var panes: [CGRect] {
        if division.flatMap({ DuoWorkspaceFrames.validDivision($0, in: size) }) == nil {
            let reveal = min(max(thirdReveal, 0), 1)
            let third = size.width * reveal / 3
            let first = (size.width - third) / 2
            var frames = [CGRect(x: 0, y: 0, width: first, height: size.height),
                          CGRect(x: first, y: 0, width: first, height: size.height)]
            if reveal > 0 {
                frames.append(CGRect(x: first * 2, y: 0, width: third, height: size.height))
            }
            return frames
        }
        let frames = DuoWorkspaceFrames.resolve(size: size, division: division, stackLowerPanels: false)
        if frames.tabControls.minY > 0 {
            return [frames.preview,
                    CGRect(x: 0, y: frames.tabControls.minY, width: size.width,
                           height: frames.tabControls.height)]
        }
        return [CGRect(x: frames.preview.minX, y: 0, width: frames.preview.width, height: size.height),
                frames.tabControls]
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { size }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = panes
        for (index, subview) in subviews.enumerated() {
            let frame = index < frames.count ? frames[index]
                : CGRect(x: size.width, y: 0, width: 0, height: size.height)
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

/// How the two Settings columns are laid out, as pure functions of the window
/// (never of the selected category, the link state or loaded data), so that
/// nothing the page does can move a column.
enum SettingsColumnMetrics {
    /// A Mac window crosses into two columns at this width and falls back to
    /// one only below `macLeaveSplitWidth`; the band keeps a drag across the
    /// edge from swapping the layout on every point. This band belongs to
    /// Settings alone: the pages' two-column split (`BoardSplitPage`) uses
    /// `MacWindowLayoutPolicy`'s single threshold.
    static let macEnterSplitWidth: CGFloat = 1024
    static let macLeaveSplitWidth: CGFloat = 1004
    static let macMinimumMargin: CGFloat = 20
    static let phoneMargin: CGFloat = 12
    /// Trailing space a scrolling Mac column keeps free for its vertical
    /// scroll bar: wider than the legacy always-visible scroller (about 15 pt).
    static let scrollerGutter: CGFloat = 20

    /// Opening a board from the 连接 list pushes in one column and swaps the
    /// detail page without motion beside the list.
    static func animatesBoardOpen(layoutIsSplit: Bool) -> Bool { !layoutIsSplit }

    static var isMac: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }

    static func macSizeClass(forWidth width: CGFloat,
                             previous: UserInterfaceSizeClass?) -> UserInterfaceSizeClass {
        previous == .regular
            ? (width >= macLeaveSplitWidth ? .regular : .compact)
            : (width >= macEnterSplitWidth ? .regular : .compact)
    }

    /// Trailing content margin of a split column's list on another page
    /// (`BoardSplitPage`): the scroller gutter on a Mac, nil on iPad.
    static func splitColumnTrailingMargin(isMac: Bool) -> CGFloat? {
        isMac ? scrollerGutter : nil
    }

    /// The one horizontal inset of every Settings column, on both sides: the
    /// list and each page fill their column equally, whatever its width, and
    /// it clears the Mac scroll bar.
    static func columnMargin(isMac: Bool) -> CGFloat { isMac ? macMinimumMargin : phoneMargin }

    /// The detail column's own navigation bar is only a blank band beside the
    /// category list. A Mac hides it for every page, so the first section
    /// never moves between pages; elsewhere the groups page keeps its toolbar.
    static func hidesDetailBar(category: SettingsCategory, isDuo: Bool, isMac: Bool) -> Bool {
        isMac || category != .groups || isDuo
    }
}

private struct SettingsDetailMarginKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }

extension EnvironmentValues {
    /// The horizontal margin the detail column gives its scroll content, for
    /// controls in a safe-area inset (the scroll margins do not reach them).
    var settingsDetailMargin: CGFloat? {
        get { self[SettingsDetailMarginKey.self] }
        set { self[SettingsDetailMarginKey.self] = newValue }
    }
}

/// Horizontal padding for a control above a page's list: the page's margin
/// when Settings sets one, else the system's.
struct SettingsInsetPadding: ViewModifier {
    @Environment(\.settingsDetailMargin) private var margin
    func body(content: Content) -> some View {
        if let margin { content.padding(.horizontal, margin) } else { content.padding(.horizontal) }
    }
}
