import SwiftUI
import RinaCore

extension PageScope {
    /// The title of the page's main button while it would take a board in
    /// scope out of another mode; nil while it acts on the page's own mode.
    /// With one known board the button is its own confirmation, so it
    /// carries no ellipsis.
    func switchTitle(for page: ContentPage) -> String? {
        guard !relation(for: page).switching.isEmpty else { return nil }
        return ModeSwitchText.switchTitle(page, asks: connectedBoardCount > 1)
    }
}

/// The mode of the boards the page looks at, always (R1), and, when one of
/// them is in another mode than the page's, a notice that says so: what it
/// is doing, that this page's action will switch it, and the page's own main
/// action under its explicit "switch" title. Looking at the card sends
/// nothing; only its button does, after the confirmation.
///
/// A section of the page's controls, placed first. `action` is nil on a
/// page without a main button (the face library): its notice is then only
/// the warning, since tapping a face is the action.
struct BoardStateCard: View {
    let page: ContentPage
    /// Whether the page's main action can run now (something to send, not
    /// already sending).
    var isEnabled = true
    /// The page's main action, the same one its main button runs.
    var action: (() -> Void)?

    @Environment(PageScope.self) private var scope: PageScope?
    @Environment(AppRouter.self) private var router: AppRouter?
    @Environment(\.boardStatusOwner) private var statusOwner

    var body: some View {
        if let scope {
            let boards = scope.boards
            let others = boards.filter { PageRelation.access(to: $0.mode, from: page).asksFirst }
            let showsModeLine = statusOwner == .page
            // The control centre beside the page owns the board's name and
            // mode row; the page keeps only what is about its own action.
            if showsModeLine || !others.isEmpty {
                Section {
                    if showsModeLine {
                        BoardModeLine(page: page)
                    }
                    if !others.isEmpty {
                        notice(scope: scope, others: others, all: boards)
                    }
                }
            }
        }
    }

