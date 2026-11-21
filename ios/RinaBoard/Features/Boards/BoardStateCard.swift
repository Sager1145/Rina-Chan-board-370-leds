import SwiftUI
import RinaCore

extension PageScope {
    /// Whether `member`'s tile of the text page's group preview is paused:
    /// only a member not in the page's mode (`PreviewPause.isMemberPaused`),
    /// from the same banner as the notice. The others keep scrolling.
    func pausesGroupMember(_ member: BoardGroup.Member) -> Bool {
        PreviewPause.isMemberPaused(banner: banner(for: .text), boardID: member.physicalBoardID)
    }

    /// Whether `member`'s tile carries its own one-line notice: only while
    /// some members, not all, are out of the page's mode (`GroupPreviewNotice`).
    func showsGroupTileNotice(_ member: BoardGroup.Member) -> Bool {
        GroupPreviewNotice.showsTileNotice(banner: banner(for: .text), boardID: member.physicalBoardID,
                                           drawsOneTile: groupPreviewDrawsOneTile)
    }

    /// Whether the text page's group preview carries the whole-preview notice:
    /// only for what concerns the whole group (every member out of mode, or
    /// another device's run).
    var showsGroupPreviewNotice: Bool {
        GroupPreviewNotice.resolve(banner: banner(for: .text), drawsOneTile: groupPreviewDrawsOneTile) == .wholePreview
    }

    /// A mirror or single target draws one tile, not every member.
    private var groupPreviewDrawsOneTile: Bool { previewKind(for: .text) != .sideBySide }
}

extension PageScope {
    /// The title of the page's main button while it would take a board in
    /// scope out of another mode; nil while it acts on the page's own mode.
    /// With one connected board the button is its own confirmation, so it
    /// carries no ellipsis, except for a stitch member or another device's run,
    /// which always ask. It names the consequence: leaving a stitch, or
    /// taking over another device's run.
    func switchTitle(for page: ContentPage) -> String? {
        guard let kind = switchKind(for: page) else { return nil }
        return ModeSwitchText.switchTitle(page, asks: kind.asks, leavesStitch: kind.leavesStitch,
                                          takesOver: kind.takesOver, count: kind.count)
    }

    /// The short title of the same button, for the compact notice.
    func shortSwitchTitle(for page: ContentPage) -> String? {
        guard let kind = switchKind(for: page) else { return nil }
        return ModeSwitchText.shortSwitchTitle(
            page, kind: NoticeLayoutRules.switchKind(asks: kind.asks, leavesStitch: kind.leavesStitch,
                                                     takesOver: kind.takesOver))
    }

    private func switchKind(for page: ContentPage) -> (asks: Bool, leavesStitch: Bool, takesOver: Bool, count: Int)? {
        let banner = banner(for: page)
        // Another device's run and a stitch member are protected: the page's
        // own button then takes over / leaves, with a question (B4, A5), also
        // on the text page where they count as the page's own mode.
        let takesOver = banner.takesOver || banner.lines.contains { $0.activity == .otherDeviceTimeline }
        let leavesStitch = banner.leavesStitch || (page == .text && holdsPartOfAStitch)
        guard !banner.switching.isEmpty || takesOver || leavesStitch else { return nil }
        // The boards that leave are the stitch members in scope, not the ones
        // another mode would switch.
        let stitched = boards.filter { if case .stitched = $0.mode { true } else { false } }.count
        return (connectedBoardCount > 1 || takesOver || leavesStitch, leavesStitch, takesOver,
                max(1, leavesStitch ? stitched : banner.switching.count))
    }
}

extension PageScope {
    /// What the page's banner says and offers now (A8).
    func presentation(for page: ContentPage, hasAction: Bool) -> ModeBannerPresentation {
        ModeBannerPresentation.make(banner: banner(for: page), page: page, hasAction: hasAction,
                                    switchTitle: switchTitle(for: page))
    }
}

private struct BoardNoticeOnPreviewKey: EnvironmentKey {
    static let defaultValue = false
}

private struct PreviewIsPausedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while the notice is drawn over the preview this view is in
    /// (`PreviewPause`): board rows hold their last frame and the on-board
    /// preview reads no live frames. Set by `BoardPagePreview`.
    var previewIsPaused: Bool {
        get { self[PreviewIsPausedKey.self] }
        set { self[PreviewIsPausedKey.self] = newValue }
    }

    /// True under `BoardSplitPage`: the page's preview draws the notice about
    /// a board in another mode as an overlay (`BoardNoticeOverlay`), so
    /// `BoardStateCard` leaves it out of the page's controls. Without a
    /// preview to draw it on (the face library) the card keeps it.
    var boardNoticeOnPreview: Bool {
        get { self[BoardNoticeOnPreviewKey.self] }
        set { self[BoardNoticeOnPreviewKey.self] = newValue }
    }
}

/// The banner every page shows at the top of its controls (A1): what the
/// boards the page looks at are doing, always. Neutral when that is what
/// the page shows; orange with the page's own action under its explicit
/// consequence title when a board is in another mode; orange "混合" with a
/// line per board when the boards differ; blue with a lock while another
/// device drives; grey while nothing is connected. Looking at it sends
/// nothing; only its button does, after the confirmation.
///
/// A section of the page's controls, placed first. `action` is nil on a
/// page without a main button (the face library): its banner is then only
/// the warning, since tapping a face is the action.
struct BoardStateCard: View {
    let page: ContentPage
    /// Whether the page's main action can run now (something to send, not
    /// already sending).
    var isEnabled = true
    /// Why the action is off, shown under the banner: a draft with nothing
    /// on it is never sent (A6).
    var disabledReason: String?
    /// The page's main action, the same one its main button runs.
    var action: (() -> Void)?

    @Environment(PageScope.self) private var scope: PageScope?
    @Environment(\.boardStatusOwner) private var statusOwner
    @Environment(BoardSelectionStore.self) private var groupSelection
    @Environment(BoardGroupPlayback.self) private var groupPlayback
    @Environment(\.controlCenterSharesPageList) private var sharesPageList
    @Environment(\.boardNoticeOnPreview) private var noticeOnPreview
    @Environment(\.windowErrorOnPreview) private var errorOnPreview
    private var windowError = WindowError()

