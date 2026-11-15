import SwiftUI

/// Whether a board page shows its preview and its controls side by side.
///
/// On Mac, use the measured window width. On iPad, require regular width: a Split
/// View slide-over is a phone-shaped window and gets the phone's single
/// column. A landscape iPhone Max reports a regular width class too, which is
/// why the idiom is checked as well — the board and a full control panel do
/// not fit beside each other in 430 pt.
@MainActor enum BoardPageColumns {
    /// Never orientation: portrait and landscape iPad
    /// windows are both regular-width, so the two columns hold in every
    /// orientation and only a genuinely narrow window (Slide Over, a thin
    /// Split View pane) drops back to one.
    static func isSplit(_ horizontalSizeClass: UserInterfaceSizeClass?, windowWidth: CGFloat? = nil, duoWorkspace: Bool = false) -> Bool {
        #if targetEnvironment(macCatalyst)
        if let windowWidth {
            return MacWindowLayoutPolicy.sizeClass(forWidth: windowWidth) == .regular
        }
        #endif
        if duoWorkspace { return true }
        return UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
    }
}

/// Who shows the board's status row (name, mode, connection) in a window.
/// One owner per window: where the control centre is embedded beside or in
/// the page's controls it owns the row, and the page's state card keeps only
/// the notice about its own action. Where the control centre is a pop-up
/// (iPhone) the page shows it. Only `BoardSplitPage` sets this.
enum BoardStatusOwner: Equatable {
    case page, controlCenter
}

private struct BoardStatusOwnerKey: EnvironmentKey {
    static let defaultValue = BoardStatusOwner.page
}

private struct ControlCenterSharesPageListKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var boardStatusOwner: BoardStatusOwner {
        get { self[BoardStatusOwnerKey.self] }
        set { self[BoardStatusOwnerKey.self] = newValue }
    }

    /// True on the narrow Mac window's one list, where the embedded control
    /// centre sits below the page's own state card: the card (at the top) then
    /// shows the board's mode line and the control centre leaves its own out.
    /// Not derived from `boardStatusOwner`: in the two-column layout the
    /// control centre's own list carries the default owner.
    var controlCenterSharesPageList: Bool {
        get { self[ControlCenterSharesPageListKey.self] }
        set { self[ControlCenterSharesPageListKey.self] = newValue }
    }
}

