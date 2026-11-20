import SwiftUI
import RinaCore

/// Settings tab (design guide §31–§35): a list of categories and the selected
/// category's page, with no LED preview.
///
/// Wide enough, the categories sit in a column beside the page; otherwise the
/// list pushes each page on a stack. Which one is decided from the width this
/// tab actually gets (`SettingsLayoutPolicy`), not from the device, so resizing
/// a window, rotating an iPad or switching a folding phone's screen crosses
/// between them. Everything that must survive that crossing — the route,
/// unsent input, the Debug workspace, open dialogs — lives in the app-scoped
/// `SettingsWorkspace`, and the dialogs are attached here, above both layouts,
/// so neither rebuild can dismiss them.
///
/// On iOS 17–25 the single-column list also carries the Control Center,
/// because those releases have no persistent system bottom surface to attach
/// it to and the guide forbids hand-building one (§2). On iOS 26+ it lives in
/// the tab bar accessory, and on the two-column iPad layout under every other
/// page's board preview; either way the entry is omitted rather than
/// duplicated (§33).
struct SettingsView: View {
    @Environment(SettingsWorkspace.self) private var workspace
    @Environment(SettingsBoardStore.self) private var settingsBoard
    @Environment(BoardGroupStore.self) private var groupStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.duoWorkspace) private var duoWorkspace
    @Environment(\.foldedDuo) private var foldedDuo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if targetEnvironment(macCatalyst)
    @Environment(\.macWindowWidth) private var windowWidth
    #endif

    private var layoutSizeClass: UserInterfaceSizeClass? {
        #if targetEnvironment(macCatalyst)
        // The band keeps a drag across the threshold from swapping layouts
        // on every point.
        windowWidth.map {
            SettingsColumnMetrics.macSizeClass(
                forWidth: $0, previous: workspace.layoutMode == .split ? .regular : .compact)
        } ?? horizontalSizeClass
        #else
        horizontalSizeClass
        #endif
    }

    var body: some View {
        GeometryReader { proxy in
            // Resolved in the same pass that measures, so the first frame is
            // already the right layout; `previous` carries the hysteresis.
            let mode = SettingsLayoutPolicy.resolve(
                width: proxy.size.width, horizontalSizeClass: layoutSizeClass,
                dynamicTypeSize: dynamicTypeSize, previous: workspace.layoutMode,
                duoWorkspace: duoWorkspace)
            Group {
                switch mode {
                case .split: SettingsSplitLayout()
                case .compact: SettingsStackLayout()
                }
            }
            // A Mac window changes layout only by being resized; fading two
            // whole layouts under the drag is what reads as flicker.
            .animation(duoWorkspace || foldedDuo || SettingsColumnMetrics.isMac
                       ? nil : .easeOut(duration: reduceMotion ? 0.15 : 0.25), value: mode)
            // Only a change of layout writes anything; a resize within one
            // layout is not a navigation, a reload or a reconnect.
            .onChange(of: mode, initial: true) { _, mode in
                if workspace.layoutMode != mode { workspace.layoutMode = mode }
            }
        }
        .onChange(of: ObjectIdentifier(settingsBoard.connection), initial: true) {
            workspace.boardChanged(to: settingsBoard.connection)
        }
        // The fallback after the config board was forgotten becomes the
        // stored choice.
        .onChange(of: settingsBoard.boards.map(\.id), initial: true) {
            settingsBoard.settle()
        }
        // The first-run default is only stored once a board is controlled,
        // which the launch reconnect decides after this view has mounted.
        .onChange(of: settingsBoard.controlledBoardID) {
            settingsBoard.settle()
        }
        .onChange(of: duoWorkspace || foldedDuo, initial: true) { _, isDuo in
            if isDuo { workspace.usesDuoMenuRouting = true }
        }
        .onChange(of: groupStore.groups.map(\.id)) { _, ids in
            if let id = workspace.editingGroupID, !ids.contains(id) { workspace.editingGroupID = nil }
        }
        .modifier(SettingsDialogs())
        .modifier(SettingsTitleVisibility())
    }
}

