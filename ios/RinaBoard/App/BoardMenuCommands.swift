import SwiftUI

/// The Mac menu bar's "面板" menu: every saved board, then every group, each
/// a checkmark line that makes it the "控制对象" target, with ⌘1 to ⌘5 on the
/// first five. It goes through the same `ControlTargetSwitcher` as the
/// pages' menu, so it only changes what the pages look at and sends nothing.
struct BoardMenuCommands: Commands {
    let switcher: ControlTargetSwitcher

    var body: some Commands {
        CommandMenu("面板") {
            let entries = switcher.entries
            let boards = entries.filter {
                switch $0.choice {
                case .board, .currentSingle: true
                case .group: false
                }
            }
            let groups = entries.filter { if case .group = $0.choice { true } else { false } }
            Section("单板") {
                ForEach(boards) { entry in line(entry) }
            }
            if !groups.isEmpty {
                Section("多板组") {
                    ForEach(groups) { entry in line(entry) }
                }
            }
        }
    }

    /// What a click or shortcut on a menu line does: always select that entry,
    /// whatever the line's checked state looked like when it was drawn.
    static func activate(_ entry: ControlTargetEntry, switcher: ControlTargetSwitcher) {
        switcher.select(entry.choice)
    }

    @ViewBuilder
    private func line(_ entry: ControlTargetEntry) -> some View {
        // A Toggle shows the menu's state checkmark. Its setter ignores the new
        // value: a click on a line drawn stale (unchecked, so it sends false)
        // must still select, as the shortcut does.
        let toggle = Toggle(entry.detail.map { "\(entry.title) · \($0)" } ?? entry.title, isOn: Binding(
            get: { entry.isChecked },
            set: { _ in Self.activate(entry, switcher: switcher) }
        ))
        .disabled(switcher.isSwitching)
        if let number = entry.shortcutNumber {
            toggle.keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
        } else {
            toggle
        }
    }
}