/// The shared skeleton of every page that has a board preview: one `List` on
/// a phone or narrow Mac window, two columns on a wide iPad or Mac window.
///
/// A page hands over the board and its status line separately. On a phone
/// they become the list's first section (`Section { board } footer: { status }`),
/// exactly as the pages used to build it themselves. On iPad they are pinned
/// at the top of the preview column — the board never scrolls away — and only
/// the Control Center under it scrolls (§5–§11), so the board-global controls
/// are reachable from every page without the tab-bar accessory the phone
/// layout uses. Settings has no preview and therefore no such column — it
/// has its own adaptive layout (`SettingsView`).
///
/// The caller keeps its own list modifiers (`listSectionSpacing`,
/// `rinaScrollBackground`, `contentMargins`, `scrollDisabled`, alerts): all of
/// them propagate through this view to both lists, so a page reads the same as
/// it did when it built the `List` itself. What a page must *not* do any more
/// is apply `rinaTranslucentRows()` — this view applies it to both columns.
struct BoardSplitPage<Board: View, Status: View, Controls: View>: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.duoWorkspace) private var duoWorkspace
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(AppSettingsKey.showBoardPhoto) private var showBoardPhoto = true
    @ScaledMetric(relativeTo: .caption) private var previewFooterHeight = 34
    #if targetEnvironment(macCatalyst)
    @Environment(\.macWindowWidth) private var windowWidth
    #endif

    private let board: Board
    private let status: Status
    private let controls: Controls

    init(@ViewBuilder board: () -> Board,
         @ViewBuilder status: () -> Status,
         @ViewBuilder controls: () -> Controls) {
        self.board = board()
        self.status = status()
        self.controls = controls()
    }

    // Display handoff already has a system transition. Animating the
    // replacement List/two-pane tree also interpolates obsolete sizes.
    var body: some View {
        page.environment(\.boardNoticeOnPreview, true)
    }

    @ViewBuilder
    private var page: some View {
        if #available(iOS 27.1, *), duoWorkspace {
            #if targetEnvironment(macCatalyst)
            EmptyView()
            #else
            duoPage
            #endif
        } else if isSplit {
            HStack(spacing: Self.columnGap) {
                VStack(spacing: 0) {
                    pinnedPreview
                    List {
                        Group {
                            BoardControlCenterView(isEmbedded: true)
                        }
                        .rinaTranslucentRows()
                    }
                    .modifier(SharedControlCenterScroll())
                    .modifier(ScrollerGutter())
                }
                // Equal halves, measured against the page rather than laid
                // out by the stack, so rotating keeps them equal.
                .containerRelativeFrame(.horizontal, count: 2, span: 1, spacing: Self.columnGap)

                List {
                    Group {
                        controls
                    }
                    .rinaTranslucentRows()
                }
                .environment(\.boardStatusOwner, .controlCenter)
                .modifier(ScrollerGutter())
            }
        } else {
            singleColumn
        }
    }

    #if targetEnvironment(macCatalyst)
    private var singleColumn: some View {
        List {
            Group {
                Section {
                    board
                } footer: {
                    status
                }
                controls
                BoardControlCenterView(isEmbedded: true)
            }
            .rinaTranslucentRows()
        }
        .environment(\.controlCenterSharesPageList, true)
    }
    #else
    /// The phone page: the board takes about 30% of the screen, and the end
    /// of the list clears the floating Control Center card (the card's own
    /// inset stops at the tab's navigation stack).
    private var singleColumn: some View {
        GeometryReader { proxy in
            // Size plus the safe-area insets is the whole screen height, and
            // stays the same while the keyboard takes its share of both.
            let screen = proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
            List {
                Group {
                    Section {
                        board
                    } footer: {
                        status
                    }
                    controls
                }
                .rinaTranslucentRows()
            }
            .environment(\.boardPreviewMaximumHeight,
                         PhonePreviewHeight.cap(screenHeight: screen,
                                                footerHeight: previewFooterHeight * (dynamicTypeSize.isAccessibilitySize ? 2 : 1)))
            .modifier(ControlCenterCardClearance())
        }
    }
    #endif

    #if !targetEnvironment(macCatalyst)
    @available(iOS 27.1, *)
    private var duoPage: some View {
        GeometryReader { proxy in
            let division = proxy.reservedRegions(kind: .division, options: .includeInactive)
                .first(where: \.isActive)
                .flatMap { DuoWorkspaceFrames.validDivision($0.frame, in: proxy.size) }
            let frames = DuoWorkspaceFrames.resolve(size: proxy.size, division: division,
                                                     stackLowerPanels: dynamicTypeSize.isAccessibilitySize)
            DuoWorkspacePlacement(frames: frames, size: proxy.size,
                                  previewAspectRatio: LEDBoardPreview.wholeBoardAspectRatio(showBoardImage: showBoardPhoto),
                                  previewFooterHeight: previewFooterHeight) {
                pinnedPreview
                .environment(\.boardPreviewMaximumHeight,
                             frames.tabControls.minY > 0 ? max(44, frames.preview.height - 64) : 420)
                .frame(maxHeight: .infinity, alignment: .center)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("board.workspace.preview")

                List {
                    Group { BoardControlCenterView(isEmbedded: true) }
                        .rinaTranslucentRows()
                }
                .modifier(SharedControlCenterScroll())
                .contentMargins(.leading, 12, for: .scrollContent)
                .contentMargins(.trailing, 12 + (frames.controlCenter.maxX >= proxy.size.width
                                               ? proxy.safeAreaInsets.trailing : 0), for: .scrollContent)
                .accessibilityIdentifier("board.workspace.controlCenter")

                List {
                    Group { controls }.rinaTranslucentRows()
                }
                .environment(\.boardStatusOwner, .controlCenter)
                .contentMargins(.leading, 12, for: .scrollContent)
                .contentMargins(.trailing, 12 + proxy.safeAreaInsets.trailing, for: .scrollContent)
                .accessibilityIdentifier("board.workspace.tabControls")
            }
            // Rotation and display handoff resize the scene themselves.
            // Do not animate towards a second set of dimensions at the same
            // time; a fold-only reflow at a stable size can still animate.
            // Keep this inside .animation so it clears that animation too.
            .transaction(value: proxy.size) { $0.animation = nil }
            .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: division != nil)
        }
    }
    #endif

    /// Space between the two columns. A Mac window gives its lists a margin
    /// only at the window edges, so without this the left column's cards
    /// touch the right column's. iPad lists keep their own inset on both
    /// sides, which already separates the columns.
    private static var columnGap: CGFloat {
        #if targetEnvironment(macCatalyst)
        16
        #else
        0
        #endif
    }

    private var isSplit: Bool {
        #if targetEnvironment(macCatalyst)
        BoardPageColumns.isSplit(horizontalSizeClass, windowWidth: windowWidth)
        #else
        BoardPageColumns.isSplit(horizontalSizeClass, duoWorkspace: duoWorkspace)
        #endif
    }

    /// The board and its status line outside any list, laid out to match the
    /// list cells beside and below it: the board spans a cell's width (the
    /// inset-grouped margin), the status line sits where a section footer's
    /// text would.
    private var pinnedPreview: some View {
        VStack(alignment: .leading, spacing: 6) {
            board
            status
                .padding(.horizontal, 16)
        }
        .padding(.horizontal, duoWorkspace ? 12 : 20)
        .padding(.bottom, 4)
    }
}