    var body: some View {
        if let scope {
            let banner = scope.banner(for: page)
            // The window's error takes the preview's strip (`WindowErrorOverlay`),
            // so the notice and its button come back here meanwhile.
            let errorHasTheStrip = errorOnPreview && windowError.message != nil
            // Drawn on the preview instead (`BoardNoticeOverlay`).
            let noticeIsOnPreview = noticeOnPreview && banner.showsNotice && !errorHasTheStrip
            // One line per board when the boards differ (mixed, or one is away
            // or in a stitch) is the banner's own content, so the name-and-mode
            // row would say the same again (A3).
            // Beside the control centre its own rows list each board, so the
            // page's notice does not repeat them.
            // On the narrow Mac's one list the control centre below owns the
            // boards' lines, their actions and the offline state, so the page's
            // card keeps the mode and the notice only.
            let listsBoards = banner.listsEachBoard && statusOwner == .page && !sharesPageList
            // Beside the control centre the page keeps only the notice that
            // is about its own action; the boards' modes (neutral, mixed
            // inside the page's group, away, reading) are the control
            // centre's, so each is shown once per window.
            let ownsOnlyTheNotice = statusOwner == .controlCenter
            // J13: beside the control centre the page still says what a group
            // can do here (its note and warning); the label is the centre's.
            let groupMode = GroupRunModeLine.mode(selection: groupSelection, playback: groupPlayback, page: page)
            let groupExplains = groupMode?.note != nil || groupMode?.warning != nil
            if ownsOnlyTheNotice, !banner.showsNotice || noticeIsOnPreview, !groupExplains {
                EmptyView()
            } else {
            Section {
                // The control centre beside the page owns the board's name
                // and mode row; the page keeps what is about its own action.
                if statusOwner == .page, !listsBoards {
                    BoardModeLine(page: page)
                }
                // J13: how the targeted group runs on this page.
                GroupRunModeLine(page: page, showsLabel: statusOwner == .page)
                // The notice itself is on the preview; the boards' own lines
                // and their join / rejoin actions stay reachable here.
                if noticeIsOnPreview, listsBoards {
                    BoardModeBannerLines(lines: banner.lines) { JoinStitchButton(boardID: $0) }
                }
                // The narrow Mac's list keeps only the mode line for what is not a notice.
                // An offline board is stated here too: the control centre's
                // connection row is at the bottom of that list.
                // A neutral banner only says what the mode line above it says.
                let modeLineStatesIt = banner.tone == .neutral && statusOwner == .page && !listsBoards
                    && scope.modeStatus(for: page).summary != .empty
                if !modeLineStatesIt, !noticeIsOnPreview, !(ownsOnlyTheNotice && !banner.showsNotice),
                   !(sharesPageList && !banner.showsNotice && banner.tone != .notConnected) {
                    BoardModeBanner(page: page, banner: banner, scope: scope, listsBoards: listsBoards,
                                    isEnabled: isEnabled, disabledReason: disabledReason, action: action)
                }
            }
            }
        }
    }
}

/// The boards' lines, drawn one way on every page: packed in one row, no
/// separators between them. In the notice's own row and in the page's list
/// alike (a page that drew them as rows of their own looked different).
struct BoardModeBannerLines<Trailing: View>: View {
    let lines: [ModeBanner.Line]
    /// False inside a row that already pads its content.
    var padsRow = true
    private let trailing: (String) -> Trailing

    init(lines: [ModeBanner.Line], padsRow: Bool = true, @ViewBuilder trailing: @escaping (String) -> Trailing) {
        self.lines = lines
        self.padsRow = padsRow
        self.trailing = trailing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(lines) { line in
                BoardModeBannerLine(line: line) { trailing(line.id) }
            }
        }
        .padding(.vertical, padsRow ? 4 : 0)
    }
}

/// One board of the banner: name, what it is doing, and room for the
/// board's own action ("加入拼接", "重新加入", "上传中 %") on the right.
struct BoardModeBannerLine<Trailing: View>: View {
    let line: ModeBanner.Line
    @ViewBuilder var trailing: Trailing

    var body: some View {
        // The board's action stays its own accessibility element beside the
        // combined description, so VoiceOver and UI tests can reach it.
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: line.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        // The group a board belongs to is at the end: keep it.
                        .truncationMode(.middle)
                    Text(verbatim: ModeSwitchText.sentence(line.activity))
                        .font(.caption)
                        .foregroundStyle(line.relation == .other ? .orange : .secondary)
                }
                Spacer(minLength: 8)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("board.bannerLine")
            .statusProbe("boardLine")
            trailing
        }
    }
}

private struct BoardModeBanner: View {
    let page: ContentPage
    let banner: ModeBanner
    let scope: PageScope
    let listsBoards: Bool
    let isEnabled: Bool
    let disabledReason: String?
    let action: (() -> Void)?

    @Environment(\.boardControlCenterLauncher) private var launcher
    @Environment(\.boardConnectEntry) private var connectEntry
    @Environment(\.boardStatusOwner) private var statusOwner
    @Environment(\.controlCenterSharesPageList) private var sharesPageList

    /// The board's own action on its line. Beside the control centre its row
    /// owns it, so it is shown once per window.
    @ViewBuilder
    private func joinButton(_ boardID: String) -> some View {
        if statusOwner == .page, !sharesPageList { JoinStitchButton(boardID: boardID) }
    }

    private var isWarning: Bool { presentation.isWarning }

    /// A notice about boards that are all in one other mode, in a window where
    /// the page owns the status: the mode line or the board lines above it
    /// already name that mode.
    private var repeatsStatusAbove: Bool {
        (banner.tone == .switchNeeded && statusOwner == .page) || (banner.tone == .lockedByOtherDevice && listsBoards && !banner.lines.isEmpty)
    }

    private var tint: Color? {
        switch banner.tone {
        case .switchNeeded, .mixed: return .orange
        case .lockedByOtherDevice: return .blue
        case .notConnected: return .gray
        case .neutral, .reading: return nil
        }
    }