/// The page column's trailing content margin. Only the last column reaches the
/// native trailing bar, so with no third column the page reserves its inset;
/// the reservation shrinks to nothing in step with the third column's reveal,
/// so the content edge moves with the column instead of jumping.
private struct RevealedTrailingMargin: ViewModifier, Animatable {
    let margin: CGFloat
    let barInset: CGFloat
    var reveal: CGFloat
    // Animatable's requirement is nonisolated; ViewModifier makes the type main-actor.
    nonisolated var animatableData: CGFloat {
        get { reveal }
        set { reveal = newValue }
    }
    func body(content: Content) -> some View {
        content.contentMargins(.trailing, margin + barInset * (1 - reveal), for: .scrollContent)
    }
}

// MARK: - Layouts

/// The categories beside the selected page, on one backdrop with no
/// navigation bars. There is no board preview here, so the left column is
/// only the category list. All columns are equal width (`SettingsColumnLayout`):
/// two, or three while a sub-sub page is open and the width fits. The
/// category list is a native selection list, so the arrow keys move between
/// categories and step over the group headings.
private struct SettingsSplitLayout: View {
    @Environment(SettingsWorkspace.self) private var workspace
    @Environment(\.duoWorkspace) private var duoWorkspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The group the third column last showed, kept while it slides closed so
    /// the editor leaves with the column instead of vanishing from it.
    @State private var retainedEditorID: UUID?
    var body: some View {
        let shown = workspace.selection ?? workspace.lastVisited
        NavigationStack {
            GeometryReader { proxy in
                let activeDivision = division(in: proxy)
                // Where a sub-sub page lives depends on the width alone; the
                // third column opens only while one is open.
                let canSplitThree = activeDivision == nil && SettingsColumnLayout.fitsThreeColumns(
                    width: proxy.size.width, dynamicTypeSize: dynamicTypeSize, isDuo: duoWorkspace)
                let subSubOpen = shown == .groups && workspace.editingGroupID != nil
                let thirdOpen = canSplitThree && SettingsColumnLayout.resolve(
                    width: proxy.size.width, dynamicTypeSize: dynamicTypeSize, isDuo: duoWorkspace,
                    subSubOpen: subSubOpen).count == 3
                // One inset, on both sides of every column, so each fills its
                // column the same.
                let margin = SettingsColumnMetrics.columnMargin(isMac: SettingsColumnMetrics.isMac)
                let barInset = proxy.safeAreaInsets.trailing
                SettingsColumnPlacement(size: proxy.size, division: activeDivision,
                                        thirdReveal: thirdOpen ? 1 : 0) {
                    List(selection: shownCategory) {
                        SettingsCategoryRows(presentation: .selection)
                    }
                    .listStyle(.insetGrouped)
                    .listSectionSpacing(.compact)
                    .rinaScrollBackground()
                    .contentMargins(.top, 0, for: .scrollContent)
                    .contentMargins(.horizontal, margin, for: .scrollContent)
                    .accessibilityIdentifier("settings.sidebar")
                    .statusProbe("settingsSidebarColumn")

                    // Keep pushed editors in the detail column. Only the
                    // outer stack owns the window's control toolbar, so its
                    // safe content width is divided once, above all columns.
                    NavigationStack {
                        SettingsDetail(category: shown, isPassive: workspace.selection == nil,
                                       hidesBar: true, subSub: canSplitThree ? .listOnly : .inline)
                    }
                    .contentMargins(.leading, margin, for: .scrollContent)
                    // Scroll views extend beneath the native trailing bar; only
                    // the last column reaches it. Preserve its measured
                    // exclusion when setting margins.
                    .modifier(RevealedTrailingMargin(margin: margin, barInset: barInset,
                                                     reveal: thirdOpen ? 1 : 0))
                    .environment(\.boardControlCenterLauncher, nil)
                    .environment(\.settingsSidebarIsVisible, true)
                    .environment(\.settingsDetailMargin, margin)
                    .statusProbe("settingsDetailColumn")

                    // The sub-sub page, in a column that exists only while a
                    // page is open there. Always a child so it can grow in and
                    // out; closed it has no width and takes no touches.
                    NavigationStack {
                        SettingsDetail(category: shown, isPassive: workspace.selection == nil,
                                       hidesBar: true, subSub: .editorOnly,
                                       editorID: workspace.editingGroupID ?? retainedEditorID)
                    }
                    .contentMargins(.leading, margin, for: .scrollContent)
                    .contentMargins(.trailing, margin + barInset, for: .scrollContent)
                    .environment(\.boardControlCenterLauncher, nil)
                    .environment(\.settingsSidebarIsVisible, true)
                    .environment(\.settingsDetailMargin, margin)
                    .statusProbe("settingsSubSubColumn")
                    .clipped()
                    .opacity(thirdOpen ? 1 : 0)
                    .allowsHitTesting(thirdOpen)
                    .accessibilityHidden(!thirdOpen)
                }
                .transaction(value: proxy.size) { $0.animation = nil }
                .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: thirdOpen)
                .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: activeDivision != nil)
            }
            .modifier(FoldedControlCenterToolbar())
            .background { RinaAppBackdrop() }
            .environment(\.rinaBackdropIsShared, true)
        }
        .onChange(of: workspace.editingGroupID) { _, id in
            if let id { retainedEditorID = id }
        }
        .task(id: workspace.editingGroupID == nil) {
            // Closed: drop the retained editor once the column has slid shut.
            guard workspace.editingGroupID == nil else { return }
            try? await Task.sleep(for: .milliseconds(450))
            if !Task.isCancelled { retainedEditorID = nil }
        }
    }

    /// The page on screen is the selected row. The list clearing its
    /// selection is not a navigation: the page stays.
    private var shownCategory: Binding<SettingsCategory?> {
        Binding(get: { workspace.selection ?? workspace.lastVisited },
                set: {
                    // The page swaps inside a column that stays; a group
                    // editor the old page had pushed is dropped, not slid out.
                    guard let category = $0 else { return }
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { workspace.selection = category }
                })
    }

    private func division(in proxy: GeometryProxy) -> CGRect? {
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 27.1, *), duoWorkspace {
            return proxy.reservedRegions(kind: .division, options: .includeInactive)
                .first(where: \.isActive)?.frame
        }
        #endif
        return nil
    }

}

