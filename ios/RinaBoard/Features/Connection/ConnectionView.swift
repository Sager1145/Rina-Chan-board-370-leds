import SwiftUI
import RinaCore

/// "连接" category (FEATURE_INVENTORY §E): which board the app is controlling
/// and every board it knows about. Adding a board and a board's own Wi-Fi
/// settings are their own Settings categories (`AddBoardView`,
/// `BoardNetworkSettingsView`), so this page stays one screen long.
struct ConnectionView: View {
    @Environment(SettingsWorkspace.self) private var workspace
    @Environment(BoardSessionStore.self) private var sessions
    @Environment(BoardConnection.self) private var connection
    @Environment(BoardStore.self) private var boardStore
    @Environment(BoardGroupStore.self) private var groupStore
    @Environment(BoardGroupCoordinator.self) private var coordinator
    @Environment(BoardRuntimeStore.self) private var runtimes
    @Bindable private var viewModel: ConnectionViewModel

    @State private var pendingForget: ForgetRequest?

    /// Shown beside the category list without the user having opened it: does not
    /// touch the network.
    private let isPassive: Bool

    init(workspace: SettingsWorkspace, isPassive: Bool = false) {
        self.viewModel = workspace.connection
        self.isPassive = isPassive
    }

    private var isConnected: Bool { connection.connectionState == .connected }

    var body: some View {
        Form {
            Group {
                currentBoardSection
                boardsSection
            }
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

    // MARK: Current board

    /// Whether any real board is selected; a fresh launch starts on a
    /// placeholder session with no board behind it.
    private var hasBoard: Bool { isConnected || sessions.active.boardID != nil }

    private var activeName: String {
        if let name = connection.deviceName { return name }
        return hasBoard ? sessions.active.name : String(localized: "未选择璃奈板")
    }

    /// The board every other page acts on, said once and plainly.
    @ViewBuilder
    private var currentBoardSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "rectangle.on.rectangle")
                    .font(.title2)
                    .foregroundStyle(stateColor(connection.connectionState))
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(activeName)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if hasBoard { CurrentBoardBadge() }
                    }
                    Text(currentSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isInProgress(connection.connectionState) { ProgressView() }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("connection.currentBoard")

            if let error = connection.lastError, !isConnected {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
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

            if hasBoard, connection.canRetry, !isConnected {
                HStack {
                    Button("立即重试") {
                        let target = connection
                        workspace.run(from: .connection) {
                            _ = await target.retryNow()
                        }
                    }
                    .disabled(viewModel.isSwitchingTransport)
                    .accessibilityIdentifier("connection.retryNow")

                    if connection.isAutomaticReconnectEnabled {
                        Button("停止自动重试", role: .destructive) {
                            connection.stopAutomaticReconnect()
                        }
                        .accessibilityIdentifier("connection.stopAutomaticRetry")
                    }
                }
                if !connection.isAutomaticReconnectEnabled {
                    Text("自动重试已停止")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("connection.automaticRetryStopped")
                }
            }

            if hasBoard {
                Picker("选择连接方式", selection: transportBinding) {
                    Text("蓝牙").tag(ConnectionViewModel.TransportSelection.bluetooth)
                        .disabled(!viewModel.canSelectTransport(.bluetooth, session: sessions.active, boardStore: boardStore))
                    Text("家庭 Wi-Fi").tag(ConnectionViewModel.TransportSelection.wifi)
                        .disabled(!viewModel.canSelectTransport(.wifi, session: sessions.active, boardStore: boardStore))
                    Text("热点直连").tag(ConnectionViewModel.TransportSelection.hotspot)
                        .disabled(!viewModel.canSelectTransport(.hotspot, session: sessions.active, boardStore: boardStore))
                }
                .disabled(viewModel.isSwitchingTransport)
                .accessibilityIdentifier("connection.transport")
                if viewModel.isSwitchingTransport { ProgressView() }
                if !viewModel.canSelectTransport(.wifi, session: sessions.active, boardStore: boardStore) {
                    Button("Wi-Fi 与热点") { workspace.selection = .network }
                }
            }

            if isConnected || isInProgress(connection.connectionState) {
                // Also while connecting or retrying: disconnecting is how a
                // user stops a board that is off from being redialled.
                Button("断开", role: .destructive) { connection.disconnect(userInitiated: true) }
            } else if !hasBoard {
                Button("添加璃奈板…") { workspace.selection = .addBoard }
            }
        } header: {
            Text("当前璃奈板")
        }
    }

