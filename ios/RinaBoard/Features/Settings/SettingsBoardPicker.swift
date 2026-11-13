import SwiftUI
import RinaCore

/// The "正在设置 ‹板名›" row: says which board the "此璃奈板" pages are about
/// and opens the list to pick another. It reads and writes
/// `SettingsBoardStore` only — the board the other pages control is neither
/// consulted nor changed, and picking sends nothing to any board.
struct SettingsBoardPickerRow: View {
    /// In the category list the row carries an icon like the categories
    /// around it; at the top of a page it is a plain row.
    var inCategoryList = false

    @Environment(SettingsBoardStore.self) private var settingsBoard
    @State private var isPicking = false

    var body: some View {
        Button { isPicking = true } label: {
            HStack {
                if inCategoryList {
                    Label("正在设置", systemImage: "rectangle.badge.checkmark")
                } else {
                    Text("正在设置")
                }
                Spacer()
                Text(settingsBoard.current?.name ?? String(localized: "还没有璃奈板"))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("settings.configBoardPicker")
        .popover(isPresented: $isPicking) {
            SettingsBoardPickerList()
                .frame(minWidth: 300, minHeight: 320)
                // A handful of boards fits a popover on a phone too; more
                // than that needs the height of a sheet to scroll in.
                .presentationCompactAdaptation(settingsBoard.boards.count > 5 ? .sheet : .popover)
                .presentationDetents([.medium, .large])
        }
    }
}

/// Every known board, connected ones first. Board groups are not listed:
/// a group is set up on the 多板组 page, one board at a time here.
private struct SettingsBoardPickerList: View {
    @Environment(SettingsBoardStore.self) private var settingsBoard
    @Environment(SettingsWorkspace.self) private var workspace
    @Environment(BoardGroupStore.self) private var groupStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage(ControlTargetKey.groupID) private var controlTargetGroupIDStorage = ""

    var body: some View {
        let connected = settingsBoard.connected
        let offline = settingsBoard.offline
        List {
            if !connected.isEmpty {
                Section { rows(connected) } header: { Text("已连接").smallSectionHeading() }
            }
            if !offline.isEmpty {
                Section { rows(offline) } header: { Text("未连接").smallSectionHeading() }
            }
            Section {
                Button("添加璃奈板…", systemImage: "plus") {
                    dismiss()
                    workspace.selection = .addBoard
                }
                .accessibilityIdentifier("settings.configBoardPicker.add")
            } footer: {
                Text("这里只决定设置页显示哪一块璃奈板的设置，不改变其他页面控制的对象。")
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .accessibilityIdentifier("settings.configBoardPicker.list")
    }

    private func rows(_ boards: [SettingsBoard]) -> some View {
        let target = ControlTarget.resolved(storedGroupIDString: controlTargetGroupIDStorage, in: groupStore)
        let currentID = settingsBoard.current?.id
        return ForEach(boards) { board in
            TargetRow(title: board.name, subtitle: subtitle(for: board),
                      isSelected: board.id == currentID,
                      note: settingsBoard.isControlled(board, target: target, groups: groupStore.groups)
                          ? "控制中" : nil) {
                settingsBoard.choose(board)
                dismiss()
            }
            .accessibilityIdentifier("settings.configBoard.\(board.id)")
        }
    }

    /// "舞台拼接 · 第 2 块" for a member of a stitched group, else the link
    /// and battery ("蓝牙 · 86%"), else "未连接".
    private func subtitle(for board: SettingsBoard) -> String {
        for group in groupStore.groups where group.mode == .stitched {
            if let slot = board.slot(in: group) {
                return String(format: NSLocalizedString("%1$@ · 第 %2$lld 块",
                                                        comment: "stitched group name, the board's place in it"),
                              group.name, Int64(slot + 1))
            }
        }
        guard board.isConnected, let connection = board.session?.connection else {
            return String(localized: "未连接")
        }
        var parts: [String] = []
        switch connection.transportKind {
        case .bluetooth: parts.append(String(localized: "蓝牙"))
        case .wifi: parts.append(String(localized: "家庭 Wi-Fi"))
        case .hotspot: parts.append(String(localized: "热点直连"))
        case nil: parts.append(String(localized: "已连接"))
        }
        if case .level(let percent) = connection.batteryReading { parts.append("\(percent)%") }
        return parts.joined(separator: " · ")
    }
}

/// A row of a list that picks one of several boards: a title, a line about
/// it, an optional read-only note, and the checkmark on the chosen one.
struct TargetRow: View {
    let title: String
    let subtitle: String
    let isSelected: Bool
    var note: LocalizedStringKey?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if let note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "checkmark")
                    .fontWeight(.semibold)
                    .foregroundStyle(.tint)
                    .opacity(isSelected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The top of every "此璃奈板" page: which board the page is about, with the
/// picker to change it in place, and how to reach the board while it is
/// offline.
struct SettingsBoardHeaderSection: View {
    /// The page the section is on, so a failed connect alerts there.
    let page: SettingsCategory

    @Environment(SettingsBoardStore.self) private var settingsBoard
    @Environment(SettingsWorkspace.self) private var workspace
    @Environment(BoardSessionStore.self) private var sessions
    @Environment(BoardStore.self) private var boardStore

    var body: some View {
        Section {
            SettingsBoardPickerRow()
            if let board = settingsBoard.current, !board.isConnected {
                HStack {
                    Text("\(board.name) 未连接")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settings.configBoard.offline")
                    Spacer()
                    if isDialling(board) {
                        ProgressView()
                    } else if let saved = board.saved {
                        Button("连接") {
                            workspace.connect(saved, from: page, sessions: sessions, boardStore: boardStore)
                        }
                        .buttonStyle(.borderless)
                        .disabled(workspace.connection.connectingSavedBoardID != nil
                                  || workspace.connection.isConnectingBLE)
                        .accessibilityIdentifier("settings.configBoard.connect")
                    }
                }
            }
        }
    }

    private func isDialling(_ board: SettingsBoard) -> Bool {
        if let saved = board.saved, workspace.connection.connectingSavedBoardID == saved.id { return true }
        switch board.session?.connection.connectionState {
        case .connecting, .reconnecting: return true
        case .connected, .disconnected, .failed, nil: return false
        }
    }
}

extension SettingsCategory {
    /// "璃奈板信息 · ‹板名›": a per-board page names the board it is about.
    @MainActor
    func title(for board: SettingsBoard?) -> Text {
        guard let board else { return Text(title) }
        return Text(title) + Text(verbatim: " · \(board.name)")
    }
}