/// The scroll offset of the Control Center under the preview, shared by every
/// tab in one window.
///
/// Each tab builds its own `BoardSplitPage`, so each has its own copy of the
/// panel's list. Without this, switching tabs lands on a copy scrolled
/// somewhere else and the left column visibly jumps; with it the panel reads
/// as one fixed column that the tabs only change the right side of.
@Observable
final class ControlCenterColumnScroll {
    /// Distance scrolled from the top of the content, insets excluded.
    var offset: CGFloat = 0
}

/// Keeps one copy of the Control Center list in step with the window's
/// `ControlCenterColumnScroll`: the copy on screen records the user's
/// scrolling, and a copy that comes on screen is moved to the stored offset
/// before its first frame.
///
/// Reaches the list's `UIScrollView` directly. SwiftUI's `ScrollPosition`
/// cannot do this on a `List`: it is applied before a newly shown tab's list
/// has laid out, and re-assigning the same offset later is not a change, so
/// the copy stays where it was. A no-op when no `ControlCenterColumnScroll` is
/// in the environment (unit-test hosts).
private struct SharedControlCenterScroll: ViewModifier {
    @Environment(ControlCenterColumnScroll.self) private var shared: ControlCenterColumnScroll?

    func body(content: Content) -> some View {
        if let shared {
            content.background(ScrollViewLink(shared: shared))
        } else {
            content
        }
    }
}

/// A zero-content view laid out exactly over the list, used to find the list's
/// scroll view and to learn when this tab's copy enters or leaves the window.
private struct ScrollViewLink: UIViewRepresentable {
    let shared: ControlCenterColumnScroll

    func makeUIView(context: Context) -> LinkView {
        let view = LinkView()
        view.isUserInteractionEnabled = false
        view.shared = shared
        return view
    }

    func updateUIView(_ view: LinkView, context: Context) {
        view.shared = shared
    }

    final class LinkView: UIView {
        var shared: ControlCenterColumnScroll?
        private weak var scrollView: UIScrollView?
        private var observation: NSKeyValueObservation?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            restore()
            // A tab shown for the first time has not laid its list out yet.
            DispatchQueue.main.async { [weak self] in self?.restore() }
        }