    private var icon: String {
        switch banner.tone {
        case .neutral: return "checkmark.circle"
        case .switchNeeded, .mixed: return "exclamationmark.triangle.fill"
        case .lockedByOtherDevice: return "lock.fill"
        case .notConnected: return "circle.slash"
        case .reading: return "ellipsis.circle"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isWarning {
                warning.accessibilityElement(children: .contain)
                    .accessibilityIdentifier("board.stateCard")
                    .statusProbe("notice")
            } else {
                // With the boards listed, each line is the one statement of
                // its board: a headline over them would say it again.
                if !(listsBoards && !banner.lines.isEmpty) { headline }
                if listsBoards {
                    BoardModeBannerLines(lines: banner.lines, padsRow: false) { joinButton($0) }
                }
                if presentation.showsConnect, let open = launcher.map({ launcher in BoardConnectEntry { launcher.open() } }) ?? connectEntry {
                    Button("连接面板") { open.open() }
                        .font(.footnote)
                        .accessibilityIdentifier("board.banner.connect")
                        .statusProbe("connectEntry")
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("board.banner")
        .accessibilityValue(Text(verbatim: banner.tone.rawValue))
        .statusProbe("banner")
        .listRowBackground(tint.map { $0.opacity(isWarning ? 0.14 : 0.08) })
    }

    private var headline: some View {
        Label {
            Text(verbatim: headlineText)
                .font(isWarning ? .headline : .subheadline)
        } icon: {
            Image(systemName: icon)
        }
        .foregroundStyle(tint ?? .secondary)
        .statusProbe("headline")
    }

    private var presentation: ModeBannerPresentation {
        scope.presentation(for: page, hasAction: action != nil)
    }

    private var headlineText: String { presentation.headline }

    private var consequence: String { presentation.consequence }

    @ViewBuilder
    private var warning: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The boards are one mode other than the page's: the line(s)
            // above the notice already say which, so a headline would too.
            if !repeatsStatusAbove { headline }
            if listsBoards {
                BoardModeBannerLines(lines: banner.lines, padsRow: false) { joinButton($0) }
            }
            if repeatsStatusAbove {
                Label { Text(verbatim: consequence) } icon: { Image(systemName: icon) }
                    .font(.subheadline)
                    .foregroundStyle(tint ?? .secondary)
            } else {
                Text(verbatim: consequence)
                    .font(.subheadline)
            }
            BoardNoticeButtons(page: page, banner: banner, scope: scope, isEnabled: isEnabled, action: action)
            if action != nil, presentation.switchTitle != nil {
                if let reason = NoticeActionText.text(for: NoticeLayoutRules.actionLine(
                    hasAction: true, isEnabled: isEnabled, isReading: scope.isReading(for: page),
                    disabledReason: disabledReason)) {
                    Text(verbatim: reason)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("board.stateCard.reason")
                }
                BoardNoticeGoToLink(banner: banner)
            }
        }
    }
}

/// The words for a notice action that cannot run now (`NoticeLayoutRules.ActionLine`);
/// nil while it can, when the notice says what it would do instead.
enum NoticeActionText {
    static func text(for line: NoticeLayoutRules.ActionLine) -> String? {
        switch line {
        case .consequence: return nil
        case .reason(let reason): return reason
        case .unavailable: return String(localized: "现在不能在本页操作")
        case .reading: return String(localized: "正在读取面板状态…")
        }
    }

    /// Why `page`'s action is off, in the page's words.
    static func text(for block: PageActionBlock?, page: ContentPage) -> String? {
        guard let block else { return nil }
        switch block {
        case .running: return page == .lipSync ? String(localized: "正在同步") : String(localized: "正在播放")
        case .noSong: return String(localized: "请先选择一首歌曲")
        case .noAudio: return String(localized: "这首歌还没有音频文件")
        case .noScript: return String(localized: "这首歌还没有演出脚本")
        case .noVideo: return String(localized: "请先选择一个视频")
        case .loadingVideo: return String(localized: "正在载入视频…")
        case .notConnected: return String(localized: "请先连接面板")
        case .starting: return String(localized: "正在启动口型同步…")
        case .calibrating: return String(localized: "正在校准，请先完成校准")
        case .noFaceLibrary: return String(localized: "表情库还没有载入")
        }
    }
}

/// The notice's own buttons: taking over another device's run on the text
/// page, and the page's main action under its consequence title. Shared by the
/// in-list card and the preview overlay, so both ask the same confirmation.
struct BoardNoticeButtons: View {
    let page: ContentPage
    let banner: ModeBanner
    let scope: PageScope
    let isEnabled: Bool
    let action: (() -> Void)?
    /// The one-line notice on a preview: the button shows a short verb and
    /// stays on one line, at most a pill tall; the full sentence is in the
    /// details and the confirmation.
    var compact = false

    @Environment(ConfirmationPresenter.self) private var confirmations: ConfirmationPresenter?
    @Environment(TextViewModel.self) private var textModel: TextViewModel?
    @Environment(BoardSessionStore.self) private var sessions: BoardSessionStore?

    private var presentation: ModeBannerPresentation {
        scope.presentation(for: page, hasAction: action != nil)
    }

    var body: some View {
        // On the text page another device's timeline counts as the page's own
        // mode, so no switch button exists; taking it over is its own
        // question, asked through the same confirmation.
        if presentation.showsTakeOver, let textModel, let sessions {
            Button("接管…") {
                // The board viewed when the button was pressed: a switch to
                // another board while the confirmation waits cannot move it.
                let viewedConnection = sessions.active.connection
                let ids = banner.lines.filter { $0.activity == .otherDeviceTimeline }.map(\.id)
                confirmations.requestTakeOver(boards: ids) {
                    // Every listed board is claimed; the viewed one last, so the
                    // page's controls end up on it.
                    for id in ids {
                        if let connection = scope.connection(of: id), connection !== viewedConnection {
                            textModel.takeOverControl(connection: connection)
                        }
                    }
                    textModel.takeOverControl(connection: viewedConnection)
                }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("board.stateCard.takeOver")
            .statusProbe("takeOverButton")
        }
        if let action, let title = presentation.switchTitle {
            let short = scope.shortSwitchTitle(for: page) ?? title
            Button(NoticeLayoutRules.buttonTitle(full: title, short: short, compact: compact),
                   action: action)
                .buttonStyle(.borderedProminent)
                .lineLimit(compact ? 1 : nil)
                .fixedSize(horizontal: compact, vertical: false)
                .frame(maxHeight: compact ? PillMetrics.height : nil)
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityInputLabels([short, title])
                .disabled(!NoticeLayoutRules.actionIsAvailable(hasAction: true, isEnabled: isEnabled,
                                                               isReading: scope.isReading(for: page)))
                .accessibilityIdentifier("board.stateCard.switch")
        }
    }
}

/// "前往“表情显示” ›": opens the page the boards are controlled from.
struct BoardNoticeGoToLink: View {
    let banner: ModeBanner

    @Environment(AppRouter.self) private var router: AppRouter?

    var body: some View {
        if let home = Self.homePage(of: banner.switching), let router {
            Button {
                router.show(home)
            } label: {
                Text("前往“\(Self.tabTitle(home))”") + Text(verbatim: " ›")
            }
            .font(.footnote)
            .accessibilityIdentifier("board.stateCard.goToPage")
        }
    }

