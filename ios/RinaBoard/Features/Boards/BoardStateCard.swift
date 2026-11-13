import SwiftUI
import RinaCore

extension PageScope {
    /// The title of the page's main button while it would take a board in
    /// scope out of another mode; nil while it acts on the page's own mode.
    /// With one known board the button is its own confirmation, so it
    /// carries no ellipsis.
    func switchTitle(for page: ContentPage) -> String? {
        guard !relation(for: page).switching.isEmpty else { return nil }
        return ModeSwitchText.switchTitle(page, asks: knownBoardCount > 1)
    }

    /// A connected board in scope has not said what it is doing yet. The
    /// page's main action waits for it.
    func isReading(for page: ContentPage) -> Bool {
        relation(for: page).summary == .reading
    }
}

/// What the boards in scope are doing when that is not this page's mode:
/// the fact, that nothing of this page has been sent to them, and the
/// page's own main action under its explicit "switch" title. Looking at the
/// card sends nothing; only its button does, after the confirmation.
///
/// A section of the page's controls, placed first. Absent while every
/// board in scope is in the page's mode.
struct BoardStateCard: View {
    let page: ContentPage
    /// Whether the page's main action can run now (something to send, not
    /// already sending).
    var isEnabled = true
    /// The page's main action, the same one its main button runs.
    let action: () -> Void

    @Environment(PageScope.self) private var scope: PageScope?
    @Environment(AppRouter.self) private var router: AppRouter?

    var body: some View {
        if let scope {
            let boards = scope.boards
            let others = boards.filter { PageRelation.access(to: $0.mode, from: page).asksFirst }
            let unread = boards.filter { $0.mode == .unknown }
            if !others.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(fact(others: others, all: boards), systemImage: "info.circle")
                            .font(.subheadline.weight(.semibold))
                        Text(others.count == 1 ? "本页的内容还没有发送到它。" : "本页的内容还没有发送到它们。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button(scope.switchTitle(for: page) ?? "", action: action)
                            .buttonStyle(.borderedProminent)
                            .disabled(!isEnabled || !unread.isEmpty)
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
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("board.stateCard")
                }
            } else if let board = unread.first {
                Section {
                    Label("正在读取 \(board.name) 的状态…", systemImage: "hourglass")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("board.stateCard")
                }
            }
        }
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
