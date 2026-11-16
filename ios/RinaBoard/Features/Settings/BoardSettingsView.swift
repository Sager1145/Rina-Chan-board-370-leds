import SwiftUI
import RinaCore

/// "璃奈板信息" category (design guide §33, §35): the config board's name, what
/// it reports (device, firmware, protocol), and its maintenance actions —
/// the only place Settings offers them. Brightness, color and interval stay
/// in the Control Center: its drafts are not board facts.
struct BoardSettingsView: View {
    @Environment(SettingsBoardStore.self) private var settingsBoard
    @Environment(BoardStore.self) private var boardStore
    @Environment(BoardGroupStore.self) private var groupStore
    @Environment(SettingsWorkspace.self) private var workspace

    /// Shown beside the category list without the user having opened it: reads
    /// nothing from the board.
    var isPassive = false

    /// The config board's link, not the one the other pages control.
    private var connection: BoardConnection { settingsBoard.connection }
    private var isConnected: Bool { connection.connectionState == .connected }
    private var viewModel: ConnectionViewModel { workspace.connection }
    private var bluetoothRSSI: Int? {
        guard case .bluetooth = connection.transportKind else { return nil }
        return settingsBoard.current?.session?.bleTransport.connectedRSSI
    }

    /// One connected board session; `nil` while disconnected.
    private var boardDetailsKey: ConnectionViewModel.BoardDetailsKey? {
        guard isConnected else { return nil }
        return .init(connection: ObjectIdentifier(connection), generation: connection.connectionGeneration)
    }

    private struct PageTaskID: Hashable {
        let board: ConnectionViewModel.BoardDetailsKey?
        let isPassive: Bool
    }

    var body: some View {
        Form {
            Group {
                SettingsBoardHeaderSection(page: .board)

                BoardNameSection(viewModel: viewModel, isConnected: isConnected) {
                    guard let session = settingsBoard.current?.session else { return }
                    workspace.renameBoard(session, boardStore: boardStore, groupStore: groupStore)
                } restoreDefault: {
                    workspace.confirmBoardRestoreName = true
                }

                Section {
                    LabeledContent("设备", value: connection.status?.device ?? "—")
                    LabeledContent("固件版本", value: viewModel.boardFirmware ?? "—")
                    LabeledContent("固件构建") {
                        Text(viewModel.boardBuild ?? "—").font(.callout.monospaced()).foregroundStyle(.secondary)
                    }
                    LabeledContent("协议版本", value: connection.protocolVersion.map(String.init) ?? "—")
                    // Only a Bluetooth link has a signal strength; a Mac keeps
                    // the row so the page does not change height with the carrier.
                    if connection.transportKind == .bluetooth {
                        LabeledContent("蓝牙信号强度",
                                       value: bluetoothRSSI.map { "\($0) dBm" } ?? "—")
                    } else if SettingsColumnMetrics.isMac {
                        LabeledContent("蓝牙信号强度", value: String(localized: "不适用"))
                    }
                    LabeledContent("刷新耗时",
                                   value: connection.status?.renderer?.ledRefreshUs.map { "\($0) µs" } ?? "—")
                }
                .monospacedDigit()

                Section {
                    // The dialogs are attached in `SettingsView`, above the
                    // layout switch, so a resize cannot dismiss them.
                    Button("重启此面板", systemImage: "arrow.clockwise") {
                        workspace.confirmBoardReboot = true
                    }
                    .disabled(!isConnected)

                    Button("清空此面板的用户表情", systemImage: "trash", role: .destructive) {
                        workspace.confirmBoardClearFaces = true
                    }
                    .disabled(!isConnected || workspace.isClearingBoardFaces)
                } header: {
                    Text("维护").smallSectionHeading()
                } footer: {
                    // This page has no log: the clear reports here.
                    if let status = workspace.boardMaintenanceStatus {
                        Text(status).accessibilityIdentifier("settings.board.maintenanceStatus")
                    }
                }
            }
            .rinaTranslucentRows()
        }
        .listSectionSpacing(.compact)
        .rinaScrollBackground()
        .navigationTitle(SettingsCategory.board.title(for: settingsBoard.current))
        // Keyed on the board session, and the model remembers which session
        // it last loaded, so the page being rebuilt by a resize neither wipes
        // a half-typed name nor reloads what it already has.
        .task(id: PageTaskID(board: boardDetailsKey, isPassive: isPassive)) {
            guard !isPassive else {
                viewModel.clearBoardDetails(unlessFor: boardDetailsKey)
                return
            }
            await viewModel.loadBoardDetails(for: boardDetailsKey, connection: connection)
        }
        .errorAlert(workspace.connectionError(for: .board))
    }
}

/// The board's own name (`set_name`), kept on the board and advertised over
/// BLE and Bonjour.
private struct BoardNameSection: View {
    @Bindable var viewModel: ConnectionViewModel
    let isConnected: Bool
    let save: () -> Void
    /// Asks first: the custom name is gone once the board takes the default.
    let restoreDefault: () -> Void

    private var trimmedName: String {
        viewModel.boardNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// UTF-8 bytes: the unit of the limit (what the scan response carries).
    private var nameBytes: Int { trimmedName.utf8.count }

    /// Empty is valid: saving it restores the default name.
    private var nameIsValid: Bool {
        switch DeviceNameValidator.validateDeviceName(trimmedName) {
        case .valid, .empty: return true
        case .tooLong, .invalidCharacters: return false
        }
    }

    var body: some View {
        Section {
            HStack(spacing: 8) {
                TextField("璃奈板名称", text: $viewModel.boardNameInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(!isConnected || viewModel.isRenamingBoard)
                // Not cut while typing (that would break pinyin and other
                // marked-text input); over the limit, the count turns red and
                // Save is disabled, so no name over the limit is ever sent.
                Text(verbatim: "\(nameBytes)/\(RinaLinkConstants.maxDeviceNameBytes)")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(nameIsValid ? Color.secondary : Color.red)
                    .lineLimit(1)
                    .accessibilityLabel(Text(String(
                        format: NSLocalizedString("已输入 %1$lld 字节，上限 %2$lld 字节", comment: "board name length counter in UTF-8 bytes, spoken"),
                        Int64(nameBytes), Int64(RinaLinkConstants.maxDeviceNameBytes))))
            }

            Button {
                save()
            } label: {
                if viewModel.isRenamingBoard {
                    ProgressView()
                } else {
                    Text("保存名称")
                }
            }
            .disabled(!isConnected || viewModel.isRenamingBoard || !nameIsValid)

            if viewModel.boardHasCustomName {
                Button("恢复默认名称", role: .destructive, action: restoreDefault)
                .disabled(!isConnected || viewModel.isRenamingBoard)
            }

            if let defaultName = viewModel.boardDefaultName {
                LabeledContent("默认名称", value: defaultName)
            }
            if let status = viewModel.boardNameStatus {
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
        } header: {
            Text("璃奈板名称").smallSectionHeading()
        } footer: {
            Text("名称最多 27 字节：约 9 个中文字或 27 个英文字符")
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }
}