    /// The page the boards are controlled from, when it is one page.
    private static func homePage(of lines: [ModeBanner.Line]) -> ContentPage? {
        let homes = Set(lines.compactMap { ModeSwitchText.homePage(of: $0.activity) })
        return homes.count == 1 ? homes.first : nil
    }

    private static func tabTitle(_ page: ContentPage) -> String {
        switch page {
        case .control: return String(localized: "表情显示")
        case .text: return String(localized: "文字滚动")
        case .lipSync: return String(localized: "嘴形识别")
        case .performance: return String(localized: "演出")
        case .video: return String(localized: "视频")
        }
    }
}

extension AppRouter {
    /// Shows a content page. Only the tab changes; nothing is sent.
    func show(_ page: ContentPage) {
        switch page {
        case .control: selectedTab = .control
        case .text: selectedTab = .text
        case .lipSync: selectedTab = .lipSync
        case .performance: showBoardMode(.performance)
        case .video: showBoardMode(.video)
        }
    }
}

/// Which picture a page's preview draws: the page's own draft, or what the
/// board shows now ("板上"). Shared by the preview and the status line under
/// it, so the line always describes the picture that is on screen.
enum PagePreviewChoice {
    /// A board is connected in scope and one is in another mode than the page's.
    @MainActor static func boardIsInAnotherMode(page: ContentPage, scope: PageScope?) -> Bool {
        connectedBoards(scope).contains {
            PageRelation.relation(of: $0.mode, to: page) != .own && $0.mode != .unknown
        }
    }

    @MainActor static func connectedBoards(_ scope: PageScope?) -> [PageScope.Board] {
        scope?.boards.filter { $0.mode != .offline } ?? []
    }

    /// The board a dark side-by-side preview describes instead (A4): the
    /// first connected board that is doing something, so the row says what
    /// the boards show rather than staying blank.
    @MainActor static func boardDescribedWhenDark(_ scope: PageScope?) -> PageScope.Board? {
        connectedBoards(scope).first { $0.mode != .idle && $0.mode != .unknown }
    }

    /// The board's picture can be shown: on the expression page whenever a
    /// board is connected (it is what 同步 reads), on the others while a board
    /// is in another mode.
    @MainActor static func offersBoardView(page: ContentPage, scope: PageScope?) -> Bool {
        !connectedBoards(scope).isEmpty && (page == .control || boardIsInAnotherMode(page: page, scope: scope))
    }

    /// Whether the draft is drawn. With no choice made it is the board's
    /// picture when a board is in another mode or the draft is empty (C7).
    @MainActor static func showsDraft(choice: Bool?, page: ContentPage, scope: PageScope?,
                                      draftIsEmpty: Bool) -> Bool {
        guard offersBoardView(page: page, scope: scope) else { return true }
        return choice ?? !(boardIsInAnotherMode(page: page, scope: scope) || draftIsEmpty)
    }
}

extension View {
    /// The light strip a notice is drawn in, the board-mode notice and the
    /// window's error alike. Light in either appearance (owner: never a
    /// black block): the material and the text are drawn light.
    func noticeStripChrome(tint: Color, minimal: Bool) -> some View {
        padding(.horizontal, 10)
            .padding(.vertical, minimal ? 1 : 6)
            .background(tint.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .background(Color.white.opacity(0.72), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.opacity(0.5), lineWidth: 1))
            .environment(\.colorScheme, .light)
    }

    /// Where a strip sits over a preview: at its top, never taller than a
    /// quarter of it (`NoticeLayoutRules`).
    func noticeStripPlacement(previewHeight: Double, minimal: Bool) -> some View {
        let topPadding: Double = minimal ? 2 : 6
        return frame(maxHeight: max(0, NoticeLayoutRules.maxStripHeight(previewHeight: previewHeight) - topPadding),
                     alignment: .top)
            .padding(.horizontal, 8)
            .padding(.top, topPadding)
            // Text on the picture, not a row of the page: the page's own
            // lines carry the large text sizes.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .accessibilityElement(children: .contain)
    }
}

/// What a notice strip holds, the board-mode notice and the window's error
/// alike: the icon and headline, one caption line while it fits, the strip's
/// own buttons, the details button with its popover, and an optional last
/// button (the error's close). Drawn in `noticeStripChrome`.
struct NoticeStripContent<Detail: View, Actions: View, Details: View, Closer: View>: View {
    let icon: String
    let tint: Color
    let headline: Text
    var showsDetail = true
    var minimal = false
    let detailsIdentifier: String
    @ViewBuilder var detail: Detail
    @ViewBuilder var actions: Actions
    @ViewBuilder var details: Details
    @ViewBuilder var closer: Closer

    @State private var showsDetails = false
    /// The app's appearance, read outside the strip (which forces light).
    @Environment(\.colorScheme) private var appColorScheme

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                // Dark text on the light strip; only the icon carries the tint
                // (tinted text on the tinted strip was hard to read).
                Label { headline.lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(.primary) }
                    icon: { Image(systemName: icon).foregroundStyle(tint) }
                    .font(minimal ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                if showsDetail {
                    detail
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions
                .controlSize(minimal ? .mini : .regular)
            Button { showsDetails = true } label: { Image(systemName: "info.circle") }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("详情"))
                .accessibilityIdentifier(detailsIdentifier)
                // Anchored at the button itself, its arrow on the strip's
                // side (O2); attached to the whole strip it opened as a box
                // over the middle of the preview.
                .popover(isPresented: $showsDetails, arrowEdge: .top) {
                    details
                        // The strip is drawn light; the popover follows the app.
                        .environment(\.colorScheme, appColorScheme)
                        .presentationCompactAdaptation(.popover)
                }
            closer
                .controlSize(minimal ? .mini : .regular)
        }
        .noticeStripChrome(tint: tint, minimal: minimal)
    }
}

/// The notice about a board in another mode (or another device's run), drawn
/// over the page's preview instead of as a card above the controls: a strip
/// at the preview's top edge on every platform (M3, J5b), at most two lines
/// (the headline, and one short reason while it fits) beside one button of
/// standard height and the details button. The picture stays visible (never
/// dimmed) and the strip never takes more than a quarter of the preview
/// (`NoticeLayoutRules`). The long explanation and the link to the page the
/// boards are controlled from are in the details popover. It is an overlay,
/// so it never changes the preview's size, and only the strip itself takes
/// presses: the picture under the rest of the preview keeps its own (the
/// group preview's drag handles). Draws nothing for a neutral state. Looking
/// at it sends nothing; only its button does, through the same confirmation
/// as the in-list card.
struct BoardNoticeOverlay: View {
    let page: ContentPage
    var isEnabled = true
    var disabledReason: String?
    var action: (() -> Void)?