/// The category list, pushing the selected page.
private struct SettingsStackLayout: View {
    @Environment(SettingsWorkspace.self) private var workspace

    var body: some View {
        if workspace.usesDuoMenuRouting {
            NavigationStack {
                if let category = workspace.selection {
                    SettingsDetail(category: category, isPassive: false, hidesBar: false)
                } else {
                    categoryList(.buttons { workspace.selection = $0 })
                }
            }
        } else {
            NavigationStack(path: path) {
                categoryList(.links)
                    .navigationDestination(for: SettingsCategory.self) { category in
                        SettingsDetail(category: category, isPassive: false, hidesBar: false)
                    }
            }
        }
    }

    private func categoryList(_ presentation: SettingsCategoryRows.Presentation) -> some View {
        Form {
            SettingsCategoryRows(presentation: presentation)
        }
        .listSectionSpacing(.compact)
        .rinaScrollBackground()
        .modifier(FoldedControlCenterToolbar(hidesNavigationBar: false))
        .navigationTitle(Text(AppTab.settingsTitle))
        .toolbarTitleDisplayMode(.inline)
    }

    /// The stack is a projection of `selection`: one page deep, or the list.
    private var path: Binding<[SettingsCategory]> {
        Binding(get: { workspace.selection.map { [$0] } ?? [] },
                set: {
                    // Back on the list, nothing is open: a group the split
                    // layout was editing must not reopen with the next push.
                    if $0.isEmpty { workspace.editingGroupID = nil }
                    workspace.selection = $0.last
                })
    }
}

// MARK: - Categories

/// The category rows both layouts show, in one order.
private struct SettingsCategoryRows: View {
    enum Presentation {
        /// Links for the navigation stack the rows sit in.
        case links
        /// Buttons that open the page themselves (Duo menu routing).
        case buttons((SettingsCategory) -> Void)
        /// Rows of a `List(selection:)`, which opens the page.
        case selection
    }

