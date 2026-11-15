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
    @Environment(BoardSelectionStore.self) private var selectionStore
    @Environment(BoardRuntimeStore.self) private var runtimes: BoardRuntimeStore?
    @State private var isPicking = false

    /// F1: the group of the control target and any group this app runs.
    private var labelGroups: [BoardGroup] {
        [selectionStore.targetedGroup].compactMap { $0 } + (runtimes?.engagedGroups() ?? [])
    }

    var body: some View {
        Button { isPicking = true } label: {
            SettingsBoardPickerLabel(title: String(localized: "正在设置"),
                                     boardName: settingsBoard.current?.labelledName(in: labelGroups) ?? String(localized: "还没有璃奈板"),
                                     systemImage: inCategoryList ? "rectangle.badge.checkmark" : nil,
                                     fixedHeight: inCategoryList && SettingsColumnMetrics.isMac)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(SettingsColumnMetrics.isMac ? .highlight : .automatic)
        .accessibilityIdentifier("settings.configBoardPicker")
        // The category list's row (the split layout's sidebar) and the page
        // header's are counted apart: the stack keeps its list under the page.
        .statusProbe(inCategoryList ? "configBoardListPicker" : "configBoardPicker")
        .popover(isPresented: $isPicking) {
            SettingsBoardPickerList()
                .frame(minWidth: 300, minHeight: 320)
                // A few boards fit a popover on a phone too; with every slot
                // taken the rows need the height of a sheet.
                .presentationCompactAdaptation(settingsBoard.boards.count >= BoardGroup.maxMembers ? .sheet : .popover)
                .presentationDetents([.medium, .large])
        }
    }
}

/// What the picker row shows: "正在设置  ‹板名› ▾" on one line where both fit,
/// else the name on a line of its own under the caption. The category column
/// is narrow and this row is the only thing in it that says which board
/// Settings is about, so the name must not be squeezed to a few letters by a
/// long caption (Japanese) or a long board name.
struct SettingsBoardPickerLabel: View {
    let title: String
    let boardName: String
    /// The icon the row carries in the category list, like the rows around it.
    var systemImage: String?
    /// Always the two-line form with room for two lines of name, so the row's
    /// height does not depend on which board is chosen and the rows below it
    /// stay where they are. The Mac category column uses it.
    var fixedHeight = false