    @Environment(PageScope.self) private var scope: PageScope?
    /// The preview's measured height, which decides the line count; read
    /// from a background so nothing over the picture takes its presses.
    @State private var previewHeight: CGFloat = 0

    var body: some View {
        if let scope, scope.banner(for: page).showsNotice {
            Color.clear
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewHeight = $0 }
                .allowsHitTesting(false)
                .overlay(alignment: .top) { strip(banner: scope.banner(for: page), scope: scope) }
        }
    }

    private func strip(banner: ModeBanner, scope: PageScope) -> some View {
        let presentation = scope.presentation(for: page, hasAction: action != nil)
        let tint: Color = banner.tone == .lockedByOtherDevice ? .blue : .orange
        let icon = banner.tone == .lockedByOtherDevice ? "lock.fill" : "exclamationmark.triangle.fill"
        let hasAction = action != nil && presentation.switchTitle != nil
        let actionLine = NoticeLayoutRules.actionLine(hasAction: hasAction, isEnabled: isEnabled,
                                                      isReading: scope.isReading(for: page), disabledReason: disabledReason)
        let height = Double(previewHeight)
        let layout = NoticeLayoutRules.stripLayout(previewHeight: height)
        let showsReason = layout == .twoLine
        let minimal = layout == .minimal
        return NoticeStripContent(
            icon: icon, tint: tint,
            // The whole headline is the details' title when this one runs out of room.
            headline: Text(verbatim: presentation.headline),
            showsDetail: showsReason, minimal: minimal,
            detailsIdentifier: "board.notice.details"
        ) {
            Text(verbatim: shortReason(banner: banner, line: actionLine))
        } actions: {
            BoardNoticeButtons(page: page, banner: banner, scope: scope, isEnabled: isEnabled, action: action,
                               compact: true)
        } details: {
            details(banner: banner, presentation: presentation, hasAction: hasAction, line: actionLine)
        } closer: {
            EmptyView()
        }
        .noticeStripPlacement(previewHeight: height, minimal: minimal)
        .accessibilityIdentifier("board.stateCard")
        .statusProbe("notice")
    }

    /// The strip's one short reason: why the action is off while it is, else
    /// what the page's action would do.
    private func shortReason(banner: ModeBanner, line: NoticeLayoutRules.ActionLine) -> String {
        // A disabled action is never promised: its reason stands in.
        if let reason = NoticeActionText.text(for: line) { return reason }
        if banner.tone == .lockedByOtherDevice || banner.takesOver {
            return String(localized: "需要先接管才能在本页操作")
        }
        if banner.leavesStitch { return String(localized: "本页操作会离开拼接") }
        return String(localized: "本页操作会切换到\(ModeSwitchText.modeName(page))")
    }