    let presentation: Presentation

    @Environment(SettingsWorkspace.self) private var workspace
    @Environment(SettingsBoardStore.self) private var settingsBoard
    /// The controlled board, for the Control Center row's summary only.
    @Environment(BoardSessionStore.self) private var sessions
    private var connection: BoardConnection { sessions.active.connection }
    @Environment(BoardGroupStore.self) private var groupStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// Holds the Control Center's "控制对象" choice (BOARD_GROUP_SPEC.md
    /// §3), so the row that pushes it can show which one is active — on
    /// iOS 17–25 there is no tab-bar accessory to show it instead.
    @Environment(BoardSelectionStore.self) private var selectionStore

    private var controlCenterInSettings: Bool {
        ControlCenterPlacement.resolve(
            splitLayout: BoardPageColumns.isSplit(horizontalSizeClass)
        ) == .settingsLink
    }

    var body: some View {
        let categories = workspace.categories(controlCenterInSettings: controlCenterInSettings)
        ForEach(SettingsCategorySection.allCases, id: \.self) { section in
            let rows = categories.filter { $0.section == section }
            if !rows.isEmpty {
                Section {
                    // The row surface goes on the rows, never on the section:
                    // a heading must not be able to pick up a row's ground.
                    // The selected row of the selection list gets its own
                    // highlight as the row ground: a row ground is clipped to
                    // the rounded card, a native full-width bar is not.
                    Group {
                        // A row of its own, not the heading: it opens the
                        // list of boards these pages can be about.
                        if section == .thisBoard {
                            SettingsBoardPickerRow(inCategoryList: true).rinaTranslucentRows()
                        }
                        ForEach(rows) { category in
                            row(category).listRowBackground(rowGround(category))
                        }
                    }
                } header: {
                    if let title = section.title { Text(title).smallSectionHeading() }
                }
            }
        }
    }

    @ViewBuilder
    private func rowGround(_ category: SettingsCategory) -> some View {
        if case .selection = presentation, category == (workspace.selection ?? workspace.lastVisited) {
            Color.accentColor.opacity(0.28)
        } else {
            Color(.secondarySystemGroupedBackground).opacity(0.75)
        }
    }

