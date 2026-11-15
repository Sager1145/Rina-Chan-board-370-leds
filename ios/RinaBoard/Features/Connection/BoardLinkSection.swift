import SwiftUI
import RinaCore

/// The config board's link, on "连接方式与网络": its state, the carrier it
/// uses, and connecting or disconnecting it. With the rows of the 连接 list
/// this is the only place in Settings that dials or drops a board, and the
/// page the Control Center's "在设置中连接" link lands on.
struct BoardLinkSection: View {
    @Environment(SettingsWorkspace.self) private var workspace
    @Environment(SettingsBoardStore.self) private var settingsBoard
    @Environment(BoardSessionStore.self) private var sessions
    @Environment(BoardStore.self) private var boardStore
    @Environment(BoardGroupStore.self) private var groupStore
    @Environment(BoardGroupPlayback.self) private var coordinator
    @Environment(BoardRuntimeStore.self) private var runtimes
    @Environment(BoardSelectionStore.self) private var selectionStore

    private var viewModel: ConnectionViewModel { workspace.connection }
    private var board: SettingsBoard? { settingsBoard.current }
    private var connection: BoardConnection { settingsBoard.connection }
    private var isConnected: Bool { connection.connectionState == .connected }

    var body: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "rectangle.on.rectangle")
                    .font(.title2)
                    .foregroundStyle(stateColor)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(board?.labelledName(in: [selectionStore.targetedGroup].compactMap { $0 } + runtimes.engagedGroups())
                     ?? String(localized: "未选择璃奈板"))
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if connection.connectionState.isInProgress { ProgressView() }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("connection.currentBoard")

            let reason = connection.lastError.flatMap { isConnected ? nil : $0 }
            let isFailed: Bool = { if case .failed = connection.connectionState { true } else { false } }()
            let retryApplies = board != nil && connection.canRetry && !isConnected
            let stoppedShown = retryApplies && !connection.isAutomaticReconnectEnabled
            if SettingsColumnMetrics.isMac {
                // One row on a Mac, with room for what it may say, so the
                // picker below does not move when the state changes.
                VStack(alignment: .leading, spacing: 2) {
                    Text(reason ?? " ")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(reason == nil ? "connection.failureReasonSlot" : "connection.failureReason")
                    Text(reason != nil && isFailed ? String(localized: "请重新尝试连接") : " ")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(stoppedShown ? String(localized: "自动重试已停止") : " ")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier(stoppedShown ? "connection.automaticRetryStopped" : "connection.automaticRetrySlot")
                    if board != nil {
                        retryButtons(retryApplies: retryApplies)
                            .opacity(retryApplies ? 1 : 0)
                            .disabled(!retryApplies)
                            .accessibilityHidden(!retryApplies)
                    }
                }
                .frame(minHeight: 96, alignment: .topLeading)
            } else {
                // iPhone and iPad: a row only when it has something to say.
                if let reason {
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        // A long refusal wraps to every line it needs.
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("connection.failureReason")
                    // Only once the app has given up: while it is still
                    // retrying on its own, lastError is set too.
                    if isFailed {
                        Text("请重新尝试连接")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                if retryApplies {
                    retryButtons(retryApplies: true)
                    if stoppedShown {
                        Text("自动重试已停止")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("connection.automaticRetryStopped")
                    }
                }
            }

            // A board not dialled since launch has no session, and so no
            // carrier to switch yet.
            if let session = board?.session {
                HStack {
                    Picker("连接方式", selection: transportBinding(for: session)) {
                        Text("蓝牙").tag(ConnectionViewModel.TransportSelection.bluetooth)
                            .disabled(!viewModel.canSelectTransport(.bluetooth, session: session, boardStore: boardStore))
                        Text("家庭 Wi-Fi").tag(ConnectionViewModel.TransportSelection.wifi)
                            .disabled(!viewModel.canSelectTransport(.wifi, session: session, boardStore: boardStore))
                        Text("热点直连").tag(ConnectionViewModel.TransportSelection.hotspot)
                            .disabled(!viewModel.canSelectTransport(.hotspot, session: session, boardStore: boardStore))
                    }
                    .disabled(viewModel.isSwitchingTransport)
                    .accessibilityIdentifier("connection.transport")
                    if viewModel.isSwitchingTransport { ProgressView() }
                }
            }

            if isConnected || connection.connectionState.isInProgress {
                // Also while connecting or retrying: disconnecting is how a
                // user stops a board that is off from being redialled.
                Button("断开", role: .destructive) {
                    let target = connection
                    breakingStitch(.disconnect) { target.disconnect(userInitiated: true) }
                }
                    .accessibilityIdentifier("connection.disconnect")
            } else if let saved = board?.saved {
                Button("连接") {
                    workspace.connect(saved, from: .network, sessions: sessions, boardStore: boardStore)
                }
                // `connectSavedBoard` ignores a request while another
                // connect is in flight, so the button says so.
                .disabled(viewModel.isDialling)
                .accessibilityIdentifier("connection.connect")
            } else if board == nil {
                Button("添加璃奈板…") { workspace.isAddingBoard = true }
            }
        } header: {
            Text("连接").smallSectionHeading()
        }
    }

    private func retryButtons(retryApplies: Bool) -> some View {
        HStack {
            Button("立即重试") {
                let target = connection
                workspace.run(from: .network) {
                    _ = await target.retryNow()
                }
            }
            .disabled(viewModel.isSwitchingTransport)
            .accessibilityIdentifier("connection.retryNow")

            // Not destructive: "立即重试" takes it back. On a Mac the button
            // keeps its place and is only disabled and hidden.
            if SettingsColumnMetrics.isMac || connection.isAutomaticReconnectEnabled {
                Button("停止自动重试") {
                    connection.stopAutomaticReconnect()
                }
                .opacity(connection.isAutomaticReconnectEnabled ? 1 : 0)
                .disabled(!connection.isAutomaticReconnectEnabled)
                .accessibilityHidden(!connection.isAutomaticReconnectEnabled)
                .accessibilityIdentifier("connection.stopAutomaticRetry")
            }
        }
        .buttonStyle(.borderless)
    }

    /// Asks first when the board plays in a stitch, which the action takes
    /// it out of.
    private func breakingStitch(_ action: SettingsWorkspace.StitchBreakingAction,
                                connection target: BoardConnection? = nil,
                                then run: @escaping @MainActor () -> Void) {
        let target = target ?? connection
        workspace.breakingStitch(
            action, boardName: board?.name ?? String(localized: "此璃奈板"),
            membership: workspace.stitchedMembership(of: target, runtimes: runtimes,
                                                     coordinator: coordinator, groupStore: groupStore),
            then: run)
    }

    private func transportBinding(for session: BoardSession) -> Binding<ConnectionViewModel.TransportSelection> {
        Binding(
            get: { viewModel.selectedTransport(for: session) },
            set: { selection in
                // Only a real change of carrier takes the board away.
                let changes = selection != viewModel.selectedTransport(for: session)
                let run = { @MainActor in
                    workspace.run(from: .network) { [viewModel] in
                        await viewModel.selectTransport(
                            selection, session: session, sessions: sessions, boardStore: boardStore,
                            isShown: { [settingsBoard] in settingsBoard.current?.session === $0 })
                    }
                }
                if changes {
                    breakingStitch(.switchLink, connection: session.connection, then: run)
                } else {
                    run()
                }
            }
        )
    }

    /// "蓝牙 · 已连接"; just the state while no transport is chosen. The
    /// failure reason is its own row, so `.failed` does not repeat it.
    private var subtitle: String {
        let state = connection.connectionState.linkLabel
        guard let transport = connection.transportKind else { return state }
        return "\(transport.linkLabel) · \(state)"
    }

    private var stateColor: Color {
        switch connection.connectionState {
        case .connected: .green
        case .connecting, .reconnecting: .orange
        case .failed: .red
        case .disconnected: .secondary
        }
    }
}

extension ConnectionViewModel {
    /// A saved-board or Bluetooth connect is in flight; another is ignored
    /// until it ends.
    var isDialling: Bool { connectingSavedBoardID != nil || isConnectingBLE }
}

extension BoardConnectionState {
    /// Dialling, or redialling after a drop.
    var isInProgress: Bool {
        switch self {
        case .connecting, .reconnecting: true
        case .connected, .disconnected, .failed: false
        }
    }

    var linkLabel: String {
        switch self {
        case .disconnected: String(localized: "未连接")
        case .connecting: String(localized: "连接中…")
        case .connected: String(localized: "已连接")
        case .reconnecting(let attempt): String(localized: "重连中(\(attempt))")
        case .failed: String(localized: "连接失败")
        }
    }
}

extension TransportKind {
    var linkLabel: String {
        switch self {
        case .bluetooth: String(localized: "蓝牙")
        case .wifi: String(localized: "家庭 Wi-Fi")
        case .hotspot: String(localized: "热点直连")
        }
    }
}
