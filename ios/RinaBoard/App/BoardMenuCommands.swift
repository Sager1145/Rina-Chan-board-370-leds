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

    @ViewBuilder
    private func line(_ entry: ControlTargetEntry) -> some View {
        let toggle = Toggle(entry.title, isOn: Binding(
            get: { entry.isChecked },
            set: { isOn in if isOn { switcher.select(entry.choice) } }
        ))
        .disabled(switcher.isSwitching)
        if let number = entry.shortcutNumber {
            toggle.keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
        } else {
            toggle
        }
    }
}