    private func details(banner: ModeBanner, presentation: ModeBannerPresentation, hasAction: Bool,
                         line: NoticeLayoutRules.ActionLine) -> some View {
        VStack(spacing: 6) {
            // The notice's own whole headline, no ellipsis (the strip's may
            // be cut short, and the button's title ends in one).
            Text(verbatim: NoticeLayoutRules.detailsTitle(headline: presentation.headline))
                .font(.caption.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("board.notice.detailsTitle")
            // What the action would do, or, while it is off, why: the
            // promise is never shown beside a button that cannot be pressed.
            if let reason = NoticeActionText.text(for: line) {
                Text(verbatim: reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("board.stateCard.reason")
            } else {
                Text(verbatim: presentation.consequence)
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // What the dark placeholder said: how far along the board is.
            if let progress = OnBoardPlaceholderText.progress(of: PagePreviewChoice.connectedBoards(scope).first.flatMap { scope?.connection(of: $0.id) }) {
                Text(verbatim: progress)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if hasAction { BoardNoticeGoToLink(banner: banner) }
        }
        .padding(12)
        .frame(maxWidth: 280)
    }
}

/// A page's preview: one board's picture, never the boards of a stitched
/// set side by side (that is the text page's own preview, A9). While the
/// board's picture can be shown the draft is one tap away under "草稿".
/// The choice resets for every new scope. Its size and the place of
/// everything in it are the same in every state (N1).
struct BoardPagePreview<Draft: View>: View {
    let page: ContentPage
    /// The page's draft has nothing on it: the board's picture is the one
    /// worth opening on.
    var draftIsEmpty = false
    /// A choice the page makes itself (the 同步 button shows the board's
    /// picture); nil keeps the choice here.
    var choice: Binding<Bool?>?
    /// The page's own copy of the entry snapshot below, for a page whose
    /// status line has to describe the same picture (表情).
    var entrySnapshot: Binding<Bool?>?
    /// What the notice drawn over the picture offers: the page's main action,
    /// the same one its main button runs, and whether it can run now.
    var isEnabled = true
    var disabledReason: String?
    var action: (() -> Void)?
    @ViewBuilder var draft: Draft

    @Environment(PageScope.self) private var scope: PageScope?
    @Environment(\.boardNoticeOnPreview) private var noticeOnPreview
    @State private var ownChoice: Bool?
    /// Whether the draft was empty when the page opened on this scope: the
    /// board's picture is the default then (C7). Fixed at entry, so clearing
    /// the draft to start a new face does not swap the editor away.
    @State private var ownOpenedOnEmptyDraft: Bool?

    private var openedOnEmptyDraft: Binding<Bool?> { entrySnapshot ?? $ownOpenedOnEmptyDraft }
    private var selection: Binding<Bool?> { choice ?? $ownChoice }
    private var hasNotice: Bool { scope.map { $0.banner(for: page).showsNotice } ?? false }
    /// Paused while the notice is drawn on this preview, decided from the
    /// same banner (`PreviewPause`).
    private var isPaused: Bool {
        noticeOnPreview && (scope.map { PreviewPause.isPaused(page: page, banner: $0.banner(for: page)) } ?? false)
    }
    /// The draft is exempt on the control page (an editor).
    private var isDraftPaused: Bool {
        noticeOnPreview && (scope.map { PreviewPause.isDraftPaused(page: page, banner: $0.banner(for: page)) } ?? false)
    }

    /// One layout in every state (N1): the picture, then the 板上 / 草稿
    /// switch on its own row. The row is always there at the same height, the
    /// switch only off while there is no board picture to show (nothing
    /// connected, or the board already shows what the page does), so
    /// connecting, a board changing mode, or flipping the switch never moves
    /// the picture or anything under it. Nothing else is written here: which
    /// board the picture is from is in the picture's own description and the
    /// boards' lines of the page.
    var body: some View {
        let offersBoard = PagePreviewChoice.offersBoardView(page: page, scope: scope)
        // True whenever the board's picture is not offered.
        let showsDraft = PagePreviewChoice.showsDraft(choice: selection.wrappedValue, page: page,
                                                      scope: scope,
                                                      draftIsEmpty: openedOnEmptyDraft.wrappedValue ?? draftIsEmpty)
        // The picker sits under the picture, not on it: over the board's
        // corner it hid the frame and the stars.
        VStack(spacing: 6) {
            Group {
                if showsDraft {
                    draft.statusProbe("previewDraft")
                } else {
                    OnBoardPreview(boards: PagePreviewChoice.connectedBoards(scope),
                                   placeholderText: !noticeOnPreview || !hasNotice,
                                   isPaused: isPaused)
                        .statusProbe("previewBoard")
                }
            }
            .environment(\.previewIsPaused, showsDraft ? isDraftPaused : isPaused)
            // The notice (also taking over another device's run on the text
            // page, which offers no board picture) sits over the picture.
            .overlay {
                if noticeOnPreview {
                    // The window's error takes the strip's place while it shows.
                    WindowErrorOverlay {
                        BoardNoticeOverlay(page: page, isEnabled: isEnabled,
                                           disabledReason: disabledReason, action: action)
                    }
                }
            }
            .layoutProbe("previewPicture")
            PreviewSourcePicker(showsDraft: Binding(get: { showsDraft }, set: { selection.wrappedValue = $0 }))
                .disabled(!offersBoard)
                .accessibilityHint(offersBoard ? Text(verbatim: "") : Text("现在没有可显示的板上画面"))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.horizontal, 20)
                .statusProbe("previewPickerUnderBoard")
                .layoutProbe("previewSourceRow")
        }
        // The entry snapshot is taken when the board's picture is first
        // offered, not when the page opens without a board.
        .onAppear { snapshotDraft(offersBoard: offersBoard) }
        .onChange(of: offersBoard) { _, offers in snapshotDraft(offersBoard: offers) }
        // Offline boards drop out of `connectedBoards`, so the scope's
        // own list decides when the scope is a new one.
        .onChange(of: scope?.boards.map(\.id) ?? []) { _, _ in
            selection.wrappedValue = nil
            openedOnEmptyDraft.wrappedValue = offersBoard ? draftIsEmpty : nil
        }
    }

    private func snapshotDraft(offersBoard: Bool) {
        if offersBoard, openedOnEmptyDraft.wrappedValue == nil { openedOnEmptyDraft.wrappedValue = draftIsEmpty }
    }
}

/// 板上 or 草稿: which picture a page's preview draws.
struct PreviewSourcePicker: View {
    @Binding var showsDraft: Bool

    var body: some View {
        PreviewSourceSegments(showsDraft: $showsDraft)
            .accessibilityIdentifier("board.previewSource")
            .statusProbe("previewSourcePicker")
    }
}

private struct PreviewSourceSegments: View {
    @Binding var showsDraft: Bool

    var body: some View {
        Picker("预览内容", selection: $showsDraft) {
            Text("板上").tag(false)
            Text("草稿").tag(true)
        }
        .pickerStyle(.segmented)
        .fixedSize()
    }
}

/// The room of the 板上 / 草稿 row under a preview that has no such switch
/// (the text page's group preview), so going between one board and a group
/// does not change what is under the picture (N1). It is exactly as tall as
/// the switch; `content` is one line drawn in it.
struct PreviewSourceRowSlot<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        PreviewSourceSegments(showsDraft: .constant(true))
            .hidden()
            .accessibilityHidden(true)
            .frame(maxWidth: .infinity)
            .overlay {
                content
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    // Text in the switch's room, which does not grow with the text size.
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
            }
            .layoutProbe("previewSourceRow")
    }
}

/// On the text page's dark side-by-side row (this app's coordinator is not
/// driving the group): what the boards do instead, so the row is never
/// blank (A4). Draws nothing while the row has a picture or nothing runs.
struct GroupPreviewDarkNote: View {
    let group: BoardGroup

    @Environment(BoardGroupPlayback.self) private var coordinator
    @Environment(PageScope.self) private var scope: PageScope?

    var body: some View {
        if GroupPreviewPolicy.mode(snapshotGroupID: coordinator.engine(for: group.id).playbackSnapshot?.groupID, groupID: group.id,
                                   isPaused: coordinator.engine(for: group.id).isPaused) == .dark,
           let board = PagePreviewChoice.boardDescribedWhenDark(scope),
           let connection = scope?.connection(of: board.id) {
            OnBoardPlaceholderText(board: board, connection: connection, compact: true)
                .allowsHitTesting(false)
                .accessibilityIdentifier("board.onBoardPlaceholder")
                .statusProbe("groupDarkNote")
        }
    }

}

/// Asks the boards in scope what they show, read-only: nothing goes through
/// the arbiter and nothing that changes a board is sent. A frame is read
/// when 同步 is pressed, on entry, and when a board that shows a face
/// reports a change; never while a board plays, scrolls or streams.
@MainActor
enum OnBoardFrameSync {
    struct Outcome: Equatable {
        var read = 0
        var failed = 0
        /// Which boards failed, so a later successful read of one clears it.
        var failedBoards: [String] = []
    }

    /// How often the boards' reported status versions are compared. Local
    /// state only; a frame is read when one changed. Also the least time
    /// between two reads of one board.
    static var checkInterval: Duration = .seconds(1)

    /// 同步: reads the frame of every connected board in scope once.
    @discardableResult
    static func refresh(scope: PageScope) async -> Outcome {
        var outcome = Outcome()
        for board in scope.boards {
            guard let connection = scope.connection(of: board.id), connection.connectionState == .connected else { continue }
            do {
                _ = try await connection.getFrame()
                outcome.read += 1
            } catch {
                outcome.failed += 1
                outcome.failedBoards.append(board.id)
            }
        }
        return outcome
    }