        private func restore() {
            guard window != nil, let shared, let scrollView = linkScrollView() else { return }
            let top = -scrollView.adjustedContentInset.top
            let bottom = scrollView.contentSize.height + scrollView.adjustedContentInset.bottom
                - scrollView.bounds.height
            let target = min(max(top, top + shared.offset), max(top, bottom))
            guard abs(scrollView.contentOffset.y - target) > 0.5 else { return }
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: target),
                                        animated: false)
        }

        private func linkScrollView() -> UIScrollView? {
            if let scrollView, scrollView.window != nil { return scrollView }
            guard let found = findScrollView() else { return nil }
            scrollView = found
            // Only the user's own scrolling is recorded. Offsets UIKit sets —
            // a restore clamped on a shorter page, a relayout — would
            // otherwise overwrite the position every other tab should show.
            observation = found.observe(\.contentOffset) { [weak self] scrollView, _ in
                MainActor.assumeIsolated {
                    guard let self, self.window != nil,
                          scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating
                    else { return }
                    self.shared?.offset = max(0, scrollView.contentOffset.y + scrollView.adjustedContentInset.top)
                }
            }
            return found
        }

        /// The scroll view that occupies the same frame as this background:
        /// the list's own. Searched outward from here, nearest first.
        private func findScrollView() -> UIScrollView? {
            let frame = convert(bounds, to: nil)
            var ancestor = superview
            while let container = ancestor {
                if let match = Self.scrollView(in: container, matching: frame, excluding: self) {
                    return match
                }
                ancestor = container.superview
            }
            return nil
        }

        private static func scrollView(in view: UIView, matching frame: CGRect,
                                       excluding link: UIView) -> UIScrollView? {
            for subview in view.subviews where subview !== link {
                if let scrollView = subview as? UIScrollView,
                   sameFrame(scrollView.convert(scrollView.bounds, to: nil), frame) {
                    return scrollView
                }
                if subview is UIScrollView { continue }
                if let match = scrollView(in: subview, matching: frame, excluding: link) {
                    return match
                }
            }
            return nil
        }

        /// Height is left out: a list's scroll view can run on under the
        /// home indicator while its SwiftUI frame stops at the safe area.
        private static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 1 && abs(a.minY - b.minY) < 1 && abs(a.width - b.width) < 1
        }
    }
}

/// The tallest the board picture may be on a phone: about 30% of the screen,
/// so the controls under it are in reach. The preview's caption (the status
/// line under the board) counts toward the 30%: `footerHeight` is what the
/// caption takes beyond the 34 pt one default-size line, so large text does
/// not push the whole preview past a third of the screen. Rounded to whole
/// points, and never below 80 pt.
enum PhonePreviewHeight {
    static let defaultFooterHeight: CGFloat = 34

    static func cap(screenHeight: CGFloat, footerHeight: CGFloat = defaultFooterHeight) -> CGFloat {
        let share = screenHeight * 0.30
        let extra = max(0, footerHeight - defaultFooterHeight)
        return max(80, (share - extra).rounded())
    }
}

/// The page has no navigation bar, so the list's default top margin only
/// pushed the board away from the status bar; but none at all leaves the
/// board and its stars touching it. A phone gets a small one.
struct BoardPageTopMargin: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        content.contentMargins(.top, horizontalSizeClass == .compact ? 8 : 0, for: .scrollContent)
    }
}

/// Reserves the Mac scroll bar's gutter at the trailing edge of a split
/// column. iPad lists keep their own inset: the overlay indicator already
/// sits inside it, and the Control Center cards must keep lining up with the
/// pinned preview. The margin is fixed, so column widths never change.
private struct ScrollerGutter: ViewModifier {
    func body(content: Content) -> some View {
        if let margin = SettingsColumnMetrics.splitColumnTrailingMargin(isMac: SettingsColumnMetrics.isMac) {
            content.contentMargins(.trailing, margin, for: .scrollContent)
        } else {
            content
        }
    }
}
