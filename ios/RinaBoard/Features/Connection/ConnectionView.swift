import SwiftUI
import RinaCore

/// "连接" category (FEATURE_INVENTORY §E): every board the app knows about,
/// each with its link state and connect / retry / disconnect / forget, and
/// adding another (`AddBoardView`, as a sheet). How one board connects —
/// its carrier and Wi-Fi — is that board's 连接方式与网络 page
/// (`BoardNetworkSettingsView`).
///
/// Nothing here changes which board the other pages control: tapping a
/// board makes it the Settings config board, and connecting one leaves the
/// control target where it is.
struct ConnectionView: View {
    @Environment(SettingsWorkspace.self) private var workspace
    @Environment(SettingsBoardStore.self) private var settingsBoard
    @Environment(BoardSessionStore.self) private var sessions
    @Environment(BoardStore.self) private var boardStore
    @Environment(BoardGroupStore.self) private var groupStore
    @Environment(BoardSelectionStore.self) private var selectionStore
    @Environment(BoardGroupCoordinator.self) private var coordinator
    @Environment(BoardRuntimeStore.self) private var runtimes
    @Environment(\.settingsSidebarIsVisible) private var sidebarIsVisible
    @Bindable private var viewModel: ConnectionViewModel

    @State private var pendingForget: ForgetRequest?

    /// Shown beside the category list without the user having opened it: does not
    /// touch the network.
    private let isPassive: Bool

    init(workspace: SettingsWorkspace, isPassive: Bool = false) {
        self.viewModel = workspace.connection
        self.isPassive = isPassive
    }

    var body: some View {
        Form {
            boardsSection
                .rinaTranslucentRows()
        }
        .listSectionSpacing(.compact)
        .rinaScrollBackground()
        .navigationTitle("连接")
        .task(id: isPassive) {
            guard !isPassive else { return }
            // A saved hotspot board reconnects through the phone's current
            // join; refresh that cache whenever the page (re)appears.
            await HotspotJoiner.revalidateLastJoinedSSID()
        }
        .confirmationDialog(forgetTitle, isPresented: Binding(
            get: { pendingForget != nil },
            set: { if !$0 { pendingForget = nil } }
        ), titleVisibility: .visible) {
            Button("忘记", role: .destructive) { confirmForget() }
            Button("取消", role: .cancel) {}
        } message: {
            if let pendingForget, pendingForget.groupCount > 0 {
                Text("它也会从 \(pendingForget.groupCount) 个多板组中移除")
                if pendingForget.stopsPlayingGroup {
                    Text("正在播放的多板组会停止。")
                }
            }
        }
        .errorAlert(workspace.connectionError(for: .connection))
    }

    /// Dials a saved board on its own session; the control target stays.
    private func connect(_ saved: KnownBoard) {
        workspace.connect(saved, from: .connection, sessions: sessions, boardStore: boardStore)
    }

    // MARK: Boards

    private struct ForgetRequest {
        let name: String
        let sessionBoardID: String?
        let recordIDs: [String]
        let physicalBoardIDs: Set<String>
        let affectedGroupIDs: [UUID]
        let groupCount: Int
        let stopsPlayingGroup: Bool
    }

    private var onlineCount: Int {
        sessions.sessions.filter { $0.connection.connectionState == .connected }.count
    }

    @ViewBuilder
    private var boardsSection: some View {
        let rows = settingsBoard.boards
        let target = selectionStore.resolvedTarget
        Section {
            if rows.isEmpty {
                Text("还没有璃奈板。")
                    .foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                boardRow(row, isControlled: settingsBoard.isControlled(row, target: target,
                                                                       groups: groupStore.groups))
            }
            Button("添加璃奈板…", systemImage: "plus") { workspace.isAddingBoard = true }
                .accessibilityIdentifier("connection.addBoard")
        } header: {
            // The sidebar's 连接 row already says how many are online.
            (sidebarIsVisible ? Text("璃奈板") : Text("璃奈板 · \(onlineCount) 块在线").monospacedDigit()).smallSectionHeading()
        } footer: {
            Text("可连接多块璃奈板。点一块板查看并修改它的设置，不改变其他页面控制的对象。多板 Wi-Fi 连接需处于同一网络；热点直连仅适用于当前加入的热点。")
        }
    }