    /// Keeps the picture current while the view is on screen. Only the board
    /// that is drawn is read, and not again for a status version some other
    /// reader (the 表情 page's own refresh) has already fetched the frame at.
    static func run(scope: PageScope, drawn: String?) async {
        var seen: [String: Int?] = [:]
        while !Task.isCancelled {
            var showingFace = Set<String>()
            for board in scope.boards where board.id == drawn && board.mode.modeGroup == .face {
                guard let connection = scope.connection(of: board.id), connection.connectionState == .connected else { continue }
                showingFace.insert(board.id)
                let version = connection.status?.v ?? connection.status?.version
                // A board that reports no version is read every round: nothing
                // shows its picture is still current. A version is marked
                // seen only once the read of it succeeded, so a failed read
                // is tried again.
                if let version {
                    if let last = seen[board.id], last == version { continue }
                    if connection.currentFrameStatusVersion == version {
                        seen[board.id] = version
                        continue
                    }
                }
                if (try? await connection.getFrame()) != nil { seen[board.id] = version }
            }
            // A board that stopped showing a face is read again when it does.
            seen = seen.filter { showingFace.contains($0.key) }
            try? await Task.sleep(for: checkInterval)
        }
    }
}

/// What a board in scope shows now: its frame while it shows a face, and a
/// placeholder with what it is doing and how far along while it plays,
/// scrolls or streams (never a blank board, A4). One board stands for the
/// scope; the page's per-board lines carry each board's own state.
private struct OnBoardPreview: View {
    let boards: [PageScope.Board]
    /// False while the notice overlay says what the board is doing: the
    /// placeholder's own text would be a second overlay.
    var placeholderText = true
    /// The notice is on this preview: no live frames are read until it goes.
    var isPaused = false

    private struct SyncKey: Equatable { var ids: [String]; var isPaused: Bool }

    @Environment(PageScope.self) private var scope: PageScope?

    /// Always one board row, the size of the draft's (N1): the picture alone,
    /// with no caption under it, and an empty board while there is none to read.
    var body: some View {
        // One container, so the reading task below lives as long as the
        // preview, not as long as one of its pictures.
        ZStack {
            if let board = boards.first, let connection = scope?.connection(of: board.id) {
                if board.mode.modeGroup == .face {
                    BoardPreviewRow(frame: connection.currentFrame,
                                    accessibilityDescription: String(localized: "\(board.name) 的板上画面"))
                } else {
                    OnBoardPlaceholder(board: board, connection: connection, showsText: placeholderText)
                }
            } else {
                BoardPreviewRow(frame: PackedFrame(),
                                accessibilityDescription: boards.first.map { String(localized: "\($0.name) 的板上画面") })
            }
        }
        .task(id: SyncKey(ids: boards.map(\.id), isPaused: isPaused)) {
            if !isPaused, let scope { await OnBoardFrameSync.run(scope: scope, drawn: boards.first?.id) }
        }
    }
}

/// The board with no frame to show (it plays, scrolls or streams): the empty
/// board at full brightness, never dimmed or under a dark layer (owner, J5b,
/// R6 P2: a faded board read as a dark grey face in dark mode). Its caption
/// sits on a light card, so it reads on the light board in either appearance.
struct OnBoardPlaceholder: View {
    let board: PageScope.Board
    let connection: BoardConnection
    var showsText = true

    var body: some View {
        BoardPreviewRow(frame: PackedFrame(),
                        accessibilityDescription: String(localized: "\(board.name) 的板上画面"))
            .overlay {
                if showsText {
                    OnBoardPlaceholderText(board: board, connection: connection)
                        .background(Color.white.opacity(0.85), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .environment(\.colorScheme, .light)
                } else if NoticeLayoutRules.onBoardCaption(mode: board.mode, placeholderTextShown: showsText) == .stitchedText {
                    // The notice over the picture does not say what this board
                    // shows; an empty grid with no words read as broken. On a
                    // light card, never a dark layer.
                    Text("这块面板正在显示“文字滚动”页的滚动文字")
                        .font(.caption)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.85), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .environment(\.colorScheme, .light)
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                        .padding(.horizontal, 16)
                        .accessibilityIdentifier("board.onBoardCaption")
                }
            }
            .accessibilityIdentifier("board.onBoardPlaceholder")
    }
}

/// What the board is doing and how far along, drawn over a board row.
struct OnBoardPlaceholderText: View {
    let board: PageScope.Board
    let connection: BoardConnection
    /// One caption line for a spot beside the boards (the side-by-side row):
    /// text drawn across three small boards ran over their pictures.
    var compact = false