    private func notice(scope: PageScope, others: [PageScope.Board], all boards: [PageScope.Board]) -> some View {
        let mode = ModeSwitchText.modeName(page)
        return VStack(alignment: .leading, spacing: 8) {
            Label(fact(others: others, all: boards), systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)
            Text(others.count == 1
                 ? "在本页操作会把它切换到\(mode)；本页的内容还没有发送。"
                 : "在本页操作会把它们切换到\(mode)；本页的内容还没有发送。")
                .font(.subheadline)
            if let action {
                Button(scope.switchTitle(for: page) ?? "", action: action)
                    .buttonStyle(.borderedProminent)
                    .disabled(!isEnabled || scope.isReading(for: page))
                    .accessibilityIdentifier("board.stateCard.switch")
                if let home = homePage(of: others), let router {
                    Button {
                        router.show(home)
                    } label: {
                        Text("前往“\(Self.tabTitle(home))”") + Text(verbatim: " ›")
                    }
                    .font(.footnote)
                    .accessibilityIdentifier("board.stateCard.goToPage")
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("board.stateCard")
        .statusProbe("notice")
        .listRowBackground(Color.orange.opacity(0.14))
    }

    /// One board: "面板 B 正在显示表情。" Several: every board in scope with
    /// its mode, so the ones already in this page's mode are told apart.
    private func fact(others: [PageScope.Board], all: [PageScope.Board]) -> String {
        if all.count == 1, let board = others.first {
            return String(localized: "\(ModeSwitchText.fact(board))。")
        }
        let list = all.filter { $0.mode != .offline }.map { board in
            let mode = BoardModeBadge.text(for: BoardRuntime(physicalBoardID: board.id, mode: board.mode)) ?? ""
            return "\(board.name) \(mode)"
        }.joined(separator: " · ")
        return String(localized: "\(others.count) 块面板不在\(ModeSwitchText.modeName(page))：\(list)。")
    }

    /// The page the boards are controlled from, when it is one page.
    private func homePage(of boards: [PageScope.Board]) -> ContentPage? {
        let homes = Set(boards.compactMap { ModeSwitchText.homePage(of: $0.mode) })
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

private extension PageRelation.Access {
    /// The page's main action is a labelled switch for this board.
    var asksFirst: Bool { self == .modeSwitch || self == .stitchConfirm }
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

/// A page's preview while a board in scope is in another mode: what the
/// boards show now, with the page's own draft one tap away under "草稿".
/// It opens on "板上" for every new scope. While every board is in the
/// page's mode the two are the same picture and only the draft is drawn.
struct BoardPagePreview<Draft: View>: View {
    let page: ContentPage
    @ViewBuilder var draft: Draft

    @Environment(PageScope.self) private var scope: PageScope?
    @State private var showsDraft = false

    var body: some View {
        let boards = scope?.boards.filter { $0.mode != .offline } ?? []
        let isOther = boards.contains { PageRelation.relation(of: $0.mode, to: page) != .own && $0.mode != .unknown }
        if isOther {
            Group {
                if showsDraft { draft } else { OnBoardFrames(boards: boards) }
            }
            .overlay(alignment: .topTrailing) {
                Picker("预览内容", selection: $showsDraft) {
                    Text("板上").tag(false)
                    Text("草稿").tag(true)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .padding(8)
                .accessibilityIdentifier("board.previewSource")
            }
            .onChange(of: boards.map(\.id)) { _, _ in showsDraft = false }
        } else {
            draft
        }
    }
}

/// Asks the boards in scope what they show, read-only: nothing goes through
/// the arbiter and nothing that changes a board is sent.
@MainActor
enum OnBoardFramePoll {
    /// How often a board that animates is asked again.
    static let interval: Duration = .milliseconds(400)

    /// Reads the frame of every connected board in scope once. Returns
    /// whether one of them is in a mode whose picture keeps changing.
    @discardableResult
    static func refresh(scope: PageScope) async -> Bool {
        var animated = false
        for board in scope.boards {
            guard let connection = scope.connection(of: board.id), connection.connectionState == .connected else { continue }
            _ = try? await connection.getFrame()
            switch board.mode {
            case .idle, .manualFace, .unknown, .offline: break
            default: animated = true
            }
        }
        return animated
    }

    /// Keeps the preview current while the view is on screen.
    static func run(scope: PageScope) async {
        while await refresh(scope: scope), !Task.isCancelled {
            try? await Task.sleep(for: interval)
        }
    }
}

/// What each board in scope shows now, as the boards report it.
private struct OnBoardFrames: View {
    let boards: [PageScope.Board]

    @Environment(PageScope.self) private var scope: PageScope?
    @Environment(BoardControlCenterModel.self) private var controlCenter: BoardControlCenterModel?

    var body: some View {
        content
            // On appear, when a board's mode changes, and while one animates.
            .task(id: boards.map { "\($0.id) \(String(describing: $0.mode))" }) {
                if let scope { await OnBoardFramePoll.run(scope: scope) }
            }
    }

    @ViewBuilder
    private var content: some View {
        if boards.count == 1, let board = boards.first {
            BoardPreviewRow(frame: frame(of: board),
                            accessibilityDescription: String(localized: "\(board.name) 的板上画面"))
        } else {
            HStack(alignment: .top, spacing: 8) {
                ForEach(boards, id: \.id) { board in
                    VStack(spacing: 4) {
                        LEDBoardPreview(frame: frame(of: board),
                                        color: controlCenter?.draftColor ?? .rinaPink,
                                        brightness: controlCenter?.draftBrightness ?? RinaLinkConstants.brightnessDefault,
                                        showBoardImage: false,
                                        bloom: false,
                                        showsUnlitCells: true,
                                        accessibilityDescription: String(localized: "\(board.name) 的板上画面"))
                            .aspectRatio(LEDBoardPreview.wholeBoardAspectRatio(showBoardImage: false), contentMode: .fit)
                        Text(verbatim: board.name)
                            .font(.caption2)
                            .lineLimit(1)
                        BoardModeBadge(boardID: board.id)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 8)
            .listRowBackground(Color.clear)
        }
    }

    private func frame(of board: PageScope.Board) -> PackedFrame {
        scope?.connection(of: board.id)?.currentFrame ?? PackedFrame()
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

    @Environment(PageScope.self) private var scope: PageScope?

    var body: some View {
        if let scope {
            let status = scope.modeStatus(for: page)
            switch status.summary {
            case .empty:
                EmptyView()
            case .single:
                if let unit = status.units.first, namesBoard || unit.mode != .offline {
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
                    .statusProbe("modeLine")
                }
            case .same, .mixed:
                DisclosureGroup {
                    ForEach(status.units, id: \.id) { unit in
                        LabeledContent(unit.name) { Text(Self.text(for: unit)) }
                    }
                } label: {
                    Label("\(status.units.count) 块面板 · \(Self.summary(of: status))",
                          systemImage: "square.grid.3x3.fill")
                        .fontWeight(.semibold)
                }
                .accessibilityIdentifier("board.modeLine")
                .statusProbe("modeLine")
            }
            if noticeForActions, status.mismatch {
                Label("上一个、下一个与自动会把面板切换到\(ModeSwitchText.modeName(page))。",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("board.modeLine.notice")
            }
        }
    }

    /// "混合", or the one mode the units share.
    static func summary(of status: PageModeStatus) -> String {
        guard status.summary == .same, let unit = status.units.first else { return String(localized: "混合") }
        return text(for: unit)
    }

    /// The unit's mode: "表情", "拼接 3 块", "未连接".
    static func text(for unit: PageModeStatus.Unit) -> String {
        if unit.isStitch, case .stitched = unit.mode {
            return String(localized: "拼接 \(unit.boardIDs.count) 块")
        }
        let runtime = BoardRuntime(physicalBoardID: unit.id, mode: unit.mode, autoIntervalMs: unit.autoIntervalMs)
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
    static func appear(_ name: String) { live[name, default: 0] += 1; appearances[name, default: 0] += 1 }
    static func appearanceCount(_ name: String) -> Int { appearances[name] ?? 0 }
    static func disappear(_ name: String) { live[name, default: 0] -= 1 }
    static func count(_ name: String) -> Int { live[name] ?? 0 }
    static func reset() { live.removeAll(); appearances.removeAll() }
}
#endif

extension View {
    /// Counts this view in `BoardStatusProbe` while it is on screen (DEBUG).
    @ViewBuilder func statusProbe(_ name: String) -> some View {
        #if DEBUG
        onAppear { BoardStatusProbe.appear(name) }
            .onDisappear { BoardStatusProbe.disappear(name) }
        #else
        self
        #endif
    }
}
