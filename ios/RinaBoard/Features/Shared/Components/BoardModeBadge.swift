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
        switch runtime.mode {
        case .offline: return nil
        case .unknown: return String(localized: "读取中…")
        case .idle: return String(localized: "空闲")
        case .manualFace: return String(localized: "表情")
        case .auto:
            guard let ms = runtime.autoIntervalMs else { return String(localized: "自动") }
            // The interval is set in tenths of a second, from 0.5 s up.
            let seconds = (Double(ms) / 1000).formatted(.number.precision(.fractionLength(0...1)))
            return String(localized: "自动 \(seconds) 秒")
        case .liveStream: return String(localized: "实时预览")
        case .textScroll: return String(localized: "文字")
        case .syncedText: return String(localized: "同步文字")
        case .performance: return String(localized: "演出")
        case .video: return String(localized: "视频")
        case .lipSync: return String(localized: "口型")
        case .debug: return String(localized: "调试")
        case .stitched(let slot, _):
            guard let size = runtime.stitchSize else { return String(localized: "拼接") }
            return String(localized: "拼接 \(slot + 1)/\(size)")
        case .observedTimeline: return String(localized: "同步滚动")
        }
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
