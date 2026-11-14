import SwiftUI
import RinaCore

/// What a board's output is doing, on the row that lists the board. An
/// offline board shows nothing: its row already says it is not connected.
///
/// The mode is read here, not in the row: it depends on the board's preview,
/// which arrives several times a second while anything plays, and only this
/// capsule should be redrawn for it.
struct BoardModeBadge: View {
    let boardID: String

    @Environment(BoardRuntimeStore.self) private var runtimes

    var body: some View {
        if let text = Self.text(for: runtimes.runtime(for: boardID)) {
            Text(text)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(.quaternary, in: Capsule())
                .accessibilityLabel(Text("模式：\(text)"))
                .accessibilityIdentifier("board.modeBadge")
        }
    }

    static func text(for runtime: BoardRuntime) -> String? {
        guard runtime.mode != .offline else { return nil }
        return ModeSwitchText.chip(BoardActivity(mode: runtime.mode, isSyncedCycle: runtime.isSyncedCycle,
                                                 stitchSize: runtime.stitchSize,
                                                 autoIntervalMs: runtime.autoIntervalMs))
    }
}

/// Adds the mode to the spoken value of a row that is one accessibility
/// element. A modifier for the same reason the badge reads the mode itself.
struct BoardModeAccessibilityValue: ViewModifier {
    let value: Text
    let boardID: String?

    @Environment(BoardRuntimeStore.self) private var runtimes

    func body(content: Content) -> some View {
        let mode = boardID.flatMap { BoardModeBadge.text(for: runtimes.runtime(for: $0)) }
        content.accessibilityValue(value + Text(verbatim: mode.map { "，\($0)" } ?? ""))
    }
}
