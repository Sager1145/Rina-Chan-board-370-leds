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
        // A Button, not a Toggle: a Catalyst menu Toggle only ran its setter
        // for the keyboard shortcut, never for a mouse click. The check is
        // drawn by hand.
        let toggle = Button {
            switcher.select(entry.choice)
        } label: {
            if entry.isChecked {
                Label(entry.title, systemImage: "checkmark")
            } else {
                Text(entry.title)
            }
        }
        .disabled(switcher.isSwitching)
        if let number = entry.shortcutNumber {
            toggle.keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
        } else {
            toggle
        }
    }
}