    private var transportBinding: Binding<ConnectionViewModel.TransportSelection> {
        Binding(
            get: { viewModel.selectedTransport(for: sessions.active) },
            set: { selection in
                let target = sessions.active
                workspace.run(from: .connection) {
                    await viewModel.selectTransport(selection, session: target, sessions: sessions, boardStore: boardStore)
                }
            }
        )
    }

    /// "蓝牙 · 已连接"; just the state while no transport is chosen. The
    /// failure reason is its own row, so `.failed` does not repeat it.
    private var currentSubtitle: String {
        let state = stateLabel(connection.connectionState)
        guard let transport = connection.transportKind else { return state }
        return "\(transportLabel(transport)) · \(state)"
    }

    // MARK: Boards

    /// A board: its saved records (several when it was saved under more than
    /// one address, e.g. BLE and then Wi-Fi), its live session, or both.
    private struct BoardRow: Identifiable {
        let id: String
        var records: [KnownBoard]
        let session: BoardSession?
        var saved: KnownBoard? { records.first }
    }

    private struct ForgetRequest {
        let name: String
        let sessionBoardID: String?
        let recordIDs: [String]
        let physicalBoardIDs: Set<String>
        let affectedGroupIDs: [UUID]
        let groupCount: Int
        let stopsPlayingGroup: Bool
    }

    /// Saved boards in their saved order, then any live board session that no
    /// saved board accounts for — one row per board, where the page used to
    /// list sessions and saved boards separately.
    private var boardRows: [BoardRow] {
        var rows: [BoardRow] = []
        var rowForSession: [UUID: Int] = [:]
        for board in boardStore.boards {
            let session = sessions.existingSession(for: board.id)
            if let session, let index = rowForSession[session.id] {
                rows[index].records.append(board)
                continue
            }
            if let session { rowForSession[session.id] = rows.count }
            rows.append(BoardRow(id: board.id, records: [board], session: session))
        }
        for session in sessions.sessions where session.boardID != nil && rowForSession[session.id] == nil {
            rows.append(BoardRow(id: session.id.uuidString, records: [], session: session))
        }
        return rows
    }

    private var onlineCount: Int {
        sessions.sessions.filter { $0.connection.connectionState == .connected }.count
    }

    @ViewBuilder
    private var boardsSection: some View {
        let rows = boardRows
        Section {
            if rows.isEmpty {
                Text("还没有璃奈板。")
                    .foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                boardRow(row)
            }
        } header: {
            Text("璃奈板 · \(onlineCount) 块在线")
        } footer: {
            Text("可连接多块璃奈板，点选要控制的板，其他板保持连接。多板 Wi-Fi 连接需处于同一网络；热点直连仅适用于当前加入的热点。")
        }
    }