    @ViewBuilder
    private func boardRow(_ row: SettingsBoard, isControlled: Bool) -> some View {
        let link = BoardRowLink(row, connectingSavedBoardID: viewModel.connectingSavedBoardID)
        let isActive = row.id == settingsBoard.current?.id
        let name = row.labelledName(in: [selectionStore.targetedGroup].compactMap { $0 } + runtimes.engagedGroups())
        let boardID = link.status == .online ? row.session?.connection.boardIdentity : nil
        let stateValue = isControlled
            ? rowStateText(link) + Text(verbatim: ", ") + Text("控制中")
            : rowStateText(link)

        HStack {
            Button {
                open(row)
            } label: {
                HStack(spacing: 12) {
                    // The selection mark: filled for the board Settings is
                    // configuring, empty for the rest.
                    SwapSymbol(systemName: isActive ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                        .animation(.stateSwap, value: isActive)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(name)
                                .fontWeight(isActive ? .semibold : .regular)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            // A hint only: the control target is changed
                            // in the Control Center, never from this list.
                            if isControlled {
                                Text("控制中")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        HStack(spacing: 6) {
                            Text(rowSubtitle(row, link: link))
                                .font(.caption)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                            if let boardID { BoardModeBadge(boardID: boardID) }
                        }
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .hoverEffect(SettingsColumnMetrics.isMac ? .highlight : .automatic)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            // The whole state the subtitle and the spinner show: a board
            // being redialled is not read as "未连接".
            .modifier(BoardModeAccessibilityValue(value: stateValue, boardID: boardID))
            // `.ignore` makes a new element, which drops the button trait.
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("connection.boardRow")

            // The row's one action is what gets an offline board back; the
            // rest, and disconnecting, are in the menu. The spinner and
            // "在线" are hidden from VoiceOver: the row's value says both.
            // In a slot of one width, so the name and subtitle beside it keep
            // theirs as the board goes connecting, online or failed.
            trailingAction(link: link, row: row, name: name)
        }
        .buttonStyle(.borderless)
    }

    @ViewBuilder
    private func trailingAction(link: BoardRowLink, row: SettingsBoard, name: String) -> some View {
        HStack {
            ZStack(alignment: .trailing) {
            // Every candidate, unseen: the slot is as wide as the widest
            // localized label, so the name beside it keeps its width as the
            // board goes connecting, online or failed (or has no action).
            if SettingsColumnMetrics.isMac {
                Group {
                    ProgressView()
                    Text("在线")
                    Text("重试")
                    Text("连接")
                }
                .hidden()
                .accessibilityHidden(true)
            }
            Group {
            switch link.action {
            case .progress:
                ProgressView()
                    .accessibilityHidden(true)
            case .online:
                Text("在线")
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
            case .retry:
                if let session = row.session {
                    Button("重试") { retry(session) }
                        .disabled(viewModel.isSwitchingTransport)
                        // Named, as the ⋯ menu beside it is: several rows
                        // carry the same button.
                        .accessibilityLabel(Text("重试 \(name)"))
                        .accessibilityIdentifier("connection.boardRetry.\(row.id)")
                }
            case .connect:
                if let saved = row.saved {
                    Button("连接") { connect(saved) }
                        .disabled(viewModel.isDialling)
                        .accessibilityLabel(Text("连接 \(name)"))
                        .accessibilityIdentifier("connection.boardConnect.\(row.id)")
                }
            case .none:
                EmptyView()
            }
            }
            }

            // Actions only, and what takes the board away last, set apart.
            Menu {
                if link.canConnect, let saved = row.saved {
                    Button("连接", systemImage: "link") { connect(saved) }
                        .disabled(viewModel.isDialling)
                }
                if link.canRetry, let session = row.session {
                    Button("立即重试", systemImage: "arrow.clockwise") { retry(session) }
                        .disabled(viewModel.isSwitchingTransport)
                        .accessibilityIdentifier("connection.boardRetryNow.\(row.id)")

                    // Not destructive: "立即重试" takes it back.
                    if link.canStopAutomaticRetry {
                        Button("停止自动重试", systemImage: "stop.circle") {
                            session.connection.stopAutomaticReconnect()
                        }
                        .accessibilityIdentifier("connection.boardStopAutomaticRetry.\(row.id)")
                    }
                }
                if link.canConnect || link.canRetry { Divider() }
                if link.canDisconnect, let session = row.session {
                    Button("断开", systemImage: "xmark.circle", role: .destructive) {
                        let target = session.connection
                        workspace.breakingStitch(
                            .disconnect, boardName: name,
                            membership: workspace.stitchedMembership(of: target, runtimes: runtimes,
                                                                     coordinator: coordinator, groupStore: groupStore)
                        ) { target.disconnect(userInitiated: true) }
                    }
                }
                Button("忘记此璃奈板…", systemImage: "trash", role: .destructive) {
                    requestForget(row, name: name)
                }
                .accessibilityIdentifier("connection.boardForget.\(row.id)")
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .frame(minWidth: AppLayout.minimumTapTarget, minHeight: AppLayout.minimumTapTarget)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("\(name) 的更多操作"))
            .accessibilityIdentifier("connection.boardMore.\(row.id)")
        }
    }

    /// Redials the row's own connection, whichever board Settings is
    /// showing by the time it answers.
    private func retry(_ session: BoardSession) {
        workspace.retry(session, from: .connection)
    }

    /// Makes the board the one Settings configures and shows its page. It
    /// neither connects nor selects it: nothing reaches any board, and the
    /// other pages keep controlling what they controlled.
    private func open(_ row: SettingsBoard) {
        settingsBoard.choose(row)
        // Beside the list the page swaps inside the column that stays, not
        // as an animation; in one column it is the push.
        var transaction = Transaction()
        transaction.disablesAnimations = !SettingsColumnMetrics.animatesBoardOpen(layoutIsSplit: workspace.layoutMode == .split)
        withTransaction(transaction) { workspace.selection = .board }
    }

    private var forgetTitle: String {
        guard let pendingForget else { return String(localized: "忘记璃奈板？") }
        return String(localized: "忘记“\(pendingForget.name)”？")
    }

    private func requestForget(_ row: SettingsBoard, name: String) {
        let recordIDs = row.records.map(\.id)
        var physicalBoardIDs = Set<String>()
        if let identity = row.session?.connection.boardIdentity ?? row.session?.connection.lastKnownBoardIdentity {
            physicalBoardIDs.insert(identity)
        }
        let knownIDs = Set(recordIDs)
        for group in groupStore.groups {
            for member in group.members
            where knownIDs.contains(member.physicalBoardID)
                || !knownIDs.isDisjoint(with: member.knownBoardIDs) {
                physicalBoardIDs.insert(member.physicalBoardID)
            }
        }
        let affectedGroups = groupStore.groups.filter { group in
            group.members.contains { physicalBoardIDs.contains($0.physicalBoardID) }
        }
        let affectedGroupIDs = Set(affectedGroups.map(\.id))
        pendingForget = ForgetRequest(
            name: name,
            sessionBoardID: row.session?.boardID,
            recordIDs: recordIDs,
            physicalBoardIDs: physicalBoardIDs,
            affectedGroupIDs: Array(affectedGroupIDs),
            groupCount: affectedGroups.count,
            stopsPlayingGroup: (coordinator.activeGroupID.map { affectedGroupIDs.contains($0) } == true
                && (coordinator.isPlaying || coordinator.isPaused))
                || (coordinator.startingGroupID.map { affectedGroupIDs.contains($0) } == true && coordinator.isStarting)
        )
    }

    /// Drops every saved record of the board, its session, and its group slots.
    private func confirmForget() {
        guard let request = pendingForget else { return }
        pendingForget = nil
        Task {
            for groupID in request.affectedGroupIDs {
                guard let group = groupStore.groups.first(where: { $0.id == groupID }) else { continue }
                let active = coordinator.activeGroupID == groupID && (coordinator.isPlaying || coordinator.isPaused)
                let starting = coordinator.startingGroupID == groupID && coordinator.isStarting
                if active || starting { await coordinator.stop(group: group) }
            }
            if let id = request.sessionBoardID { sessions.remove(id: id) }
            for id in request.recordIDs {
                sessions.remove(id: id)
                boardStore.remove(id: id)
            }
            for physicalBoardID in request.physicalBoardIDs {
                groupStore.removeMember(physicalBoardID: physicalBoardID)
            }
        }
    }

    /// "蓝牙" while online, else the carrier the board was saved with and
    /// why it is off: "蓝牙 · 未连接", "家庭 Wi-Fi · 自动重试已停止".
    private func rowSubtitle(_ row: SettingsBoard, link: BoardRowLink) -> String {
        if link.status == .online, let transport = row.session?.connection.transportKind {
            return transport.linkLabel
        }
        let transport: String? = switch row.saved?.preferredTransport {
        case "bluetooth": String(localized: "蓝牙")
        case "hotspot": String(localized: "热点直连")
        case .some: String(localized: "家庭 Wi-Fi")
        case nil: nil
        }
        return [transport, link.status.label].compactMap { $0 }.joined(separator: " · ")
    }

    /// "在线", as the row's trailing text says it, or why the board is off.
    private func rowStateText(_ link: BoardRowLink) -> Text {
        link.status == .online ? Text("在线") : Text(verbatim: link.status.label)
    }
}

/// Marks the board the app is controlling in the add-board lists.
struct CurrentBoardBadge: View {
    var body: some View {
        Text("当前")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(.tint, in: Capsule())
            .accessibilityHidden(true)
    }
}

// No #Preview: ConnectionView requires a live BLETransport (backed by a real
// CBCentralManager), which isn't safe/meaningful to construct in the
// Xcode Previews sandbox.

/// Joins the board to a scanned network. Presented from `SettingsView` so it
/// survives the Settings layout changing under it.
struct ConnectionPasswordSheet: View {
    let network: WifiNetwork
    @Bindable var workspace: SettingsWorkspace
    let connection: BoardConnection
    @Environment(BoardRuntimeStore.self) private var runtimes
    @Environment(BoardGroupStore.self) private var groupStore
    @Environment(BoardGroupCoordinator.self) private var coordinator
    @Environment(SettingsBoardStore.self) private var settingsBoard

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if network.secure {
                        SecureField("密码", text: $workspace.passwordInput)
                    } else {
                        Text("开放网络，无需密码")
                    }
                } header: {
                    Text(network.ssid).smallSectionHeading()
                }
            }
            .listSectionSpacing(.compact)
            .navigationTitle("连接网络")
            .toolbar {
                MenuToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        workspace.passwordInput = ""
                        workspace.networkForPassword = nil
                    }
                }
                MenuToolbarItem(placement: .confirmationAction) {
                    Button("连接") {
                        let viewModel = workspace.connection
                        // Joining another network drops the board's link: a
                        // stitch member is asked first, in this sheet.
                        workspace.joinNetwork(
                            network, boardName: settingsBoard.current?.name ?? String(localized: "此璃奈板"),
                            membership: workspace.stitchedMembership(of: connection, runtimes: runtimes,
                                                                     coordinator: coordinator, groupStore: groupStore)
                        ) { ssid, password in
                            workspace.run(from: .network) { await viewModel.connectNetwork(ssid: ssid, password: password, connection: connection) }
                        }
                    }
                }
            }
        }
        .stitchBreakDialog(workspace, shownBy: .sheet)
        .presentationDetents([.medium])
    }
}
