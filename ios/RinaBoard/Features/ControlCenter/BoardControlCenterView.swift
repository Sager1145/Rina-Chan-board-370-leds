import SwiftUI
import RinaCore

/// One physical board in the control-target menu. Saved records that resolve
/// to the same retained session share a row, matching `ConnectionView`.
struct ControlTargetBoardRow: Identifiable {
    let id: String
    var records: [KnownBoard]
    let sessionID: UUID?

    var preferredBoard: KnownBoard { records[0] }
}

enum ControlTargetBoardRows {
    static func make(
        boards: [KnownBoard],
        sessionIDForBoard: (String) -> UUID?
    ) -> [ControlTargetBoardRow] {
        var rows: [ControlTargetBoardRow] = []
        var rowForSession: [UUID: Int] = [:]
        for board in boards {
            let sessionID = sessionIDForBoard(board.id)
            if let sessionID, let index = rowForSession[sessionID] {
                rows[index].records.append(board)
                continue
            }
            if let sessionID { rowForSession[sessionID] = rows.count }
            rows.append(ControlTargetBoardRow(id: board.id, records: [board], sessionID: sessionID))
        }
        return rows
    }

    static func selectedRowID(
        in rows: [ControlTargetBoardRow],
        activeSessionID: UUID?,
        currentBoardID: String?
    ) -> String? {
        if let activeSessionID,
           let row = rows.first(where: { $0.sessionID == activeSessionID }) {
            return row.id
        }
        guard let currentBoardID else { return nil }
        return rows.first { row in row.records.contains { $0.id == currentBoardID } }?.id
    }
}