    @ViewBuilder
    private func row(_ category: SettingsCategory) -> some View {
        let identifier = "settings.category.\(category.rawValue)"
        switch presentation {
        case .links:
            NavigationLink(value: category) { rowLabel(category) }
                .accessibilityIdentifier(identifier)
        case .buttons(let open):
            Button { open(category) } label: {
                rowLabel(category)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(identifier)
        case .selection:
            rowLabel(category)
                .tag(category)
                // One element that acts like the button it replaces, so
                // VoiceOver and the UI tests find the row as before.
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier(identifier)
        }
    }

    private func rowLabel(_ category: SettingsCategory) -> some View {
        HStack {
            Label(category.title, systemImage: category.systemImage)
            if let value = value(for: category) {
                Spacer()
                Text(value)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private func value(for category: SettingsCategory) -> String? {
        switch category {
        case .connection: connectionSummary
        case .controlCenter: controlTargetSummary
        default: nil
        }
    }

    /// How many boards are online. The page lists every board, so its row
    /// does not name one: the "正在设置" row says which board is configured.
    private var connectionSummary: String? {
        guard !settingsBoard.boards.isEmpty else { return nil }
        return String(format: NSLocalizedString("%lld 块在线", comment: "number of connected boards"),
                      Int64(settingsBoard.connected.count))
    }

    /// "单板 · <board>" / "多板组 · <name>" — the current 控制对象, shown as
    /// this row's secondary value since iOS 17–25 has no tab-bar accessory to
    /// show it instead (BOARD_GROUP_SPEC.md §3).
    private var controlTargetSummary: String {
        switch selectionStore.resolvedTarget {
        case .single:
            return String(format: NSLocalizedString("单板 · %@", comment: "single-board control target summary"), connection.deviceName ?? String(localized: "未连接"))
        case .group(let id):
            let name = groupStore.groups.first { $0.id == id }?.name ?? String(localized: "多板组")
            return String(format: NSLocalizedString("多板组 · %@", comment: "board-group control target summary"), name)
        }
    }
}

/// One category's page, the same view in both layouts.
private struct SettingsDetail: View {
    let category: SettingsCategory
    /// Shown without being opened — see `SettingsSplitLayout`.
    let isPassive: Bool
    /// Beside the category list the page needs no back button and the list
    /// names it, so the bar is only a blank band, as on the other tabs.
    /// Ordinary devices keep the groups toolbar; Duo keeps its actions in the menu.
    let hidesBar: Bool
    /// Where a page's sub-sub page shows: pushed or swapped inside this
    /// column, or split into the three-column layout's own columns.
    var subSub: SubSubPlacement = .inline
    /// The group the editor-only column shows: the open one, or the last one
    /// while the column slides closed.
    var editorID: UUID?
    enum SubSubPlacement { case inline, listOnly, editorOnly }
    @Environment(SettingsWorkspace.self) private var workspace
    @Environment(\.duoWorkspace) private var duoWorkspace
    @Environment(\.foldedDuo) private var foldedDuo
    private var hidesDetailBar: Bool {
        subSub == .editorOnly || hidesBar && SettingsColumnMetrics.hidesDetailBar(category: category, isDuo: duoWorkspace || foldedDuo,
                                                         isMac: SettingsColumnMetrics.isMac)
    }

    var body: some View {
        Group {
            // The third column shows only a page's sub-sub page. A page
            // without one leaves it empty: the same page is never drawn in
            // two columns (owner, J10b).
            if subSub == .editorOnly && !(category == .groups && editorID != nil) {
                Color.clear
            } else {
            switch category {
            case .controlCenter: BoardControlCenterView()
            case .connection: ConnectionView(workspace: workspace, isPassive: isPassive)
            case .groups:
                // F3: the editor replaces the list in place wherever the page sits
                // beside the category list. A pushed destination is promoted to
                // the outer stack and would cover the sidebar as well.
                if subSub == .editorOnly {
                    if category == .groups, let id = editorID {
                        BoardGroupEditorView(groupID: id, onReturn: { workspace.editingGroupID = nil })
                    } else {
                        Color.clear
                    }
                } else if subSub == .listOnly {
                    BoardGroupListView(editing: Bindable(workspace).editingGroupID, workspace: workspace,
                                       pushesEditor: false)
                } else if let id = workspace.editingGroupID, hidesBar || workspace.usesDuoMenuRouting || duoWorkspace || foldedDuo {
                    BoardGroupEditorView(groupID: id, onReturn: { workspace.editingGroupID = nil })
                } else {
                    BoardGroupListView(editing: Bindable(workspace).editingGroupID, workspace: workspace)
                }
            case .board: BoardSettingsView(isPassive: isPassive)
            case .network: BoardNetworkSettingsView(workspace: workspace)
            case .application: ApplicationSettingsView()
            case .debug: DebugView(workspace: workspace, isPassive: isPassive)
            case .about: AboutView()
            case .log: DebugLogView(store: workspace.log)
            }
            }
        }
        // `.contain` keeps the page's own identifiers; a bare identifier on
        // a container would be stamped onto every element inside it.
        // In the detail column the bar row above a large title is empty too.
        .toolbarTitleDisplayMode(.inline)
        .modifier(SettingsTitleVisibility())
        .modifier(FoldedControlCenterToolbar(hidesNavigationBar: hidesDetailBar))
        .modifier(BarlessTopMargin(isEnabled: hidesDetailBar))
        .navigationBarBackButtonHidden(foldedDuo)
        .safeAreaInset(edge: .top, spacing: 0) {
            if foldedDuo {
                Button {
                    workspace.editingGroupID = nil
                    workspace.selection = nil
                } label: {
                    Label("设置", systemImage: "chevron.left")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .accessibilityIdentifier("settings.returnToMenu")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(subSub == .editorOnly
                                 ? "settings.subsub" : "settings.detail.\(category.rawValue)")
    }
}

/// Keeps the end of a scroll view clear of the collapsed Control Center card
/// that lies over the bottom of the tab. The card reserves that space
/// itself, but from outside the tab's navigation stack, which does not pass
/// it on to the pages inside: the last row would rest under the card.
struct ControlCenterCardClearance: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.duoWorkspace) private var duoWorkspace
    @Environment(\.foldedDuo) private var foldedDuo

    private var height: CGFloat {
        let placement = ControlCenterPlacement.resolve(
            splitLayout: BoardPageColumns.isSplit(horizontalSizeClass, duoWorkspace: duoWorkspace),
            foldedDuo: foldedDuo)
        return CGFloat(NoticeLayoutRules.bottomInset(
            cardIsFloating: placement == .menuCard,
            cardHeight: Double(ControlCenterCardStop.collapsed.height(in: .infinity))))
    }

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            Color.clear.frame(height: height)
        }
    }
}

/// Retain native controls and navigation while omitting menu titles on Duo.
private struct SettingsTitleVisibility: ViewModifier {
    @Environment(\.duoWorkspace) private var duoWorkspace
    @Environment(\.foldedDuo) private var foldedDuo

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), duoWorkspace || foldedDuo {
            content.toolbar(removing: .title)
        } else {
            content
        }
    }
}

/// No navigation bar, so the list's default top margin only pushes the page
/// away from the tab bar — the other tabs drop it the same way.
private struct BarlessTopMargin: ViewModifier {
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if isEnabled {
            content.contentMargins(.top, 0, for: .scrollContent)
        } else {
            content
        }
    }
}

