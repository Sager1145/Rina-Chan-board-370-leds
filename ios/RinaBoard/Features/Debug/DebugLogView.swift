import SwiftUI

/// "日志" category: one log for the app and every board, full height, with
/// its controls fixed above the lines.
///
/// The controls sit in the page, not in the navigation bar: beside the
/// category list Settings hides the bar, and the page must be the same there.
struct DebugLogView: View {
    @Bindable var store: DebugLogStore

    /// Rows opened to their full text.
    @State private var expanded: Set<Int> = []
    /// Whether the newest line is on screen. New lines only pull the page
    /// down while it is: a reader who scrolled up is left where they are.
    @State private var isAtNewest = true

    private static let newestID = "debugLog.newest"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Lazy, with ids that never change and new lines at the end:
                // a full buffer builds only the rows on screen, and a flush
                // moves none of them.
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(store.visible) { entry in
                        DebugLogRow(entry: entry, isExpanded: expanded.contains(entry.id)) {
                            if expanded.remove(entry.id) == nil { expanded.insert(entry.id) }
                        }
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Self.newestID)
                        .onAppear { isAtNewest = true }
                        .onDisappear { isAtNewest = false }
                }
            }
            // Opens on the newest line; a short log still starts at the top.
            .onAppear { proxy.scrollTo(Self.newestID, anchor: .bottom) }
            .onChange(of: store.visible.last?.id) {
                if isAtNewest { proxy.scrollTo(Self.newestID, anchor: .bottom) }
            }
            .overlay {
                if store.visible.isEmpty {
                    if store.entries.isEmpty {
                        ContentUnavailableView("还没有日志", systemImage: "list.bullet.rectangle")
                    } else {
                        ContentUnavailableView("没有匹配的日志", systemImage: "text.magnifyingglass")
                    }
                }
            }
            // Above the Control Center card, like the newest line itself.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !isAtNewest, !store.visible.isEmpty {
                    Button("回到最新", systemImage: "arrow.down") {
                        proxy.scrollTo(Self.newestID, anchor: .bottom)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .padding(.bottom, 8)
                    .accessibilityIdentifier("debugLog.backToNewest")
                }
            }
            .modifier(ControlCenterCardClearance())
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            DebugLogControls(store: store)
        }
        .rinaScrollBackground()
        .navigationTitle(SettingsCategory.log.title)
        .navigationBarTitleDisplayMode(.inline)
        // Rows that left the buffer are not kept open by id.
        .onChange(of: store.visible.first?.id) { _, oldest in
            guard let oldest else { return expanded.removeAll() }
            if expanded.contains(where: { $0 < oldest }) { expanded = expanded.filter { $0 >= oldest } }
        }
    }
}

// MARK: - Row

/// One line, `HH:mm:ss.SSS  L  板名  tag  消息`, on one row until it is tapped.
private struct DebugLogRow: View {
    let entry: DebugLogEntry
    let isExpanded: Bool
    let toggle: () -> Void

    var body: some View {
        Text(entry.line)
            .font(.caption.monospaced())
            .foregroundStyle(entry.level == .debug ? .secondary : .primary)
            .lineLimit(isExpanded ? nil : 1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .padding(.vertical, 3)
            .overlay(alignment: .leading) {
                Rectangle().fill(tint).frame(width: 3)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            .contextMenu {
                Button("复制", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = DebugLogExporter.redact(entry.line)
                }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("debugLog.row")
    }

    private var tint: Color {
        switch entry.level {
        case .error: .red
        case .warn: .orange
        case .info: Color(.systemGray)
        case .debug: Color(.systemGray4)
        }
    }
}

// MARK: - Controls

/// Search, the filters and the log's actions, fixed above the lines.
private struct DebugLogControls: View {
    @Bindable var store: DebugLogStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                searchField
                Button(store.isPaused ? "继续" : "暂停", systemImage: store.isPaused ? "play.fill" : "pause.fill") {
                    store.isPaused.toggle()
                }
                .accessibilityIdentifier("debugLog.pause")
                Button("清空", systemImage: "trash") { store.clear() }
                    .accessibilityIdentifier("debugLog.clear")
                DebugLogShareMenu(store: store)
            }
            .labelStyle(.iconOnly)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(DebugLogLevel.allCases.reversed()) { level in
                        Toggle(level.label, isOn: shows(level))
                            .accessibilityIdentifier("debugLog.level.\(level.letter)")
                    }
                    filterMenu
                    if store.boards.count > 1 { boardMenu }
                    Toggle("固件日志", systemImage: "dot.radiowaves.left.and.right", isOn: firmwareLog)
                        .accessibilityIdentifier("debugLog.firmware")
                }
                .toggleStyle(.button)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }

