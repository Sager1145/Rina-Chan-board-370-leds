import SwiftUI
import RinaCore

/// One line of the board-switch list.
struct BoardSwitchRow: Identifiable, Equatable {
    let choice: ControlTargetChoice
    /// A board's name, or a group's name.
    let title: String
    /// Where a board sits in a group it is shown under ("Test · 3 boards 1/3"); nil
    /// when the entry's title is only the name.
    var membership: String? = nil
    /// A group's run mode (拼接 / 同步); nil for a board.
    let runMode: String?
    let isChecked: Bool
    /// A saved board with no live connection. Never true for a group.
    let isOffline: Bool
    var id: ControlTargetChoice { choice }

    /// What the list says under the title, so every line is one line of
    /// title: a board's group and place, a group's run mode, or that a board
    /// is not connected. Nothing under a connected board outside a group.
    var subtitle: String? {
        let parts = [membership, runMode, isOffline ? String(localized: "未连接") : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// The board-switch list's lines, from the same entries the menu-bar "面板"
/// menu and the "控制对象" menu show (`ControlTargetSwitcher.entries`): boards
/// first, then groups, each with what the list says under its title.
enum BoardSwitchList {
    /// `boardName` is a saved board's own name by its row id: an entry's title
    /// is that name followed by its group and place, and the list keeps the
    /// name as the title and the rest as the line under it.
    static func rows(entries: [ControlTargetEntry],
                     isBoardOnline: (String) -> Bool,
                     boardName: (String) -> String? = { _ in nil }) -> (boards: [BoardSwitchRow], groups: [BoardSwitchRow]) {
        var boards: [BoardSwitchRow] = [], groups: [BoardSwitchRow] = []
        for entry in entries {
            switch entry.choice {
            case .board(let id):
                let (title, membership) = split(entry.title, name: boardName(id))
                boards.append(BoardSwitchRow(choice: entry.choice, title: title, membership: membership, runMode: nil,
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

    /// "Name · Group 1/3" as ("Name", "Group 1/3"); a title that does not
    /// start with the name stays whole.
    static func split(_ title: String, name: String?) -> (title: String, membership: String?) {
        guard let name, !name.isEmpty, title.hasPrefix(name), title.count > name.count else { return (title, nil) }
        let rest = title.dropFirst(name.count).drop { $0 == " " || $0 == "·" }
        return rest.isEmpty ? (title, nil) : (name, String(rest))
    }
}

/// The "单板" and "多板组" sections of a board-switch menu: every saved board
/// (and a connected one that is not saved), then every group, one line each
/// with its place or run mode under the name. The round button's popup and
/// the control centre's "控制对象" menu are both these sections, so they list
/// the same targets and a pick does the same thing in both.
struct BoardSwitchMenuSections: View {
    @Environment(ControlTargetSwitcher.self) private var switcher
    @Environment(BoardSessionStore.self) private var sessions
    @Environment(BoardGroupStore.self) private var groupStore

    private var rows: (boards: [BoardSwitchRow], groups: [BoardSwitchRow]) {
        let boardRows = switcher.boardRows
        func row(_ id: String) -> ControlTargetBoardRow? { boardRows.first(where: { $0.id == id }) }
        return BoardSwitchList.rows(entries: switcher.entries, isBoardOnline: { id in
            guard let sessionID = row(id)?.sessionID else { return false }
            return sessions.sessions.first(where: { $0.id == sessionID })?
                .connection.connectionState == .connected
        }, boardName: { row($0)?.preferredBoard.name })
    }

    var body: some View {
        let rows = rows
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
    }

    private func groupSymbol(_ row: BoardSwitchRow) -> String {
        guard case .group(let id) = row.choice,
              let group = groupStore.groups.first(where: { $0.id == id }) else { return "rectangle.split.3x1" }
        return GroupRunMode.decide(for: group, engaged: false, page: nil).symbolName
    }

    /// A Toggle is a native checkmark line in a menu. A tap on the line that is
    /// checked NOW does nothing (it would re-dial a saved board that is not
    /// connected); a tap on any other line selects it. "Now" is read from the
    /// switcher at the tap, not from the row drawn when the menu opened, so a
    /// target that changed while the menu was open cannot swallow the pick.
    private func line(_ row: BoardSwitchRow, systemImage: String) -> some View {
        Toggle(isOn: Binding(
            get: { row.isChecked },
            set: { _ in
                guard switcher.entries.first(where: \.isChecked)?.choice != row.choice else { return }
                switcher.select(row.choice)
            }
        )) {
            // In a menu a second Text is the line's subtitle.
            Text(verbatim: row.title)
            if let subtitle = row.subtitle { Text(verbatim: subtitle) }
            Image(systemName: systemImage)
        }
    }
}

/// The round button at the trailing end of the control centre's row. A tap
/// pops up the boards and groups; choosing one makes it the "控制对象" target
/// through `ControlTargetSwitcher`, exactly as the other two menus do: it
/// changes what the pages look at and sends no board anything.
@available(iOS 26.0, *)
struct BoardSwitchButton: View {
    @Environment(ControlTargetSwitcher.self) private var switcher

    private var checkedTitle: String {
        guard let row = switcher.entries.first(where: \.isChecked) else { return "" }
        return row.title
    }

    var body: some View {
        Menu {
            BoardSwitchMenuSections()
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
        .accessibilityValue(Text(verbatim: checkedTitle))
        .accessibilityIdentifier("controlCenter.boardSwitch")
    }
}