// MARK: - Dialogs

/// Every sheet and confirmation the Settings pages open, attached above the
/// layout switch so a resize that rebuilds the page leaves them up.
///
/// Whatever a board cannot take back is confirmed the same way: a
/// confirmation dialog whose title names the board it reaches.
private struct SettingsDialogs: ViewModifier {
    @Environment(SettingsWorkspace.self) private var workspace
    @Environment(BoardRuntimeStore.self) private var runtimes
    @Environment(SettingsBoardStore.self) private var settingsBoard
    @Environment(BoardStore.self) private var boardStore
    @Environment(BoardGroupStore.self) private var groupStore

    /// Every dialog here acts on the config board, whatever the other pages
    /// control.
    private var connection: BoardConnection { settingsBoard.connection }

    func body(content: Content) -> some View {
        @Bindable var workspace = workspace
        let debug = workspace.debug
        content
            .sheet(isPresented: $workspace.isAddingBoard) {
                AddBoardSheet(workspace: workspace)
            }
            .errorAlert(workspace.closedAddBoardConnectionError)
            .sheet(item: $workspace.networkForPassword) { network in
                ConnectionPasswordSheet(network: network, workspace: workspace, connection: connection)
            }
            // Any page: an action that takes the config board's output while
            // it is busy says what it will stop.
            .confirmationDialog(title(NSLocalizedString("接管「%@」的输出？", comment: "take over a busy board's output confirmation, board name")),
                                isPresented: Binding(get: { workspace.pendingTakeover != nil },
                                                     set: { if !$0 { workspace.cancelTakeover() } }),
                                titleVisibility: .visible) {
                Button("继续", role: .destructive) { workspace.confirmTakeover() }
                Button("取消", role: .cancel) { workspace.cancelTakeover() }
            } message: {
                if let pending = workspace.pendingTakeover {
                    if pending.leavesStitch {
                        Text("它\(pending.activity)。继续后它退出这次播放，画面会缺少这一块；拼接里的其他面板继续播放。")
                    } else {
                        Text("它\(pending.activity)。继续后会打断它，原来的内容会停止。其他面板不受影响。")
                    }
                }
            }
            // Any page: a disconnect, a change of link or of Wi-Fi on a board
            // that plays in a stitch takes its slot out of the picture.
            .stitchBreakDialog(workspace, shownBy: .page)
            // Board page.
            .confirmationDialog(title(NSLocalizedString("重启「%@」？", comment: "reboot confirmation, board name")),
                                isPresented: $workspace.confirmBoardReboot, titleVisibility: .visible) {
                Button("重启", role: .destructive) { rebootBoard() }
                Button("取消", role: .cancel) {}
            } message: {
                if SettingsWorkspace.isPlayingStitchMember(runtimes.runtime(on: connection).mode) {
                    Text("这块璃奈板是正在播放的拼接的一员。重启后它退出这次播放，画面会缺少这一块；拼接里的其他璃奈板继续播放。")
                } else {
                    Text("只有这块璃奈板会断开连接并重新启动，其他璃奈板不受影响。")
                }
            }
            .errorAlert($workspace.boardMaintenanceError)
            .confirmationDialog(title(NSLocalizedString("清空「%@」的用户表情？", comment: "clear user faces confirmation, board name")),
                                isPresented: $workspace.confirmBoardClearFaces, titleVisibility: .visible) {
                Button("清空用户表情", role: .destructive) { clearBoardFaces() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这块璃奈板上所有非默认表情都会被删除，且不可撤销。") + takeoverNote
            }
            .confirmationDialog(title(NSLocalizedString("恢复「%@」的默认名称？", comment: "restore default name confirmation, board name")),
                                isPresented: $workspace.confirmBoardRestoreName, titleVisibility: .visible) {
                Button("恢复默认名称", role: .destructive) { restoreBoardName() }
                Button("取消", role: .cancel) {}
            }
            // Network page.
            .confirmationDialog(title(NSLocalizedString("让「%@」忘记家庭 Wi-Fi？", comment: "forget home Wi-Fi confirmation, board name")),
                                isPresented: $workspace.confirmForgetNetwork, titleVisibility: .visible) {
                Button("忘记网络", role: .destructive) { forgetNetwork() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("这块璃奈板会删除已保存的家庭 Wi-Fi 名称和密码。")
            }
            // Debug page.
            .confirmationDialog(title(NSLocalizedString("向「%@」发送全亮图案？", comment: "all-on test pattern confirmation, board name")),
                                isPresented: $workspace.confirmDebugAllOn, titleVisibility: .visible) {
                Button("发送全亮", role: .destructive) {
                    Task { [connection = self.connection] in await debug.sendPattern(.allOn, connection: connection) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("全亮会点亮全部 370 颗 LED，估算功耗可能超过 40 W。") + takeoverNote
            }
            .confirmationDialog(title(NSLocalizedString("重置「%@」的最低电压？", comment: "reset minimum battery voltage confirmation, board name")),
                                isPresented: $workspace.confirmDebugResetMin, titleVisibility: .visible) {
                Button("重置", role: .destructive) {
                    Task { [connection = self.connection] in await debug.runCommand(.resetBatteryMin, connection: connection) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                takeoverNote
            }
            .confirmationDialog(title(NSLocalizedString("重置「%@」的最高电压？", comment: "reset maximum battery voltage confirmation, board name")),
                                isPresented: $workspace.confirmDebugResetMax, titleVisibility: .visible) {
                Button("重置", role: .destructive) {
                    Task { [connection = self.connection] in await debug.runCommand(.resetBatteryMax, connection: connection) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                takeoverNote
            }
            .confirmationDialog(title(NSLocalizedString("向「%@」发送此指令？", comment: "destructive terminal command confirmation, board name")),
                                isPresented: $workspace.confirmDebugMonitorSend, titleVisibility: .visible) {
                Button("发送指令", role: .destructive) {
                    // The confirmation covers the text on screen: the model
                    // drops it as soon as the input changes.
                    debug.monitorDestructiveConfirmed = true
                    Task { [connection = self.connection] in await debug.sendMonitorCommand(connection: connection) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text(verbatim: debug.monitorInput.trimmingCharacters(in: .whitespacesAndNewlines)) + takeoverNote
            }
    }

    /// A dialog title with the config board's name in it: each of these
    /// reaches that board only, whatever the Control Center's target is.
    private func title(_ format: String) -> String {
        String(format: format, boardName)
    }

    /// What these confirmed actions would stop, when the config board is
    /// busy. The config board is picked apart from the scope, so it may be
    /// playing a stitched scroll; the user confirms with that in view.
    private var takeoverNote: Text {
        let mode = runtimes.runtime(on: connection).mode
        guard SettingsWorkspace.stopsActivity(mode) else { return Text(verbatim: "") }
        return Text(verbatim: "\n") + Text("这块璃奈板\(ModeSwitchText.activity(mode))，继续会打断它。")
    }

    private var boardName: String { settingsBoard.current?.name ?? String(localized: "此璃奈板") }

    private func clearBoardFaces() {
        // Captured now: the config board can change while the command is out.
        let connection = connection
        let boardName = boardName
        Task { await workspace.clearBoardUserFaces(connection: connection, boardName: boardName) }
    }

    private func restoreBoardName() {
        guard let session = settingsBoard.current?.session else { return }
        workspace.connection.boardNameInput = ""
        workspace.renameBoard(session, boardStore: boardStore, groupStore: groupStore)
    }

    private func forgetNetwork() {
        // Captured now: the config board can change while the command is out.
        let connection = connection
        workspace.run(from: .network) { [viewModel = workspace.connection] in
            await viewModel.forgetNetwork(connection: connection)
        }
    }

    private func rebootBoard() {
        // Captured now: the config board can change while the command is out.
        let connection = connection
        Task {
            do {
                _ = try await connection.command(.reboot)
            } catch {
                // The firmware acknowledges `reboot` and only reboots
                // 200 ms later, so a failure here means the command
                // never arrived rather than "it rebooted, link gone".
                workspace.boardMaintenanceError = String(
                    format: NSLocalizedString("重启命令未送达：%@",
                                              comment: "reboot command failed to reach the board"),
                    RinaErrorText.message(for: error)
                )
            }
        }
    }
}

// The board named is the one the action was started for: a row of the
// 连接 list can be a board other than the config board.
extension SettingsWorkspace.PendingStitchBreak {
    var title: String {
        switch action {
        case .disconnect:
            String(format: NSLocalizedString("断开「%@」？", comment: "disconnect a stitch member confirmation, board name"),
                   boardName)
        case .switchLink, .changeWiFi:
            String(format: NSLocalizedString("「%@」正在拼接播放", comment: "a stitch member's link change confirmation, board name"),
                   boardName)
        }
    }

    var confirmTitle: LocalizedStringKey { action == .disconnect ? "断开" : "继续" }

    var message: String {
        let group = groupName ?? String(localized: "这个拼接")
        switch action {
        case .disconnect:
            return String(format: NSLocalizedString("它是「%@」的一部分。断开后拼接画面会缺少这一块，其余面板继续播放；重新连接后会自动回到同步。",
                                                    comment: "disconnect a stitch member, group name"), group)
        case .switchLink:
            return String(format: NSLocalizedString("切换连接方式会让它暂时离开「%@」的拼接画面，完成后自动回到同步。",
                                                    comment: "switch a stitch member's link, group name"), group)
        case .changeWiFi:
            return String(format: NSLocalizedString("更改 Wi-Fi 会让它暂时离开「%@」的拼接画面，完成后自动回到同步。",
                                                    comment: "change a stitch member's Wi-Fi, group name"), group)
        }
    }
}

extension View {
    /// The stitch question, raised by the view that is on top.
    func stitchBreakDialog(_ workspace: SettingsWorkspace,
                           shownBy presenter: SettingsWorkspace.StitchBreakPresenter) -> some View {
        let pending = workspace.pendingStitchBreak(shownBy: presenter)
        return confirmationDialog(pending?.title ?? "", isPresented: Binding(
            get: { workspace.pendingStitchBreak(shownBy: presenter) != nil },
            set: { if !$0 { workspace.cancelStitchBreak() } }), titleVisibility: .visible) {
            Button(pending?.confirmTitle ?? "继续", role: .destructive) { workspace.confirmStitchBreak() }
            Button("取消", role: .cancel) { workspace.cancelStitchBreak() }
        } message: {
            if let pending { Text(pending.message) }
        }
    }
}