/// The global Control Center (design guide §5–§11).
///
/// Board-wide state only: status, brightness, previous/next, auto mode,
/// colour. Saving and the saved-face list live on the Control tab. It never
/// keeps its own copy of canonical board state —
/// everything is read from `BoardConnection` and `BoardControlCenterModel`,
/// so a change made here is immediately visible on every tab (§51).
///
/// The same view is used for all three presentations: as the expanded sheet
/// behind the iOS 26 tab-bar accessory, as a pushed screen under Settings on
/// earlier releases, and — with `isEmbedded` — as a block of sections inside
/// another page's list, which is where the two-column iPad layout puts it
/// (under every page's board preview, `BoardSplitPage`).
struct BoardControlCenterView: View {
    @Environment(BoardConnection.self) private var connection
    @Environment(AppRouter.self) private var router
    @Environment(BoardControlCenterModel.self) private var model
    @Environment(FaceLibraryModel.self) private var faceLibrary
    @Environment(BoardStore.self) private var boardStore
    @Environment(BoardSessionStore.self) private var sessions
    @Environment(BoardGroupStore.self) private var groupStore
    @Environment(BoardGroupPlayback.self) private var groupCoordinator
    @Environment(SyncedAutoCycle.self) private var groupAutoCycler
    @Environment(PeerSettingsDispatcher.self) private var peerSettings
    @Environment(BoardRuntimeStore.self) private var runtimes: BoardRuntimeStore?
    /// Optional, like every object a preview or a test host may leave out.
    @Environment(ConfirmationPresenter.self) private var confirmations: ConfirmationPresenter?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.controlCenterSharesPageList) private var sharesPageList
    /// Shared with the menu-bar "面板" menu, so both change the target alike.
    @Environment(ControlTargetSwitcher.self) private var switcher

    /// Which board(s) the sections below act on (BOARD_GROUP_SPEC.md §3's
    /// "控制对象" menu).
    @Environment(BoardSelectionStore.self) private var selectionStore
    /// This copy's identity, for hosting its own group sheets when it is a
    /// sheet itself. The embedded copies ride a lazy list row, so the root
    /// view hosts theirs (`AppRouter.windowSheetHost`).
    @State private var copyID = UUID()
    private var sheetHostID: UUID { Self.sheetHostID(isEmbedded: isEmbedded, copyID: copyID) }

    /// The embedded copies ride a lazy list row, so the root view hosts their
    /// sheets; a copy that is a sheet itself hosts its own.
    static func sheetHostID(isEmbedded: Bool, copyID: UUID) -> UUID {
        isEmbedded ? AppRouter.windowSheetHost : copyID
    }

    private func presentGroupSheet(manage: Bool = false, newGroup: BoardGroup? = nil, editing: UUID? = nil) {
        router.presentGroupSheet(host: sheetHostID, manage: manage, newGroup: newGroup, editing: editing)
    }

    /// Non-nil in a sheet or page menu, so it can offer a Done button.
    var onDismiss: (() -> Void)?
    var usesAppBackground = false

    /// True when the sections are dropped straight into another page's list
    /// instead of owning one. An embedded panel brings no list, no navigation
    /// title and no background of its own — the page around it supplies all
    /// three — and it is never a sheet, so it never has a Done button.
    var isEmbedded = false

    @AppStorage(AppSettingsKey.hapticsEnabled) private var hapticsEnabled = true

    /// Bumped by the transport row's own taps. Board-driven state changes must
    /// not buzz the phone — only the user's presses do (§42).
    @State private var controlTicks = 0

    /// Mirrored into the model so board status cannot replace a hex value
    /// that is still being typed.
    @FocusState private var hexFieldFocused: Bool

    private var isConnected: Bool { connection.connectionState == .connected }
    /// The mode row and prev/next go to the whole scope, so they work while
    /// any one of its boards is connected.
    private var outputControlsAvailable: Bool { connection.arbiter.anyConnected(around: connection) }

    /// Brightness, colour and auto interval go to every selected board, so
    /// they work while any one of them is connected.
    private var settingsAvailable: Bool { peerSettings.isAvailable }

    /// True while the mode row and prev/next act on several boards at once:
    /// a group is targeted and the board shown is one of its members. H1: a
    /// group can be the "控制对象" while the board shown is not one of its
    /// members (an implicit, non-explicit navigation away), in which case
    /// they act on that board alone, through the ordinary single-board path.
    private var groupControlSynced: Bool {
        groupAutoCycler.isSynced(around: connection)
    }

    /// The mode row's displayed auto/manual state. A board the synced cycle
    /// runs on reads `SyncedAutoCycle.isCycling` instead of its own firmware
    /// `renderer.mode` — the boards never leave `manual` while the synced
    /// cycle runs (BOARD_GROUP_SPEC.md §3 addendum).
    private var isAutoModeOn: Bool {
        groupAutoCycler.isCycling(around: connection) || (!groupControlSynced && model.isAutoMode(status: connection.status))
    }

    /// Routes the mode toggle to the synced cycle while several boards are
    /// controlled, instead of sending each `set_mode auto` and leaving them
    /// on their own independent, unsynced firmware auto timers. Falls back
    /// to the ordinary single-board path otherwise (H1).
    ///
    /// The mode control is an explicit output action on every page: over
    /// boards that are not showing faces it asks before switching them.
    private func toggleAutoMode() async {
        model.requestAutoToggle(isOn: isAutoModeOn, connection: connection, groupSynced: groupControlSynced,
                                cycler: groupAutoCycler, confirmations: confirmations)
    }

    /// Routes prev/next to the synced cycle's own index while several
    /// boards are controlled, so every one receives the identical frame. Falls back to the ordinary single-board path otherwise (H1).
    /// Like the mode control, it asks before taking boards out of another mode.
    private func stepFace(direction: Int) async {
        confirmations.request(.stepFace) {
            Task { await model.step(face: direction, connection: connection, groupSynced: groupControlSynced, cycler: groupAutoCycler) }
        }
    }

    private var canDisconnect: Bool {
        switch connection.connectionState {
        case .connected, .connecting, .reconnecting: return true
        case .disconnected, .failed: return false
        }
    }

    /// Read through the store rather than injected: `any BLEConnecting` cannot
    /// go in the environment (`@Environment(T.self)` needs a concrete
    /// observable type).
    private var bleTransport: any BLEConnecting { sessions.active.bleTransport }

    @ViewBuilder
    var body: some View {
        content
    }

    /// Playback moved to the Text tab: take down every sheet above it, this
    /// panel's own included.
    private func closeForPlayback() {
        onDismiss?()
    }

    @ViewBuilder
    private var content: some View {
        if isEmbedded {
            // The lifecycle (sheets, alert, tasks) rides the status
            // section's first row — see `statusSection`. It cannot sit on a
            // `Section`: a modifier there is applied to every row in it, so
            // each row carried its own copy of the four group sheets, and a
            // sheet presented by one copy was dismissed by the others the
            // moment it appeared (管理多板组… etc. closed on open).
            Group {
                statusSection
                groupControlSection
                brightnessSection
                modeSection
                colorSection
            }
        } else {
            ownList
        }
    }

    /// The current control target; a group deleted since reads back as
    /// `.single`.
    private var controlTarget: ControlTarget { selectionStore.resolvedTarget }

    private var targetedGroup: BoardGroup? {
        guard case .group(let id) = controlTarget else { return nil }
        return groupStore.groups.first { $0.id == id }
    }

    private var ownList: some View {
        List {
            Group {
                statusSection
                groupControlSection
                brightnessSection
                modeSection
                colorSection
            }
            .rinaTranslucentRows(onDismiss == nil || usesAppBackground)
        }
        .groupSheetsHost(id: sheetHostID, onPlayed: closeForPlayback)
        .listSectionSpacing(.compact)
        // Pushed from Settings before iOS 26; with `onDismiss` it is the
        // tab-bar accessory's sheet, which keeps its presentation background.
        .rinaScrollBackground(onDismiss == nil || usesAppBackground)
        .errorAlert(errorMessage)
        .navigationTitle("面板控制")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onDismiss {
                MenuToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: onDismiss)
                }
            }
        }
        .task { await loadPanelContents() }
        // Leaving the panel ends the numbers it may have asked for. On the
        // list, not on a row: a row also disappears by scrolling away.
        .onDisappear {
            if let group = targetedGroup { groupCoordinator.hideNumbers(for: group.id) }
        }
        .task {
            // See ConnectionView: refresh the cache whenever this surface
            // (re)appears rather than trusting a possibly stale join.
            await HotspotJoiner.revalidateLastJoinedSSID()
        }
    }

    private func loadPanelContents() async {
        model.loadDefaultsIfNeeded()
        if faceLibrary.faceDocument.faces.isEmpty {
            await faceLibrary.reload(connection: connection)
        }
    }

    // MARK: §7.1 Board summary

    private var statusSection: some View {
        Section {
            if isEmbedded {
                // The one row that hosts the embedded panel's lifecycle:
                // exactly one copy of each sheet, alert and task (`content`).
                controlTargetRow
                    .errorAlert(errorMessage)
                    .task { await loadPanelContents() }
                    .task { await HotspotJoiner.revalidateLastJoinedSSID() }
            } else {
                controlTargetRow
            }
            // The mode is stated once per window: on the narrow Mac's one list
            // the page's card above carries the mode row, and beside the 表情
            // page its own card carries the notice about the page's buttons.
            // The warning that the buttons below switch the board stays here
            // on every other page.
            BoardModeLine(page: .control, noticeForActions: !(isEmbedded && router.selectedTab == .control),
                          namesBoard: false, showsModeRow: !sharesPageList, probeName: "controlCenterModeLine")
            if let group = targetedGroup {
                // Group mode: one row per member (name, connection
                // state + a per-member "连接" retry, battery) replaces the
                // single-board connection/battery rows below — never both
                // (user requirement: "需要显示多条电池信息，连接信息").
                GroupMemberStatusList(group: group)
            } else {
                LabeledContent("连接状态") {
                    // State is never communicated by colour alone (§7, §41).
                    HStack(spacing: 10) {
                        // The greeting after a connection ("已连接到璃奈板",
                        // "已重新连接") is this row's own text for its few
                        // seconds, not a row that comes and goes under it (N1).
                        Label(isConnected ? model.connectionGreeting ?? connectionStateText : connectionStateText,
                              systemImage: connectionStateSymbol)
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(connectionStateTint)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        // Also stops a connect or reconnect loop in progress:
                        // `disconnect()` cancels the retry task too.
                        if canDisconnect {
                            Button(isConnected ? "断开" : "取消", role: .destructive) {
                                connection.disconnect(userInitiated: true)
                            }
                            .buttonStyle(.borderless)
                            .fixedSize()
                            .accessibilityIdentifier("controlCenter.disconnect")
                        }
                    }
                }
                if let error = connection.lastError, !isConnected {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("connection.failureReason")
                    // Secondary encouragement directly under the concrete
                    // failure reason above — it never stands in for that
                    // reason, and only appears once one is already shown.
                    // Only once the app has given up: while it is still
                    // retrying on its own, lastError is set too.
                    if case .failed = connection.connectionState {
                        Text("请重新尝试连接")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                // Embedded (the iPad preview column) the bar is always there:
                // that column is the only place the battery shows on iPad,
                // and a row that appears with the first power report would
                // shift the whole panel. As its own screen it keeps to real
                // readings.
                if isEmbedded || connection.batteryReading != nil {
                    BoardBatteryRow()
                }
                if let boardID = peerSettings.members.first?.boardID {
                    BoardSettingDifferences(boardID: boardID)
                }
            }
        } header: {
            // Named only where the panel rides inside another page's list
            // (the iPad preview column). On its own screen the navigation
            // title already says what this is.
            if isEmbedded { Text("面板控制") }
        }
    }

    /// Either model's error, one alert at a time; dismissing clears both.
    private var errorMessage: Binding<String?> {
        Binding(
            // Held while a group sheet is up: on Mac the notice is a sheet of
            // its own, and a second one from the same row fights the first.
            get: { router.hasGroupSheet ? nil : (switcher.lastErrorMessage ?? model.errorMessage ?? faceLibrary.errorMessage) },
            set: { if $0 == nil { switcher.lastErrorMessage = nil; model.errorMessage = nil; faceLibrary.errorMessage = nil } }
        )
    }

    private var controlTargetBoardRows: [ControlTargetBoardRow] { switcher.boardRows }

    private var selectedBoardRowID: String? {
        ControlTargetBoardRows.selectedRowID(
            in: controlTargetBoardRows,
            activeSessionID: sessions.active.boardID == nil ? nil : sessions.active.id,
            currentBoardID: switcher.currentSavedBoardID
        )
    }

    /// True when the live board has no saved-board row to check, including
    /// when nothing is saved at all.
    private var showsCurrentSingleRow: Bool {
        selectedBoardRowID == nil
    }

    /// The row currently checked by the picker. The active session remains the
    /// selection while disconnected, when there is no live transport id.
    private var controlSelectionTag: ControlTargetChoice {
        if let group = targetedGroup { return .group(group.id) }
        if let id = selectedBoardRowID { return .board(id) }
        return .currentSingle
    }

    /// One checkmark row of the 控制对象 menu. Turning a checked row off is
    /// ignored: the menu always has exactly one target.
    private func controlTargetToggle(_ title: Text, subtitle: Text, systemImage: String,
                                     selection: ControlTargetChoice) -> some View {
        Toggle(isOn: Binding(
            get: { controlSelectionTag == selection },
            set: { isOn in if isOn { switcher.select(selection) } }
        )) {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    title
                    subtitle
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: systemImage)
            }
        }
    }

    /// The "控制对象" row: the title is plain text and only the trailing value
    /// (with its chevron) is the `Menu`'s label, so the pull-down is as wide
    /// as its items and anchored to the value, not as wide as the whole
    /// column (a full-width label gives a full-width menu on Mac Catalyst).
    /// At accessibility sizes the title sits above the value.
    @ViewBuilder
    private var controlTargetRow: some View {
        #if !targetEnvironment(macCatalyst)
        // iPhone and iPad: the whole row is the label, so a tap on the title
        // or the empty space opens the menu, not only one on the value.
        controlTargetMenu(fullRow: true)
            // Otherwise the separator starts under the menu's value text.
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        #else
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                controlTargetTitle
                controlTargetMenu(fullRow: false)
            }
            // Otherwise the separator starts under the menu's value text.
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        } else {
            HStack(spacing: 6) {
                controlTargetTitle
                Spacer(minLength: 8)
                controlTargetMenu(fullRow: false)
            }
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        }
        #endif
    }

    private var controlTargetTitle: some View {
        Text("控制对象")
            .font(dynamicTypeSize.isAccessibilitySize ? .subheadline : nil)
            .foregroundStyle(dynamicTypeSize.isAccessibilitySize ? .secondary : .primary)
            .accessibilityHidden(true)
    }

    /// The native `Menu` a tap opens, in two titled sections: "单板" (the
    /// saved boards) and "多板组" (the groups plus 新建/管理). Rows are inline
    /// `Picker`s, so the system draws the checkmark and handles Dynamic Type,
    /// VoiceOver's "已选择" and keyboard/pointer.
    private func controlTargetMenu(fullRow: Bool) -> some View {
        Menu {
            // Titled Sections of Toggle rows: a Menu draws each Toggle as a
            // native checkmark item (VoiceOver "已选择"), and keeps the section
            // titles, which inline Pickers lost on iOS 26.
            Section("单板") {
                if showsCurrentSingleRow {
                    controlTargetToggle(
                        isConnected ? Text("单板：\(groupedName(boardName, identity: connection.boardIdentity))") : Text("单板（未连接）"),
                        subtitle: isConnected
                            ? Text("已连接") + Text(verbatim: modeSuffix(runtimes?.runtime(on: connection)))
                            : Text("未连接"),
                        systemImage: "rectangle",
                        selection: .currentSingle
                    )
                }
                ForEach(controlTargetBoardRows) { row in
                    let board = row.preferredBoard
                    let connected = row.sessionID.flatMap { id in
                        sessions.sessions.first(where: { $0.id == id })
                    }?.connection.connectionState == .connected
                    controlTargetToggle(
                        Text(verbatim: groupedName(board.name, records: row.records)),
                        subtitle: connected
                            ? Text("已连接") + Text(verbatim: modeSuffix(runtimes?.runtime(for: board.id)))
                            : Text("未连接"),
                        systemImage: "rectangle",
                        selection: .board(row.id)
                    )
                }
            }

            if !groupStore.groups.isEmpty {
                Section("多板组") {
                    ForEach(groupStore.groups) { group in
                        controlTargetToggle(
                            Text(verbatim: group.name),
                            subtitle: Text("\(group.members.count) 块 · \(runMode(group).labelText) · \(onlineMemberCount(group))/\(group.members.count) 在线")
                                + Text(verbatim: groupModeSuffix(group)),
                            systemImage: runMode(group).symbolName,
                            selection: .group(group.id)
                        )
                    }
                }
            }

            Section {
                Button {
                    let group = groupStore.create()
                    presentGroupSheet(newGroup: group)
                } label: {
                    Label("新建多板组…", systemImage: "plus")
                }
                Button {
                    presentGroupSheet(manage: true)
                } label: {
                    Label("管理多板组…", systemImage: "list.bullet")
                }
            }
        } label: {
            if fullRow {
                controlTargetFullRowLabel
            } else {
                controlTargetMenuLabel
            }
        }
        #if targetEnvironment(macCatalyst)
        // Size the pull-down to its items, not to the column.
        .menuStyle(.button)
        .fixedSize()
        #endif
        .disabled(isSwitchingBoard)
        .accessibilityLabel("控制对象")
        .accessibilityValue(controlTargetLabel)
        .accessibilityIdentifier("controlCenter.controlTargetSelector")
    }

    /// The whole row as the label (iPhone and iPad): the title, then the
    /// value; at accessibility sizes the title sits above the value.
    @ViewBuilder
    private var controlTargetFullRowLabel: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                Text("控制对象")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Label(controlTargetLabel, systemImage: controlTargetIcon)
                    .multilineTextAlignment(.leading)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: AppLayout.minimumTapTarget, alignment: .leading)
            .contentShape(Rectangle())
        } else {
            HStack(spacing: 6) {
                Text("控制对象")
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Label(controlTargetLabel, systemImage: controlTargetIcon)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: AppLayout.minimumTapTarget)
            .contentShape(Rectangle())
        }
    }

    /// The menu's label: only the value, one line truncating in the middle
    /// (wrapping at accessibility sizes), tinted, with the chevron.
    @ViewBuilder
    private var controlTargetMenuLabel: some View {
        if dynamicTypeSize.isAccessibilitySize {
            HStack(spacing: 6) {
                Label(controlTargetLabel, systemImage: controlTargetIcon)
                    .multilineTextAlignment(.leading)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
            }
            .frame(minHeight: AppLayout.minimumTapTarget, alignment: .leading)
            .contentShape(Rectangle())
        } else {
            HStack(spacing: 6) {
                Label(controlTargetLabel, systemImage: controlTargetIcon)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
            }
            .frame(minHeight: AppLayout.minimumTapTarget)
            .contentShape(Rectangle())
        }
    }

    /// The "控制对象" menu label: the active board's name with a single-board
    /// glyph, or the targeted group's name and member count with a
    /// multi-board glyph.
    private var controlTargetLabel: String {
        if let group = targetedGroup {
            return String(localized: "\(group.name) · \(group.members.count) 块")
        }
        return boardName
    }

    private var controlTargetIcon: String {
        guard let group = targetedGroup else { return "rectangle" }
        return runMode(group).symbolName
    }

    /// " · 文字": the board's mode as the chip says it, for a menu subtitle.
    private func modeSuffix(_ runtime: BoardRuntime?) -> String {
        guard let runtime, let chip = BoardModeBadge.text(for: runtime) else { return "" }
        return " · " + chip
    }

    /// " · 文字", or " · 混合" when the members' modes differ (A7).
    private func groupModeSuffix(_ group: BoardGroup) -> String {
        guard let runtimes else { return "" }
        let activities = group.members.map { runtimes.runtime(for: $0.physicalBoardID) }
            .filter { $0.mode != .offline }
            .map {
                BoardActivity(mode: $0.mode, isSyncedCycle: $0.isSyncedCycle, stitchSize: $0.stitchSize,
                              autoIntervalMs: $0.autoIntervalMs)
            }
        guard let first = activities.first else { return "" }
        return " · " + (Set(activities.map(\.kind)).count == 1 ? ModeSwitchText.chip(first) : String(localized: "混合"))
    }

    /// J13: how the group runs on the page in front (the layout when none is).
    private func runMode(_ group: BoardGroup) -> GroupRunMode {
        GroupRunMode.decide(for: group, engaged: groupCoordinator.isEngaged(group.id),
                          page: router.selectedTab.contentPage)
    }

    private func onlineMemberCount(_ group: BoardGroup) -> Int {
        group.members.filter { groupCoordinator.status(for: $0, in: group.id) != .offline }.count
    }

    // MARK: §7.2 Multi-board group panel

    /// Shown only while the control target is a group: the group's own
    /// summary and controls, plus a way back to `.single`
    /// (BOARD_GROUP_SPEC.md §3).
    @ViewBuilder
    private var groupControlSection: some View {
        if let group = targetedGroup {
            Section {
                // F5: the group and its kind in one row, under no heading.
                LabeledContent {
                    Text(verbatim: runMode(group).labelText)
                } label: {
                    Label {
                        Text(verbatim: group.name).lineLimit(1).truncationMode(.middle)
                    } icon: {
                        Image(systemName: runMode(group).symbolName)
                    }
                }
                .statusProbe("groupStatusRow")
                .accessibilityIdentifier("controlCenter.groupStatus")
                // H1: this group is targeted but the board shown isn't one
                // of its members — the mode row/prev/next below fell back to
                // the ordinary single-board path; say so rather than leaving
                // it looking like group control silently did nothing.
                // Brightness, colour and interval still reach the group.
                if isConnected, !group.members.contains(where: { groupCoordinator.session(for: $0)?.connection === connection }) {
                    Text("当前板子不在该组中，切换表情只作用于 \(boardName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                GroupNumbersToggle(group: group, whileTargeted: true)

                Button {
                    // This group is already the control target, which is
                    // what the Text tab plays to.
                    router.selectedTab = .text
                    onDismiss?()
                } label: {
                    Label("多板播放", systemImage: "play.circle")
                }

                Button {
                    presentGroupSheet(editing: group.id)
                } label: {
                    Label("编辑组", systemImage: "pencil")
                }

                Button(role: .destructive) {
                    selectionStore.target = .single
                } label: {
                    Label("切回单板", systemImage: "rectangle")
                }
            }
        }
    }

    /// F1: a board of the targeted or a running group is listed with it.
    private func groupedName(_ name: String, records: [KnownBoard]) -> String {
        BoardGroupLabel.membership(ofRecords: records, target: targetedGroup,
                                   engaged: runtimes?.engagedGroups() ?? [])?.text(boardName: name) ?? name
    }

    private func groupedName(_ name: String, identity: String?) -> String {
        guard let identity else { return name }
        return BoardGroupLabel.membership(ofBoard: identity, target: targetedGroup,
                                          engaged: runtimes?.engagedGroups() ?? [])?.text(boardName: name) ?? name
    }

    private var boardName: String {
        if let id = switcher.connectingSavedBoardID,
           let board = boardStore.boards.first(where: { $0.id == id }) {
            return board.name
        }
        return connection.deviceName
            ?? boardStore.boards.first(where: { $0.id == switcher.currentSavedBoardID })?.name
            ?? bleTransport.connectedPeripheralName
            ?? connection.wifi?.hostname
            ?? (sessions.active.boardID != nil ? sessions.active.name : nil)
            ?? "Rina-Chan Board"
    }

    /// Only a switch this menu started locks it. The selected board being
    /// out of range and retrying must not trap the user there: every other
    /// board keeps its own connection and stays one pick away.
    private var isSwitchingBoard: Bool { switcher.isSwitching }

    private var connectionStateText: String {
        switch connection.connectionState {
        case .connected: return NSLocalizedString("已连接", comment: "connection state connected")
        case .connecting: return NSLocalizedString("连接中", comment: "connection state connecting")
        case .reconnecting(let attempt):
            return String(format: NSLocalizedString("重连中（第 %lld 次）", comment: "connection state reconnecting"), attempt)
        case .disconnected: return NSLocalizedString("未连接", comment: "connection state disconnected")
        case .failed(let message): return String(format: NSLocalizedString("连接失败：%@", comment: "connection state failed"), message)
        }
    }

    private var connectionStateSymbol: String {
        switch connection.connectionState {
        case .connected: return "checkmark.circle.fill"
        case .connecting, .reconnecting: return "arrow.triangle.2.circlepath"
        case .disconnected: return "circle.slash"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private var connectionStateTint: Color {
        switch connection.connectionState {
        case .connected: return .green
        case .connecting, .reconnecting: return .orange
        case .disconnected: return .secondary
        case .failed: return .red
        }
    }

    // MARK: §8 Brightness

    /// "多个值" in place of a value the selected boards differ on. Nothing
    /// is written until the control is touched; then every board gets it.
    @ViewBuilder
    private func settingValue(_ summary: PeerSettings.Summary, shared: String) -> some View {
        if case .mixed = summary {
            Text("多个值")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("controlCenter.mixedValue")
        } else {
            Text(shared)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    /// Each board's own value, under a control whose boards differ.
    @ViewBuilder
    private func boardValues(_ summary: PeerSettings.Summary) -> some View {
        if case .mixed(let values) = summary {
            Text(PeerSettingText.list(values))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }

    private func isMixed(_ summary: PeerSettings.Summary) -> Bool {
        if case .mixed = summary { return true }
        return false
    }

    /// With several units: one slider each, and 全部同步, the explicit way
    /// to make them equal (design 3.6, F1).
    @ViewBuilder
    private var unitBrightnessRows: some View {
        let units = peerSettings.brightnessUnits
        if units.count > 1 {
            DisclosureGroup("每块面板的亮度") {
                ForEach(units, id: \.key) { unit in
                    VStack(alignment: .leading, spacing: 2) {
                        LabeledContent(unit.name) {
                            Text(verbatim: unit.value.map { "\(BoardControlCenterModel.percent(forRaw: $0))%" } ?? "—")
                                .monospacedDigit()
                        }
                        Slider(
                            value: Binding(
                                get: { Double(unit.value ?? model.draftBrightness) },
                                set: { peerSettings.setBrightness(Int($0), forUnit: unit.key) }
                            ),
                            in: Double(unit.range.lowerBound)...Double(unit.range.upperBound)
                        ) {
                            Text(verbatim: unit.name)
                        }
                        .disabled(!settingsAvailable)
                    }
                }
                Button("全部同步") {
                    peerSettings.syncAllBrightness(to: model.draftBrightness)
                }
                .disabled(!settingsAvailable)
            }
            .font(.subheadline)
        }
    }

    private var brightnessSection: some View {
        let summary = peerSettings.summary(of: .brightness)
        let percent = "\(BoardControlCenterModel.percent(forRaw: model.draftBrightness))%"
        return Section {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("亮度") {
                    settingValue(summary, shared: percent)
                }
                Slider(
                    value: Binding(
                        get: { model.brightnessDraft },
                        set: { model.setBrightness(Int($0), connection: connection) }
                    ),
                    // No `step:` — on iOS 26 a stepped Slider draws a tick
                    // per step, and ~255 ticks fuse into a grey bar under the
                    // track. The setter already snaps to whole raw values.
                    in: Double(RinaLinkConstants.brightnessMin)...Double(RinaLinkConstants.brightnessMax)
                ) {
                    Text("亮度")
                } minimumValueLabel: {
                    Image(systemName: "sun.min")
                } maximumValueLabel: {
                    Image(systemName: "sun.max")
                } onEditingChanged: { editing in
                    if editing { model.brightnessDragBegan() }
                }
                .disabled(!settingsAvailable)
                // The thumb is only a starting point while the boards differ.
                .tint(isMixed(summary) ? Color.secondary : nil)
                .accessibilityValue(isMixed(summary) ? Text("多个值") : Text(percent))
                boardValues(summary)
                unitBrightnessRows
                if peerSettings.members.count > 1, !settingsAvailable {
                    Text("所选面板均已离线")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: §9 Previous / Next / Auto

    @ViewBuilder
    private var modeSection: some View {
        Section("切换表情") {
            // A transport row: step back, the mode switch, step forward — the
            // same three controls the collapsed accessory offers, in the same
            // order, so the two surfaces read as one control set (§51).
            HStack(spacing: 10) {
                Button {
                    controlTicks += 1
                    Task { await stepFace(direction: -1) }
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(maxWidth: .infinity, minHeight: 22)
                }
                .accessibilityLabel("上一个表情")

                Toggle(isOn: Binding(
                    get: { isAutoModeOn },
                    set: { _ in
                        controlTicks += 1
                        Task { await toggleAutoMode() }
                    }
                )) {
                    // Glyph + title, so the state never rests on the fill
                    // colour alone (§41).
                    SwapLabel(isAutoModeOn ? "自动" : "手动",
                              systemImage: isAutoModeOn
                                           ? "arrow.triangle.2.circlepath"
                                           : "hand.tap.fill")
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(maxWidth: .infinity, minHeight: 22)
                }
                .toggleStyle(.pill)
                .animation(.stateSwap, value: isAutoModeOn)
                .accessibilityLabel("自动模式")

                Button {
                    controlTicks += 1
                    Task { await stepFace(direction: 1) }
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(maxWidth: .infinity, minHeight: 22)
                }
                .accessibilityLabel("下一个表情")
            }
            .buttonStyle(.pill)
            .labelStyle(.titleAndIcon)
            .pillButtonRow()
            .listRowSeparator(.hidden)
            .disabled(!outputControlsAvailable)
            .sensoryFeedback(.selection, trigger: controlTicks) { _, _ in hapticsEnabled }
        }

        // Separate section: the pill row clears its cell background, so
        // sharing a section with the slider left a broken card under it.
        let intervalSummary = peerSettings.summary(of: .autoInterval)
        Section {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("自动切换间隔") {
                    settingValue(intervalSummary, shared: String(format: "%.1fs", model.autoIntervalDraft))
                }
                Slider(
                    value: Binding(
                        get: { model.autoIntervalDraft },
                        set: { model.setAutoInterval($0, connection: connection) }
                    ),
                    in: Double(RinaLinkConstants.autoIntervalMinMs) / 1000...Double(RinaLinkConstants.autoIntervalMaxMs) / 1000,
                    step: 0.1
                )
                .disabled(!settingsAvailable)
                .tint(isMixed(intervalSummary) ? Color.secondary : nil)
                .accessibilityLabel("自动切换间隔")
                .accessibilityValue(isMixed(intervalSummary)
                    ? Text("多个值")
                    : Text(String(format: NSLocalizedString("%.1f 秒", comment: "auto interval seconds"),
                                  model.autoIntervalDraft)))
                boardValues(intervalSummary)
            }
        }
    }

    // MARK: §10 Colour

    private var colorSection: some View {
        Section {
            ColorPicker(selection: Binding(
                get: { model.draftColor },
                set: { newColor in
                    Task { await model.setColor(hex: newColor.hexString, connection: connection) }
                }
            ), supportsOpacity: false) {
                Label("面板颜色", systemImage: "paintpalette")
            }
            .disabled(!settingsAvailable)
            mixedColors

            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("十六进制") {
                    TextField("#RRGGBB", text: Binding(
                        get: { model.hexFieldText },
                        set: { model.hexFieldChanged($0) }
                    ))
                    .multilineTextAlignment(.trailing)
                    .font(.body.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit { Task { await model.commitHexField(connection: connection) } }
                    .focused($hexFieldFocused)
                    .onChange(of: hexFieldFocused) { _, focused in
                        model.hexFieldEditingChanged(focused)
                    }
                    // A field removed while focused may never report the loss.
                    .onAppear { model.hexFieldEditingChanged(hexFieldFocused) }
                    .onDisappear { model.hexFieldEditingChanged(false) }
                    .disabled(!settingsAvailable)
                }
                if !model.hexFieldIsValid {
                    // Inline validation: editing stays possible and nothing is
                    // transmitted until the value parses (§10, §59).
                    Text("格式应为 #RRGGBB")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            if let presets = model.colorPresets {
                colorPresetPicker(presets)
            }
        }
    }

    /// One dot per board while the selected boards differ in colour.
    @ViewBuilder
    private var mixedColors: some View {
        if case .mixed(let values) = peerSettings.summary(of: .color) {
            LabeledContent {
                HStack(spacing: 4) {
                    ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                        Circle()
                            .fill(Color(hex: PeerSettingText.value(value)) ?? .rinaPink)
                            .frame(width: 14, height: 14)
                    }
                }
                .accessibilityHidden(true)
            } label: {
                Text("多个值")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            .accessibilityElement(children: .combine)
            .accessibilityValue(Text(PeerSettingText.list(values)))
        }
    }

    @ViewBuilder
    private func colorPresetPicker(_ presets: ColorPresets) -> some View {
        let parentId = model.selectedParentId ?? presets.parents.first.map { String($0.id) }
        Picker("配色组", selection: Binding(
            get: { parentId ?? "" },
            set: { parentId in
                guard let parent = presets.parents.first(where: { String($0.id) == parentId }) else { return }
                model.selectedParentId = parentId
                Task { await model.setColor(hex: parent.color, connection: connection) }
            }
        )) {
            ForEach(presets.parents) { parent in
                Text(ColorPresets.displayName(parent.name)).tag(String(parent.id))
            }
        }
        .disabled(!settingsAvailable)

        if let parent = presets.parents.first(where: { String($0.id) == parentId }) {
            let swatches = presets.swatches(of: parent)
            if !swatches.isEmpty {
                // Same menu Picker as the group above. The tag is the swatch's
                // own hex spelling; a board colour outside this group shows
                // as 自定义 until a preset is chosen.
                let selectedHex = swatches.first { isSelectedColor($0.hex) }?.hex
                Picker("颜色", selection: Binding(
                    get: { selectedHex ?? "" },
                    set: { hex in
                        guard !hex.isEmpty else { return }
                        Task { await model.setColor(hex: hex, connection: connection) }
                    }
                )) {
                    if selectedHex == nil {
                        Text("自定义").tag("")
                    }
                    ForEach(swatches, id: \.hex) { swatch in
                        Text(ColorPresets.displayName(swatch.name)).tag(swatch.hex)
                    }
                }
                .disabled(!settingsAvailable)
            }
        }
    }

    private func isSelectedColor(_ hex: String) -> Bool {
        guard let candidate = RGBHex.parseHex(hex), let current = RGBHex.parseHex(model.colorHexDraft) else {
            return false
        }
        return candidate == current
    }
}