            if let status {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("debugLog.status")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        // The lines scroll under the controls and must not show through.
        .background(.bar)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("搜索日志", text: $store.filter.search)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("debugLog.search")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.quaternary, in: .rect(cornerRadius: 10))
    }

    private func shows(_ level: DebugLogLevel) -> Binding<Bool> {
        Binding(get: { store.filter.levels.contains(level) },
                set: { shown in
                    if shown { store.filter.levels.insert(level) } else { store.filter.levels.remove(level) }
                })
    }

    private var firmwareLog: Binding<Bool> {
        Binding(get: { store.isFirmwareLogEnabled }, set: { store.setFirmwareLogEnabled($0) })
    }

    /// Source and tag. The tags are the ones the buffered lines carry.
    private var filterMenu: some View {
        Menu {
            Section("来源") {
                Picker("来源", selection: $store.filter.source) {
                    Text("全部").tag(nil as DebugLogSource?)
                    ForEach(DebugLogSource.allCases) { source in
                        Text(source.label).tag(source as DebugLogSource?)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            if !store.tags.isEmpty {
                Section("标签") {
                    Picker("标签", selection: $store.filter.tag) {
                        Text("全部").tag(nil as String?)
                        ForEach(store.tags, id: \.self) { tag in
                            Text(verbatim: tag).tag(tag as String?)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
        } label: {
            let isFiltering = store.filter.source != nil || store.filter.tag != nil
            Label("筛选", systemImage: isFiltering
                  ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("debugLog.filter")
    }

    /// The log's own choice of board: it changes neither the board the other
    /// pages control nor the one Settings is configuring.
    private var boardMenu: some View {
        Menu {
            Picker("璃奈板", selection: $store.filter.boardID) {
                Text("全部璃奈板").tag(nil as UUID?)
                ForEach(store.boards) { board in
                    Text(verbatim: board.name).tag(board.id as UUID?)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            if let board = store.boards.first(where: { $0.id == store.filter.boardID }) {
                Text(verbatim: board.name)
            } else {
                Text("全部璃奈板")
            }
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("debugLog.board")
    }

    /// What the page is doing that its lines do not show.
    private var status: String? {
        if store.isPaused {
            return String(format: NSLocalizedString("已暂停 · %lld 条新日志", comment: "log page paused, lines since"),
                          Int64(store.newWhilePaused))
        }
        guard store.isFirmwareLogEnabled else { return nil }
        if let failure = store.firmwareLogFailure {
            return String(format: NSLocalizedString("%@ · 固件日志不可用：%@", comment: "board name, firmware log failure"),
                          failure.board.name, failure.message)
        }
        let count = store.firmwareLogBoardCount
        guard count > 0 else {
            return String(localized: "璃奈板连接后开始接收固件日志。")
        }
        return String(format: NSLocalizedString("正在接收 %lld 块璃奈板的固件日志", comment: "boards streaming firmware logs"),
                      Int64(count))
    }
}

/// Copy and export. Its own view: it reads the whole buffer, which changes
/// with every flush, and the rest of the controls should not be rebuilt for
/// that.
private struct DebugLogShareMenu: View {
    let store: DebugLogStore

    var body: some View {
        Menu {
            Button("复制脱敏日志", systemImage: "doc.on.doc") {
                Task { UIPasteboard.general.string = await store.redactedText() }
            }
            ShareLink(item: RedactedLogFile(entries: store.entries),
                      preview: SharePreview(Text("璃奈板日志"))) {
                Label("导出脱敏 .log 文件", systemImage: "square.and.arrow.up")
            }
        } label: {
            Label("分享", systemImage: "square.and.arrow.up")
        }
        .disabled(store.entries.isEmpty)
        .accessibilityIdentifier("debugLog.share")
    }
}

// MARK: - Links

/// Tells the log which boards are connected, so their firmware lines are
/// taken whichever page is on screen, and ends the firmware log when the app
/// leaves the foreground.
struct DebugLogLinks: ViewModifier {
    let log: DebugLogStore
    let sessions: BoardSessionStore
    @Environment(\.scenePhase) private var scenePhase

    private var links: [DebugLogLink] {
        sessions.sessions.compactMap { session in
            guard session.connection.connectionState == .connected else { return nil }
            return DebugLogLink(
                board: DebugLogBoard(id: session.id, name: session.connection.deviceName ?? session.name),
                connection: session.connection)
        }
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: links.map { "\($0.key)-\($0.board.name)" }, initial: true) {
                log.updateLinks(links)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { log.setFirmwareLogEnabled(false) }
            }
    }
}
