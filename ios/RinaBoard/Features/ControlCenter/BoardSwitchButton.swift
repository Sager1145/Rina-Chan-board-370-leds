import SwiftUI
import RinaCore

/// One line of the board-switch list.
struct BoardSwitchRow: Identifiable, Equatable {
    let choice: ControlTargetChoice
    /// A board's name with its group and position, or a group's name.
    let title: String
    /// A group's run mode (拼接 / 同步); nil for a board.
    let runMode: String?
    let isChecked: Bool
    /// A saved board with no live connection. Never true for a group.
    let isOffline: Bool
    var id: ControlTargetChoice { choice }

    /// What the list says under the title: a group's run mode, or that a
    /// board is not connected. Nothing under a connected board.
    var subtitle: String? {
        runMode ?? (isOffline ? String(localized: "未连接") : nil)
    }
}

/// The board-switch list's lines, from the same entries the menu-bar "面板"
/// menu and the "控制对象" menu show (`ControlTargetSwitcher.entries`): boards
/// first, then groups, each with what the list says under its title.
enum BoardSwitchList {
    static func rows(entries: [ControlTargetEntry],
                     isBoardOnline: (String) -> Bool) -> (boards: [BoardSwitchRow], groups: [BoardSwitchRow]) {
        var boards: [BoardSwitchRow] = [], groups: [BoardSwitchRow] = []
        for entry in entries {
            switch entry.choice {
            case .board(let id):
                boards.append(BoardSwitchRow(choice: entry.choice, title: entry.title, runMode: nil,
                                             isChecked: entry.isChecked, isOffline: !isBoardOnline(id)))
            case .currentSingle:
                // Listed only while a board that is not saved is connected.
                boards.append(BoardSwitchRow(choice: entry.choice, title: entry.title, runMode: nil,
                                             isChecked: entry.isChecked, isOffline: false))
            case .group:
                groups.append(BoardSwitchRow(choice: entry.choice, title: entry.title, runMode: entry.detail,
                                             isChecked: entry.isChecked, isOffline: false))
            }
        }
        return (boards, groups)
    }
}

/// The round button at the trailing end of the control centre's row. A tap
/// pops up the boards and groups; choosing one makes it the "控制对象" target
/// through `ControlTargetSwitcher`, exactly as the other two menus do: it
/// changes what the pages look at and sends no board anything.
@available(iOS 26.0, *)
struct BoardSwitchButton: View {
    @Environment(ControlTargetSwitcher.self) private var switcher
    @Environment(BoardSessionStore.self) private var sessions
    @Environment(BoardGroupStore.self) private var groupStore

    private var rows: (boards: [BoardSwitchRow], groups: [BoardSwitchRow]) {
        let boardRows = switcher.boardRows
        return BoardSwitchList.rows(entries: switcher.entries) { id in
            guard let sessionID = boardRows.first(where: { $0.id == id })?.sessionID else { return false }
            return sessions.sessions.first(where: { $0.id == sessionID })?
                .connection.connectionState == .connected
        }
    }

    var body: some View {
        let rows = rows
        Menu {
            Section("单板") {
                if rows.boards.isEmpty {
                    Text("还没有保存的面板")
                }
                ForEach(rows.boards) { row in
                    line(row, systemImage: "rectangle")
                }
            }
            if !rows.groups.isEmpty {
                Section("多板组") {
                    ForEach(rows.groups) { row in
                        line(row, systemImage: groupSymbol(row))
                    }
                }
            }
        } label: {
            // The label slot sets the native chrome's size, as on the row's
            // other buttons; the symbol is laid over it.
            Color.clear
                .frame(width: BoardControlCenterAccessory.toolbarLabelSlot.width,
                       height: BoardControlCenterAccessory.toolbarLabelSlot.height)
                .overlay {
                    Image(systemName: "rectangle.2.swap")
                        .font(.subheadline.weight(.semibold))
                        .fixedSize()
                }
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .buttonSizing(.flexible)
        .frame(width: AppLayout.minimumTapTarget, height: AppLayout.minimumTapTarget)
        .controlSize(.large)
        .disabled(switcher.isSwitching)
        .accessibilityLabel("切换面板")
        .accessibilityValue(Text(verbatim: (rows.boards + rows.groups).first(where: \.isChecked)?.title ?? ""))
        .accessibilityIdentifier("controlCenter.boardSwitch")
    }

    private func groupSymbol(_ row: BoardSwitchRow) -> String {
        guard case .group(let id) = row.choice,
              let group = groupStore.groups.first(where: { $0.id == id }) else { return "rectangle.split.3x1" }
        return GroupRunMode.decide(for: group, engaged: false, page: nil).symbolName
    }

    /// A Toggle is a native checkmark line in a menu. Its setter ignores the
    /// new value: a tap always selects the line, as in the menu-bar menu.
    private func line(_ row: BoardSwitchRow, systemImage: String) -> some View {
        Toggle(isOn: Binding(
            get: { row.isChecked },
            set: { _ in switcher.select(row.choice) }
        )) {
            // In a menu a second Text is the line's subtitle.
            Text(verbatim: row.title)
            if let subtitle = row.subtitle { Text(verbatim: subtitle) }
            Image(systemName: systemImage)
        }
    }
}
