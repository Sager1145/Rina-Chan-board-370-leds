import SwiftUI
import RinaCore

/// "添加璃奈板", an action of the 连接 page: the three ways to reach a board
/// that is not in its list yet — BLE scan, home Wi-Fi (Bonjour + manual
/// host) and joining the board's own hotspot.
struct AddBoardView: View {
    @Environment(BoardSessionStore.self) private var sessions
    @Environment(BoardStore.self) private var boardStore
    @Bindable private var workspace: SettingsWorkspace
    @Bindable private var viewModel: ConnectionViewModel

    init(workspace: SettingsWorkspace) {
        self.workspace = workspace
        self.viewModel = workspace.connection
    }

    private var filteredPeripherals: [DiscoveredPeripheral] {
        let query = workspace.bluetoothFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return sessions.scanner.discoveredPeripherals }
        return sessions.scanner.discoveredPeripherals.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.id.uuidString.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        // Always in a sheet, so it keeps the system sheet ground and cells.
        Form {
            bluetoothSection
            homeWifiSection
            hotspotSection
        }
        .listSectionSpacing(.compact)
        .navigationTitle("添加璃奈板")
        // Bonjour browses while the page that lists it is on screen. A task
        // rather than onAppear/onDisappear: its cancellation always pairs
        // with its start, so the browser cannot be left running.
        .task {
            workspace.connectionPageAppeared()
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
            workspace.connectionPageDisappeared()
        }
        .task {
            // The phone can wander onto a different remembered board hotspot
            // (or off it entirely) while this page isn't visible; refresh the
            // cache whenever it (re)appears rather than trusting a stale join.
            await HotspotJoiner.revalidateLastJoinedSSID()
        }
        .errorAlert(workspace.addBoardConnectionError)
    }

    /// Adding a board never changes the scope: the board gets a session of
    /// its own (the first one takes over the empty launch session) and the
    /// shown board stays.
    private func addedSession(id: String, name: String) -> BoardSession {
        sessions.session(for: id, name: name)
    }

    // MARK: Bluetooth

    @ViewBuilder
    private var bluetoothSection: some View {
        Section {
            // A button, not a toggle: scanning is an action the user starts
            // and stops, and a switch implies a persistent setting that
            // survives leaving the page — it does not (connecting stops it).
            Button {
                workspace.markAddBoardAction()
                viewModel.toggleBLEScan(ble: sessions.scanner)
            } label: {
                HStack(spacing: 10) {
                    SwapSymbol(systemName: sessions.scanner.isScanning
                          ? "stop.circle.fill"
                          : "antenna.radiowaves.left.and.right")
                    Text(sessions.scanner.isScanning ? "停止扫描" : "扫描附近的璃奈板")
                        .swapText(sessions.scanner.isScanning)
                    Spacer()
                    if sessions.scanner.isScanning { ProgressView() }
                }
                .contentShape(Rectangle())
            }
            .accessibilityLabel(sessions.scanner.isScanning ? "停止扫描" : "扫描附近的璃奈板")
            .disabled(viewModel.isConnectingBLE)
            // A scan that waited for Bluetooth to start can still fail.
            .onChange(of: sessions.scanner.isScanning) {
                viewModel.scanStateChanged(scanner: sessions.scanner)
            }

            if sessions.scanner.isScanning && sessions.scanner.discoveredPeripherals.isEmpty {
                // The button already shows a spinner; a second one here would
                // read as two independent activities.
                Text("正在搜索…").foregroundStyle(.secondary)
            }

            if !sessions.scanner.isScanning && sessions.scanner.scanDidTimeOut {
                // Without this the spinner just vanishes and the user cannot
                // tell a finished scan from a crashed one.
                Text("扫描已在 \(Int(BLETransport.scanTimeoutSeconds)) 秒后自动停止，点按上方按钮可重新扫描。")
                    .foregroundStyle(.secondary)
            }

            TextField("按名称或设备编号筛选", text: $workspace.bluetoothFilter)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("bluetooth.deviceFilter")

            if !sessions.scanner.discoveredPeripherals.isEmpty && filteredPeripherals.isEmpty {
                Text("没有匹配的璃奈板，请修改筛选内容。")
                    .foregroundStyle(.secondary)
            }

            ForEach(filteredPeripherals) { peripheral in
                peripheralRow(peripheral)
            }
        } header: {
            Text("蓝牙").smallSectionHeading()
        }
    }

    @ViewBuilder
    private func peripheralRow(_ peripheral: DiscoveredPeripheral) -> some View {
        let target = sessions.existingSession(for: peripheral.id.uuidString)
        let isConnecting = target?.bleTransport.connectingPeripheralID == peripheral.id
        let isThisConnected = target?.connection.connectionState == .connected
        let isActive = target.map { $0.id == sessions.active.id } ?? false
        let isKnown = boardStore.boards.contains { $0.id == peripheral.id.uuidString }

        Button {
            workspace.runFromAddBoard {
                let target = addedSession(id: peripheral.id.uuidString, name: peripheral.name)
                guard target.connection.connectionState != .connected else { return }
                sessions.scanner.stopScan()
                await viewModel.connectBLE(peripheral, ble: target.bleTransport, connection: target.connection, boardStore: boardStore, sessions: sessions)
            }
        } label: {
            HStack(spacing: 12) {
                SignalBars(rssi: peripheral.rssi)
                    .foregroundStyle(isThisConnected ? Color.green : Color.accentColor)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(peripheral.name)
                            .foregroundStyle(.primary)
                        if isActive {
                            CurrentBoardBadge()
                        } else if isKnown {
                            Text("已保存")
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                    // The identifier suffix tells two boards apart before a
                    // scan response has delivered their names.
                    Text("\(peripheral.shortID) · \(peripheral.rssi) dBm")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                Spacer()

                if isConnecting {
                    HStack(spacing: 6) {
                        ProgressView()
                        Text("连接中")
                    }
                } else if isThisConnected {
                    Label("已连接", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Text("连接")
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .disabled(viewModel.isConnectingBLE)
    }

    // MARK: Home Wi-Fi

    @ViewBuilder
    private var homeWifiSection: some View {
        Section {
            ForEach(viewModel.bonjour.boards) { board in
                Button {
                    workspace.runFromAddBoard {
                        guard board.isResolved else { return }
                        let target = addedSession(id: board.serviceIdentity?.storageID ?? board.host ?? board.name,
                                                  name: board.displayName)
                        guard target.connection.connectionState != .connected else { return }
                        await viewModel.connectBonjour(board, connection: target.connection, boardStore: boardStore, sessions: sessions)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(board.displayName)
                            .lineLimit(1)
                        if let uuid = BoardUUID.canonical(board.uuid),
                           boardStore.boards.contains(where: { $0.physicalBoardID == uuid }) {
                            Text("已保存")
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.quaternary, in: Capsule())
                        }
                        Spacer()
                        if let host = board.host { Text(host).foregroundStyle(.secondary) }
                    }
                }
            }
            HStack {
                TextField("手动输入主机名或 IP", text: $viewModel.manualHost)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("连接") {
                    workspace.runFromAddBoard {
                        let host = viewModel.manualHost.trimmingCharacters(in: .whitespacesAndNewlines)
                        let target = addedSession(id: host, name: host)
                        guard target.connection.connectionState != .connected else { return }
                        await viewModel.connectManualHost(connection: target.connection, boardStore: boardStore, sessions: sessions)
                    }
                }
                .disabled(viewModel.manualHost.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        } header: {
            Text("家庭 Wi-Fi").smallSectionHeading()
        }
    }

    // MARK: Hotspot

    @ViewBuilder
    private var hotspotSection: some View {
        Section {
            Button {
                workspace.runFromAddBoard { await viewModel.connectHotspot(sessions: sessions, boardStore: boardStore, selects: false) }
            } label: {
                if isJoiningHotspot {
                    ProgressView()
                } else {
                    Text("加入璃奈板热点并连接")
                }
            }
            .disabled(isJoiningHotspot)

            if let status = directAPStatusText {
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("热点直连").smallSectionHeading()
        }
    }

    private var isJoiningHotspot: Bool {
        switch viewModel.directAPStage {
        case .joiningPhoneToBoardAP, .connectingToBoard:
            true
        case .idle, .connected, .failed:
            false
        }
    }

    /// `isJoiningHotspot` maps `.failed` to "not joining", which made the
    /// spinner disappear with the reason discarded.
    private var directAPStatusText: String? {
        Self.directAPStatusText(stage: viewModel.directAPStage,
                                connections: sessions.sessions.map(\.connection))
    }

    /// The join stage records the outcome of the last attempt. A later TCP
    /// disconnect does not change it, so success must also check the live
    /// carrier rather than reporting a stale completed join.
    @MainActor
    static func directAPStatusText(stage: ConnectionViewModel.DirectAPStage,
                                   connections: [BoardConnection]) -> String? {
        let hasConnectedHotspot = connections.contains {
            $0.transportKind == .hotspot && $0.connectionState == .connected
        }
        return switch stage {
        case .idle:
            hasConnectedHotspot ? String(localized: "已连接到板子（板载热点）") : nil
        case .joiningPhoneToBoardAP:
            nil
        case .connectingToBoard:
            String(localized: "正在连接板子…")
        case .connected:
            hasConnectedHotspot ? String(localized: "已连接到板子（板载热点）") : String(localized: "热点连接已断开，请重新连接")
        case .failed(let message):
            message
        }
    }
}

/// `AddBoardView` as the sheet 连接 and the config board picker open.
/// Presented from `SettingsView` so it survives the Settings layout changing
/// under it.
struct AddBoardSheet: View {
    @Bindable var workspace: SettingsWorkspace

    var body: some View {
        NavigationStack {
            AddBoardView(workspace: workspace)
                .toolbarTitleDisplayMode(.inline)
                .toolbar {
                    MenuToolbarItem(placement: .confirmationAction) {
                        Button("完成") { workspace.isAddingBoard = false }
                            .accessibilityIdentifier("settings.addBoard.done")
                    }
                }
        }
        // `.contain` keeps the page's own identifiers.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.addBoard")
    }
}

/// Four bars mapped from RSSI. Thresholds are the usual BLE rules of thumb:
/// > -55 dBm is touching distance, < -85 dBm is barely reachable.
private struct SignalBars: View {
    let rssi: Int

    var body: some View {
        let level: Int = switch rssi {
        case (-55)...: 4
        case (-67)..<(-55): 3
        case (-80)..<(-67): 2
        case (-90)..<(-80): 1
        default: 0
        }
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...4, id: \.self) { bar in
                RoundedRectangle(cornerRadius: 1)
                    .fill(bar <= level ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                    .frame(width: 3, height: CGFloat(4 + bar * 3))
            }
        }
        .frame(height: 16)
        .accessibilityLabel("信号强度 \(level) 格，\(rssi) dBm")
    }
}
