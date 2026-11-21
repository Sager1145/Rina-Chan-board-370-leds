import SwiftUI
import RinaCore

/// The page behind the "正在设置" row: the boards Settings can configure, one
/// row each, the current one checked. Tapping a board makes it the Settings
/// board and nothing else: the board the other tabs control is untouched and
/// nothing is sent to any board. Every row is a plain value
/// (`SettingsBoardRowSnapshot`) built in one pass.
struct SettingsBoardPage: View {
    @Environment(SettingsBoardStore.self) private var settingsBoard
    @Environment(SettingsWorkspace.self) private var workspace
    @Environment(BoardGroupStore.self) private var groupStore
    /// Beside the category list the page stays up after a choice; alone in
    /// the one-column layout it goes back.
    @Environment(\.settingsSidebarIsVisible) private var sidebarIsVisible

    var body: some View {
        let rows = settingsBoard.rowSnapshots(groups: groupStore.groups)
        Form {
            Group {
                if rows.isEmpty {
                    emptySection
                } else {
                    Section {
                        ForEach(rows) { row in boardRow(row) }
                    } footer: {
                        Text("这里只决定设置页显示哪一块璃奈板的设置，不改变其他页面控制的对象。")
                    }
                    Section {
                        Button("添加璃奈板…", systemImage: "plus") { workspace.isAddingBoard = true }
                            .accessibilityIdentifier("settings.configBoardPicker.add")
                    }
                }
            }
            .rinaTranslucentRows()
        }
        .listSectionSpacing(.compact)
        .rinaScrollBackground()
        .navigationTitle("正在设置")
        .accessibilityIdentifier("settings.configBoardPicker.list")
    }

    /// The checked row and the others are different views to the status
    /// probe, which counts what is on screen.
    @ViewBuilder
    private func boardRow(_ row: SettingsBoardRowSnapshot) -> some View {
        if row.isCurrent {
            line(row).statusProbe("configBoardRowChecked")
        } else {
            line(row).statusProbe("configBoardRow")
        }
    }

    private func line(_ row: SettingsBoardRowSnapshot) -> some View {
        TargetRow(title: row.name, subtitle: row.detail, isSelected: row.isCurrent) { choose(row.id) }
            .accessibilityIdentifier("settings.configBoard.\(row.id)")
    }

    private var emptySection: some View {
        Section {
            Text("还没有璃奈板。")
            Text("在“连接”页添加璃奈板后，就可以在这里选择它。")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button {
                workspace.selection = .connection
            } label: {
                Label(SettingsCategory.connection.title, systemImage: SettingsCategory.connection.systemImage)
            }
            .accessibilityIdentifier("settings.configBoardPicker.openConnection")
        }
    }

    private func choose(_ id: String) {
        settingsBoard.choose(id: id)
        if !sidebarIsVisible { workspace.returnFromBoardPage() }
    }
}

extension SettingsWorkspace {
    /// Leaves the board page in the one-column layout: back to the page
    /// whose header opened it, or to the category list.
    func returnFromBoardPage() {
        selection = boardPickerOrigin
    }
}