    var body: some View {
        let activity = BoardActivity(mode: board.mode, isSyncedCycle: board.isSyncedCycle,
                                     stitchSize: board.stitchSize, autoIntervalMs: board.autoIntervalMs)
        if compact {
            Text(verbatim: Self.compactCaption(headline: ModeSwitchText.headline(activity),
                                               progress: progress))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        } else {
            VStack(spacing: 4) {
                Text(verbatim: ModeSwitchText.headline(activity))
                    .font(.headline)
                    .multilineTextAlignment(.center)
                if let progress {
                    Text(verbatim: progress)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            // Text in the picture, not a row of the page: at the accessibility
            // sizes it outgrew the capped preview and cut itself to "The board is
            // play…". The page's own lines carry the large text.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
        }
    }

    private var progress: String? { Self.progress(of: connection) }

    /// The one-line caption: what the board does, then how far along.
    static func compactCaption(headline: String, progress: String?) -> String {
        [headline, progress].compactMap { $0 }.joined(separator: " · ")
    }

    /// "第 12/340 帧", from what the board last reported, only while that
    /// board scrolls: once the text stopped (O1/J3) its last report still
    /// carries a position that no longer describes anything it shows.
    static func progress(of connection: BoardConnection?) -> String? {
        guard let connection, BoardGroupCoordinator.isScrolling(connection),
              let preview = connection.preview,
              let index = preview.presentedFrameIndex ?? preview.frameIndex,
              let count = preview.presentedFrameCount ?? preview.frameCount, count > 0 else { return nil }
        return String(localized: "第 \(index + 1)/\(count) 帧")
    }
}

/// The mode of every unit in scope on one line (R1): the board's name and
/// mode for one unit; "N 块面板 · 模式" or "N 块面板 · 混合" for several,
/// with each unit's mode one tap away. A stitched set is one unit. Reading
/// it sends nothing.
struct BoardModeLine: View {
    let page: ContentPage
    /// Adds the warning that the page's own buttons (previous, next, auto)
    /// switch a board that is in another mode. For a surface that has no
    /// state card of its own: the control centre.
    var noticeForActions = false
    /// False where the surface already names the board and shows its
    /// connection in rows of its own (the control centre's "控制对象" and
    /// "连接状态"): the line then reads "模式" and says nothing for a board
    /// that is not connected.
    var namesBoard = true
    /// False where another line of the window already states the mode (the
    /// narrow Mac's page card): only the notice about the page's buttons
    /// remains.
    var showsModeRow = true
    /// What `BoardStatusProbe` counts this line as, so a window with the line
    /// in the page and another in the control centre tells them apart.
    var probeName = "modeLine"

    @Environment(PageScope.self) private var scope: PageScope?

    var body: some View {
        if let scope {
            let status = scope.modeStatus(for: page)
            switch showsModeRow ? status.summary : .empty {
            case .empty:
                EmptyView()
            case .single:
                // An offline board is stated once: by the banner ("未连接面板")
                // or the control centre's connection row, never here as well.
                if let unit = status.units.first, unit.mode != .offline {
                    HStack(spacing: 8) {
                        LabeledContent {
                            Text(Self.text(for: unit)).fontWeight(.semibold)
                        } label: {
                            if namesBoard {
                                Label(unit.name, systemImage: "square.grid.3x3.fill")
                            } else {
                                Label("模式", systemImage: "square.grid.3x3.fill")
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(Text("\(unit.name)，模式：\(Self.text(for: unit))"))
                        .accessibilityIdentifier("board.modeLine")
                        .statusProbe(probeName)
                        // A board that left its stitch by its own output comes
                        // back from its own row (B1); nothing shows while
                        // there is nothing to offer. Its own accessibility
                        // element, not folded into the line's label.
                        if !unit.isStitch, let id = unit.boardIDs.first { JoinStitchButton(boardID: id) }
                    }
                }
            case .same, .mixed:
                DisclosureGroup {
                    ForEach(status.units, id: \.id) { unit in
                        LabeledContent(unit.name) { Text(Self.text(for: unit)) }
                    }
                } label: {
                    // Boards, not units: a stitched set is one unit of several boards.
                    Label("\(status.units.reduce(0) { $0 + $1.boardIDs.count }) 块面板 · \(Self.summary(of: status))",
                          systemImage: "square.grid.3x3.fill")
                        .fontWeight(.semibold)
                }
                .accessibilityIdentifier("board.modeLine")
                .statusProbe(probeName)
            }
            if noticeForActions, status.mismatch {
                Label("上一个、下一个与自动会把面板切换到\(ModeSwitchText.modeName(page))。",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("board.modeLine.notice")
                    .statusProbe("\(probeName)Notice")
            }
        }
    }

    /// "混合", or the one mode the units share.
    static func summary(of status: PageModeStatus) -> String {
        guard status.summary == .same, let unit = status.units.first else { return String(localized: "混合") }
        return text(for: unit)
    }

    /// The unit's mode: "表情", "拼接 3 块", "混合" for a stitch whose boards
    /// differ, "未连接".
    static func text(for unit: PageModeStatus.Unit) -> String {
        if unit.isMixed { return String(localized: "混合") }
        if unit.isStitch, case .stitched = unit.mode {
            return String(localized: "拼接 \(unit.boardIDs.count) 块")
        }
        let runtime = BoardRuntime(physicalBoardID: unit.id, mode: unit.mode, autoIntervalMs: unit.autoIntervalMs,
                                   isSyncedCycle: unit.isSyncedCycle)
        return BoardModeBadge.text(for: runtime) ?? String(localized: "未连接")
    }
}

#if DEBUG
/// Live count of the status items on screen, by name, so a test can tell that
/// a window shows each once. Compiled out of Release.
@MainActor enum BoardStatusProbe {
    private(set) static var live: [String: Int] = [:]
    /// Every appearance since `reset()`, including ones that were undone: a
    /// view that is re-created shows up here twice, a stable one once.
    private(set) static var appearances: [String: Int] = [:]
    /// Bumped by `reset()`. A view counts its disappearance only against the
    /// generation it appeared in: a window torn down before the reset (Mac
    /// Catalyst runs that teardown late, after the next test has mounted)
    /// must not subtract from the views on screen now.
    private(set) static var generation = 0
    @discardableResult
    static func appear(_ name: String) -> Int {
        live[name, default: 0] += 1
        appearances[name, default: 0] += 1
        return generation
    }
    static func appearanceCount(_ name: String) -> Int { appearances[name] ?? 0 }
    static func disappear(_ name: String, appearedIn appearedGeneration: Int) {
        guard appearedGeneration == generation else { return }
        live[name, default: 0] -= 1
    }
    static func count(_ name: String) -> Int { live[name] ?? 0 }
    static func reset() { live.removeAll(); appearances.removeAll(); generation += 1 }
}

extension EnvironmentValues {
    /// Set on the app's own window so a hosted test counts only the window
    /// it mounted: the test host shows the real app beside it.
    @Entry var statusProbeExcluded = false
}

/// Counts its view in `BoardStatusProbe` from appearance to disappearance.
private struct StatusProbeModifier: ViewModifier {
    let name: String
    @Environment(\.statusProbeExcluded) private var excluded
    @State private var appearedIn: Int?

    func body(content: Content) -> some View {
        content
            .onAppear { if !excluded { appearedIn = BoardStatusProbe.appear(name) } }
            .onDisappear {
                if let appearedIn { BoardStatusProbe.disappear(name, appearedIn: appearedIn) }
                appearedIn = nil
            }
    }
}
#endif

#if DEBUG
/// Where the parts of a page's preview are on screen, by name, so a hosted
/// test can tell that none of them moved. Compiled out of Release.
@MainActor enum BoardLayoutProbe {
    private static var entries: [String: (frame: CGRect, owner: UUID)] = [:]
    static var frames: [String: CGRect] { entries.mapValues(\.frame) }
    static func record(_ name: String, _ frame: CGRect, owner: UUID) { entries[name] = (frame, owner) }
    /// A view that goes away takes its frame with it, unless the view that
    /// replaced it under the same name has already recorded its own.
    static func remove(_ name: String, owner: UUID) {
        if entries[name]?.owner == owner { entries[name] = nil }
    }
    static func reset() { entries.removeAll() }
}

/// Keeps its view's frame in `BoardLayoutProbe` while the view is on screen.
private struct LayoutProbeModifier: ViewModifier {
    let name: String
    @State private var owner = UUID()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                BoardLayoutProbe.record(name, $0, owner: owner)
            }
            .onDisappear { BoardLayoutProbe.remove(name, owner: owner) }
    }
}
#endif

extension View {
    /// Records this view's frame in the window in `BoardLayoutProbe` (DEBUG).
    @ViewBuilder func layoutProbe(_ name: String) -> some View {
        #if DEBUG
        modifier(LayoutProbeModifier(name: name))
        #else
        self
        #endif
    }

    /// Counts this view in `BoardStatusProbe` while it is on screen (DEBUG).
    @ViewBuilder func statusProbe(_ name: String) -> some View {
        #if DEBUG
        modifier(StatusProbeModifier(name: name))
        #else
        self
        #endif
    }
}
