import SwiftUI
import RinaCore

/// What a board's output is doing, on the row that lists the board. An
/// offline board shows nothing: its row already says it is not connected.
struct BoardModeBadge: View {
    let runtime: BoardRuntime

    var body: some View {
        if let text = Self.text(for: runtime) {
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
            guard let seconds = runtime.autoIntervalSeconds else { return String(localized: "自动") }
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
