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
    /// A page that is not on screen has no reader to hold the lines for.
    @State private var isOnScreen = false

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
        .onAppear { isOnScreen = true }
        .onDisappear { isOnScreen = false }
        // The page has no scroll anchoring of its own: rows removed above a
        // reader who scrolled up would move what they are reading.
        .onChange(of: isOnScreen && !isAtNewest, initial: true) { _, holds in
            store.isHoldingPosition = holds
        }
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
    @State private var isPickingBoard = false
    /// Two caption lines, so a status arriving does not move the lines below
    /// and a longer one still shows in full.
    @ScaledMetric(relativeTo: .caption) private var statusSlotHeight: CGFloat = 32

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

            // Wraps instead of scrolling sideways: on a phone, or in a
            // narrow column, the last controls would sit off-screen with
            // nothing to show for it, and the firmware log is one of them.
            WrappingRow(spacing: 8) {
                ForEach(DebugLogLevel.allCases.reversed()) { level in
                    Toggle(level.label, isOn: shows(level))
                        .accessibilityIdentifier("debugLog.level.\(level.letter)")
                }
                filterMenu
                // Always there, so a second board does not rewrap the bar.
                boardFilter.disabled(store.boards.count <= 1)
                Toggle("固件日志", systemImage: "dot.radiowaves.left.and.right", isOn: firmwareLog)
                    .accessibilityIdentifier("debugLog.firmware")
            }
            .toggleStyle(.button)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .lineLimit(1)

            // A reserved slot: a status arriving does not move the lines below.
            Text(status ?? " ")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: statusSlotHeight, alignment: .topLeading)
                .accessibilityIdentifier(status == nil ? "debugLog.statusSlot" : "debugLog.status")
                .accessibilityHidden(status == nil)
        }
        .modifier(SettingsInsetPadding())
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
            // Headings only while there are two groups to tell apart.
            if store.tags.isEmpty {
                sourcePicker
            } else {
                Section("来源") { sourcePicker }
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

    private var sourcePicker: some View {
        Picker("来源", selection: $store.filter.source) {
            Text("全部").tag(nil as DebugLogSource?)
            ForEach(DebugLogSource.allCases) { source in
                Text(source.label).tag(source as DebugLogSource?)
            }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }

    /// The log's own choice of board: it changes neither the board the other
    /// pages control nor the one Settings is configuring. Boards come and go,
    /// so they are picked from a list like the config board, not a menu.
    private var boardFilter: some View {
        Button { isPickingBoard = true } label: {
            if let board = store.boards.first(where: { $0.id == store.filter.boardID }) {
                Text(verbatim: board.name)
            } else {
                Text("全部璃奈板")
            }
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("debugLog.board")
        .popover(isPresented: $isPickingBoard) {
            List {
                TargetRow(title: String(localized: "全部璃奈板"), isSelected: store.filter.boardID == nil) {
                    store.filter.boardID = nil
                    isPickingBoard = false
                }
                .accessibilityIdentifier("debugLog.board.all")
                ForEach(store.boards) { board in
                    TargetRow(title: board.name, isSelected: store.filter.boardID == board.id) {
                        store.filter.boardID = board.id
                        isPickingBoard = false
                    }
                    .accessibilityIdentifier("debugLog.board.\(board.id)")
                }
            }
            // The filter row's small controls are not the list's size.
            .controlSize(.regular)
            .frame(minWidth: 260, minHeight: 240)
            .presentationCompactAdaptation(.popover)
        }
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

/// Lays its views out left to right and starts a new row when the next one
/// does not fit.
private struct WrappingRow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = rows(of: subviews, width: proposal.width ?? .infinity)
        return CGSize(width: rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(of: subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                // No wider than the row: a long board name is cut short, not
                // pushed past the edge.
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                                      proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(of subviews: Subviews, width: CGFloat) -> [Row] {
        var rows = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            var row = rows[rows.count - 1]
            if !row.indices.isEmpty, row.width + spacing + size.width > width {
                rows.append(Row())
                row = Row()
            }
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows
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