    @ViewBuilder
    private func boardRow(_ row: BoardRow) -> some View {
        let state = row.session?.connection.connectionState
        let isOnline = state == .connected
        let isActive = row.session.map { $0.id == sessions.active.id } ?? false
        let isConnecting = (row.saved != nil && viewModel.connectingSavedBoardID == row.saved?.id)
            || state.map(isInProgress) == true
        let name = (isOnline ? row.session?.connection.deviceName : nil)
            ?? row.saved?.name ?? row.session?.name ?? ""
        let canDisconnect = state.map { $0 != .disconnected } ?? false
        let runtime = (isOnline ? row.session?.connection.boardIdentity : nil).map(runtimes.runtime(for:))

        HStack {
            Button {
                open(row)
            } label: {
                HStack(spacing: 12) {
                    // The selection mark: filled for the board every other
                    // page acts on, empty for the rest.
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
                            if isActive { CurrentBoardBadge() }
                        }
                        HStack(spacing: 6) {
                            Text(rowSubtitle(row))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if let runtime { BoardModeBadge(runtime: runtime) }
                        }
                    }
                    Spacer()
                    if isConnecting {
                        ProgressView()
                    } else {
                        Text(isOnline ? "在线" : "未连接")
                            .foregroundStyle(isOnline ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                            .swapText(isOnline)
                    }
                }
                .contentShape(Rectangle())
            }
            // `connectSavedBoard` ignores a tap while another connect is in
            // flight, so the row says so rather than silently doing nothing.
            .disabled(row.saved != nil && (viewModel.connectingSavedBoardID != nil || viewModel.isConnectingBLE))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .accessibilityValue(Text(isOnline ? "在线" : "未连接")
                + Text(verbatim: runtime.flatMap(BoardModeBadge.text(for:)).map { "，\($0)" } ?? ""))
            // `.ignore` makes a new element, which drops the button trait.
            .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
            .accessibilityIdentifier("connection.boardRow")

            if canDisconnect || row.session != nil || row.saved != nil {
                Menu {
                    if let session = row.session, session.connection.canRetry {
                        Button("立即重试", systemImage: "arrow.clockwise") {
                            // Group-primary promotion may change the visible
                            // board while this member recovers. Keep this
                            // operation on the row's own connection throughout.
                            let target = session.connection
                            workspace.run(from: .connection) {
                                _ = await target.retryNow()
                            }
                        }
                        .disabled(viewModel.isSwitchingTransport)
                        .accessibilityIdentifier("connection.boardRetryNow.\(row.id)")

                        if session.connection.isAutomaticReconnectEnabled {
                            Button("停止自动重试", systemImage: "stop.circle", role: .destructive) {
                                session.connection.stopAutomaticReconnect()
                            }
                            .accessibilityIdentifier("connection.boardStopAutomaticRetry.\(row.id)")
                        } else {
                            Text("自动重试已停止")
                                .accessibilityIdentifier("connection.boardAutomaticRetryStopped.\(row.id)")
                        }
                    }
                    if canDisconnect, let session = row.session {
                        Button("断开", systemImage: "xmark.circle", role: .destructive) {
                            session.connection.disconnect(userInitiated: true)
                        }
                        Divider()
                    }
                    Button("忘记", systemImage: "trash", role: .destructive) {
                        requestForget(row, name: name)
                    }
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
        .buttonStyle(.borderless)
    }

    /// A saved board goes through `connectSavedBoard`, which selects it,
    /// keeps a live link, and redials a hotspot link whose shared SoftAP IP
    /// now reaches a different board. A session never saved is only selected.
    private func open(_ row: BoardRow) {
        if let board = row.saved {
            workspace.run(from: .connection) { await viewModel.connectSavedBoard(board, sessions: sessions, boardStore: boardStore) }
        } else if let session = row.session {
            sessions.select(session)
        }
    }

    private var forgetTitle: String {
        guard let pendingForget else { return String(localized: "忘记璃奈板？") }
        return String(localized: "忘记“\(pendingForget.name)”？")
    }

    private func requestForget(_ row: BoardRow, name: String) {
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

    private func rowSubtitle(_ row: BoardRow) -> String {
        if let session = row.session, let transport = session.connection.transportKind,
           session.connection.connectionState == .connected {
            return transportLabel(transport)
        }
        switch row.saved?.preferredTransport {
        case "bluetooth": return String(localized: "蓝牙")
        case "hotspot": return String(localized: "热点直连")
        case .some: return String(localized: "家庭 Wi-Fi")
        case nil: return row.session.map { stateLabel($0.connection.connectionState) } ?? ""
        }
    }

    // MARK: Labels

    private func isInProgress(_ state: BoardConnectionState) -> Bool {
        switch state {
        case .connecting, .reconnecting: true
        case .connected, .disconnected, .failed: false
        }
    }

    private func stateColor(_ state: BoardConnectionState) -> Color {
        switch state {
        case .connected: .green
        case .connecting, .reconnecting: .orange
        case .failed: .red
        case .disconnected: .secondary
        }
    }

    private func transportLabel(_ kind: TransportKind) -> String {
        switch kind {
        case .bluetooth: String(localized: "蓝牙")
        case .wifi: String(localized: "家庭 Wi-Fi")
        case .hotspot: String(localized: "热点直连")
        }
    }

    private func stateLabel(_ state: BoardConnectionState) -> String {
        switch state {
        case .disconnected: String(localized: "未连接")
        case .connecting: String(localized: "连接中…")
        case .connected: String(localized: "已连接")
        case .reconnecting(let attempt): String(localized: "重连中(\(attempt))")
        case .failed: String(localized: "连接失败")
        }
    }
}

/// Marks the board the app is controlling wherever boards are listed.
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

    var body: some View {
        NavigationStack {
            Form {
                Section(network.ssid) {
                    if network.secure {
                        SecureField("密码", text: $workspace.passwordInput)
                    } else {
                        Text("开放网络，无需密码")
                    }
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
                        let ssid = network.ssid
                        let password = workspace.passwordInput
                        workspace.passwordInput = ""
                        workspace.networkForPassword = nil
                        let viewModel = workspace.connection
                        workspace.run(from: .network) { await viewModel.connectNetwork(ssid: ssid, password: password, connection: connection) }
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