    var body: some View {
        HStack {
            if let systemImage {
                Label { texts } icon: { Image(systemName: systemImage) }
            } else {
                texts
            }
            Image(systemName: "chevron.up.chevron.down")
                .font(.footnote)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var texts: some View {
        if fixedHeight {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(boardName)
                    .lineLimit(2, reservesSpace: true)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            flexibleTexts
        }
    }

    private var flexibleTexts: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(title)
                Spacer(minLength: 12)
                Text(boardName).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            // Chosen whenever the line above is too long, so a name wider
            // than the row wraps here rather than losing its middle.
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(boardName)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Every known board, connected ones first. Board groups are not listed:
/// a group is set up on the 多板组 page, one board at a time here.
private struct SettingsBoardPickerList: View {
    @Environment(SettingsBoardStore.self) private var settingsBoard
    @Environment(SettingsWorkspace.self) private var workspace
    @Environment(BoardGroupStore.self) private var groupStore
    @Environment(BoardSelectionStore.self) private var selectionStore
    @Environment(BoardRuntimeStore.self) private var runtimes: BoardRuntimeStore?
    @Environment(\.dismiss) private var dismiss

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
                    workspace.isAddingBoard = true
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
        let target = selectionStore.resolvedTarget
        let currentID = settingsBoard.current?.id
        return ForEach(boards) { board in
            TargetRow(title: title(for: board), subtitle: subtitle(for: board),
                      isSelected: board.id == currentID,
                      note: settingsBoard.isControlled(board, target: target, groups: groupStore.groups)
                          ? "控制中" : nil) {
                settingsBoard.choose(board)
                dismiss()
            }
            .accessibilityIdentifier("settings.configBoard.\(board.id)")
        }
    }

    /// F1: a board of the targeted or a running group is named with it.
    private func title(for board: SettingsBoard) -> String {
        let groups = [selectionStore.targetedGroup].compactMap { $0 } + (runtimes?.engagedGroups() ?? [])
        return board.labelledName(in: groups)
    }

    /// The link and battery ("蓝牙 · 86%"), else "未连接".
    private func subtitle(for board: SettingsBoard) -> String {
        guard board.isConnected, let connection = board.session?.connection else {
            return String(localized: "未连接")
        }
        var parts = [connection.transportKind?.linkLabel ?? String(localized: "已连接")]
        if case .level(let percent) = connection.batteryReading { parts.append("\(percent)%") }
        return parts.joined(separator: " · ")
    }
}

/// A row of a list that picks one of several boards: a title, an optional
/// line about it and read-only note, and the checkmark on the chosen one.
struct TargetRow: View {
    let title: String
    var subtitle: String?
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
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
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
/// picker to change it in place. While the board is offline it says so and
/// leads to 连接方式与网络, the one per-board page that connects it.
struct SettingsBoardHeaderSection: View {
    /// The page the section is on.
    let page: SettingsCategory

    @Environment(SettingsBoardStore.self) private var settingsBoard
    @Environment(SettingsWorkspace.self) private var workspace
    @Environment(BoardRuntimeStore.self) private var runtimes
    @Environment(\.settingsSidebarIsVisible) private var sidebarIsVisible

    var body: some View {
        Section {
            // With the sidebar beside this page, its row is the one picker.
            if !sidebarIsVisible {
                SettingsBoardPickerRow()
            }
            // The config board is not the scope, and its record id is not a
            // physical board id: its mode is read by its link. An offline
            // board has no mode; the line below says it is not connected.
            if settingsBoard.current != nil,
               let mode = BoardModeBadge.text(for: runtimes.runtime(on: settingsBoard.connection)) {
                LabeledContent("模式") { Text(mode) }
                    .accessibilityIdentifier("settings.configBoard.mode")
            }
            if Self.hasLinkLine(on: page, current: settingsBoard.current), let current = settingsBoard.current {
                // One row for every link state: only its text and button change.
                let offline = Self.offlineBoard(on: page, current: current) != nil
                HStack {
                    Group {
                        if offline {
                            // The sidebar beside the page already names the board.
                            if sidebarIsVisible { Text("未连接") } else { Text("\(current.name) 未连接") }
                        } else {
                            Text("\(current.name) 已连接")
                        }
                    }
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier(offline ? "settings.configBoard.offline" : "settings.configBoard.online")
                    Spacer()
                    Button(SettingsCategory.network.title) { workspace.selection = .network }
                        .buttonStyle(.borderless)
                        .opacity(offline ? 1 : 0)
                        .disabled(!offline)
                        .accessibilityHidden(!offline)
                        .accessibilityIdentifier("settings.configBoard.openLink")
                }
            }
        }
    }

    /// Whether the page has the link line at all: it does not depend on the link.
    static func hasLinkLine(on page: SettingsCategory, current: SettingsBoard?) -> Bool {
        page != .network && current != nil
    }

    /// The board the "未连接" line is about, or `nil` for no line.
    /// 连接方式与网络 shows the link itself, right below the picker.
    static func offlineBoard(on page: SettingsCategory, current: SettingsBoard?) -> SettingsBoard? {
        guard page != .network, let current, !current.isConnected else { return nil }
        return current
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

private struct SettingsSidebarIsVisibleKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Whether the Settings category sidebar, with its config-board row, is
    /// on screen beside this page.
    var settingsSidebarIsVisible: Bool {
        get { self[SettingsSidebarIsVisibleKey.self] }
        set { self[SettingsSidebarIsVisibleKey.self] = newValue }
    }
}
