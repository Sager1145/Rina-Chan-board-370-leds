import Foundation
import RinaCore

/// The words for a board that is in another mode than the page showing it:
/// on the page's state card, on its main button and in the confirmation.
@MainActor
enum ModeSwitchText {
    /// "文字滚动模式": the mode a page puts boards into.
    static func modeName(_ page: ContentPage) -> String {
        switch page {
        case .control: return String(localized: "表情模式")
        case .text: return String(localized: "文字滚动模式")
        case .lipSync: return String(localized: "口型同步模式")
        case .performance: return String(localized: "演出模式")
        case .video: return String(localized: "视频模式")
        }
    }

    /// The page's main button while a board in scope is in another mode.
    /// The ellipsis says a confirmation follows. It names the consequence:
    /// "切换到…" for a board in another mode, "让此面板离开拼接并…" for one in a
    /// stitch (A5), "接管并…" for one on another device's timeline.
    static func switchTitle(_ page: ContentPage, asks: Bool, leavesStitch: Bool = false,
                            takesOver: Bool = false, count: Int = 1) -> String {
        let title: String
        // Whole titles, one per page and consequence: a verb spliced into a
        // sentence reads wrongly once translated.
        if takesOver {
            switch page {
            case .control: title = String(localized: "接管并显示")
            case .text: title = String(localized: "接管并发送")
            case .lipSync: title = String(localized: "接管并开始")
            case .performance, .video: title = String(localized: "接管并播放")
            }
            return asks ? title + "…" : title
        }
        if leavesStitch {
            if count > 1 {
                switch page {
                case .control: title = String(localized: "让这些面板离开拼接并显示")
                case .text: title = String(localized: "让这些面板离开拼接并发送")
                case .lipSync: title = String(localized: "让这些面板离开拼接并开始")
                case .performance, .video: title = String(localized: "让这些面板离开拼接并播放")
                }
            } else {
                switch page {
                case .control: title = String(localized: "让此面板离开拼接并显示")
                case .text: title = String(localized: "让此面板离开拼接并发送")
                case .lipSync: title = String(localized: "让此面板离开拼接并开始")
                case .performance, .video: title = String(localized: "让此面板离开拼接并播放")
                }
            }
            return asks ? title + "…" : title
        }
        switch page {
        case .control: title = String(localized: "切换到表情并显示")
        case .text: title = String(localized: "切换到文字滚动并发送")
        case .lipSync: title = String(localized: "切换到口型同步并开始")
        case .performance: title = String(localized: "切换到演出并播放")
        case .video: title = String(localized: "切换到视频并播放")
        }
        return asks ? title + "…" : title
    }

    /// The notice's compact button: names the consequence in a word or two.
    /// The ellipsis says a confirmation follows (it carries the sentence); a
    /// button that is its own confirmation names the result instead.
    static func shortSwitchTitle(_ page: ContentPage, kind: NoticeLayoutRules.SwitchKind) -> String {
        switch kind {
        case .takesOver: return String(localized: "接管…")
        case .leavesStitch: return String(localized: "离开拼接…")
        case .switchesMode(let asks):
            if asks { return String(localized: "切换…") }
            switch page {
            case .control: return String(localized: "显示")
            case .text: return String(localized: "发送")
            case .lipSync: return String(localized: "开始")
            case .performance, .video: return String(localized: "开始播放")
            }
        }
    }

    /// The confirmation's button that goes ahead: for one board, or for
    /// all of several.
    static func confirmTitle(_ page: ContentPage, all: Bool) -> String {
        switch page {
        case .control: return all ? String(localized: "切换全部并显示") : String(localized: "切换并显示")
        case .text: return all ? String(localized: "切换全部并发送") : String(localized: "切换并发送")
        case .lipSync: return all ? String(localized: "切换全部并开始") : String(localized: "切换并开始")
        case .performance, .video: return all ? String(localized: "切换全部并播放") : String(localized: "切换并播放")
        }
    }

    /// The confirmation's button that leaves the other boards alone and
    /// acts on the `count` already in the page's mode.
    static func onlyOwnTitle(_ page: ContentPage, count: Int) -> String {
        switch page {
        case .control: return String(localized: "只显示到已在表情模式的 \(count) 块")
        case .text: return String(localized: "只发送到已在文字滚动模式的 \(count) 块")
        case .lipSync: return String(localized: "只在已在口型同步模式的 \(count) 块上开始")
        case .performance: return String(localized: "只在已在演出模式的 \(count) 块上播放")
        case .video: return String(localized: "只在已在视频模式的 \(count) 块上播放")
        }
    }

    /// "滚动本页的文字": what the boards do once switched.
    static func result(_ page: ContentPage) -> String {
        switch page {
        case .control: return String(localized: "显示表情")
        case .text: return String(localized: "滚动本页的文字")
        case .lipSync: return String(localized: "进行口型同步")
        case .performance: return String(localized: "播放本页的演出")
        case .video: return String(localized: "播放本页的视频")
        }
    }

    /// "正在滚动文字": what a board is doing now, in the one wording table
    /// (`sentence`). Empty for a board that is away or unread: it is not in
    /// another mode.
    static func activity(_ mode: OutputArbitration.BoardMode, isSyncedCycle: Bool = false,
                         stitchSize: Int? = nil, autoIntervalMs: Int? = nil) -> String {
        switch mode {
        case .unknown, .offline: return ""
        default:
            return sentence(BoardActivity(mode: mode, isSyncedCycle: isSyncedCycle, stitchSize: stitchSize,
                                          autoIntervalMs: autoIntervalMs))
        }
    }

    /// The same, with what the board's runtime knows beyond its mode.
    static func activity(of board: PageScope.Board) -> String {
        activity(board.mode, isSyncedCycle: board.isSyncedCycle, stitchSize: board.stitchSize,
                 autoIntervalMs: board.autoIntervalMs)
    }

    // MARK: One wording table for every state (A2)

    /// What a board is doing, as a sentence: "正在显示表情 · 手动". The one
    /// source for the banner's neutral line and its per-board lines.
    static func sentence(_ activity: BoardActivity) -> String {
        switch activity {
        case .idle: return String(localized: "正在显示表情 · 空闲")
        case .manualFace: return String(localized: "正在显示表情 · 手动")
        case .firmwareAuto(let ms):
            guard let ms, ms > 0 else { return String(localized: "正在自动轮播表情") }
            return String(localized: "正在自动轮播表情 · 每 \(seconds(ms)) 秒")
        case .syncedCycle: return String(localized: "正在与其他面板同步轮播表情")
        case .textScroll: return String(localized: "正在滚动文字")
        case .syncedText: return String(localized: "正在与其他面板同步滚动文字")
        case .stitched(_, let size, let phase):
            switch phase {
            case .preparing: return String(localized: "正在准备拼接滚动文字")
            case .paused: return String(localized: "拼接滚动文字已暂停")
            case .playing, .standby, .ended:
                guard let size, size > 1 else { return String(localized: "正在拼接滚动文字") }
                return String(localized: "正在与另外 \(size - 1) 块面板拼接滚动文字")
            }
        case .lipSync: return String(localized: "正在口型同步")
        case .performance: return String(localized: "正在演出")
        case .video: return String(localized: "正在播放视频")
        case .otherDeviceTimeline: return String(localized: "正在播放另一台设备的同步时间线")
        case .offline: return String(localized: "未连接")
        case .reading: return String(localized: "正在读取面板状态…")
        case .liveStream: return String(localized: "正在显示编辑器的实时预览")
        case .debug: return String(localized: "正在调试输出")
        }
    }

    /// The interval in tenths of a second, as the slider shows it.
    private static func seconds(_ ms: Int) -> String {
        (Double(ms) / 1000).formatted(.number.precision(.fractionLength(0...1)))
    }

    /// The sentence with its subject, for a place that stands alone (a
    /// headline, the placeholder over a board): "面板正在滚动文字". `sentence`
    /// itself is the predicate that follows a board's name.
    /// For several boards the predicate would need its own plural form in
    /// every language, so the line names the shared mode instead.
    static func headline(_ activity: BoardActivity, boards: Int = 1) -> String {
        switch activity {
        case .offline, .reading: return sentence(activity)
        default:
            return boards > 1
                ? String(localized: "所有面板：\(chip(activity))")
                : String(localized: "面板\(sentence(activity))")
        }
    }

    /// What this page's action does to the board(s) the banner warns about.
    static func consequence(_ page: ContentPage, count: Int, leavesStitch: Bool, takesOver: Bool) -> String {
        let mode = modeName(page)
        if takesOver {
            return String(localized: "接管会停止另一台设备的播放，并切换到\(mode)；本页的内容还没有发送。")
        }
        if leavesStitch {
            return count == 1
                ? String(localized: "在本页操作会让它离开拼接，并切换到\(mode)；本页的内容还没有发送。")
                : String(localized: "在本页操作会让它们离开拼接，并切换到\(mode)；本页的内容还没有发送。")
        }
        return count == 1
            ? String(localized: "在本页操作会把它切换到\(mode)；本页的内容还没有发送。")
            : String(localized: "在本页操作会把它们切换到\(mode)；本页的内容还没有发送。")
    }

    /// "面板 B 正在显示表情".
    static func fact(_ board: PageScope.Board) -> String {
        String(localized: "\(board.name) \(activity(of: board))")
    }

    /// The short chip for a board's activity: "表情", "拼接 1/2", "自动 3 秒".
    static func chip(_ activity: BoardActivity) -> String {
        switch activity {
        case .reading: return String(localized: "读取中…")
        case .idle: return String(localized: "空闲")
        case .manualFace: return String(localized: "表情")
        case .firmwareAuto(let ms):
            guard let ms else { return String(localized: "自动") }
            // The interval is set in tenths of a second, from 0.5 s up.
            return String(localized: "自动 \(seconds(ms)) 秒")
        case .syncedCycle: return String(localized: "同步轮播")
        case .liveStream: return String(localized: "实时预览")
        case .textScroll: return String(localized: "文字")
        case .syncedText: return String(localized: "同步文字")
        case .performance: return String(localized: "演出")
        case .video: return String(localized: "视频")
        case .lipSync: return String(localized: "口型")
        case .debug: return String(localized: "调试")
        case .stitched(let slot, let size, _):
            guard let size else { return String(localized: "拼接") }
            return String(localized: "拼接 \(slot + 1)/\(size)")
        case .otherDeviceTimeline: return String(localized: "同步滚动")
        case .offline: return String(localized: "未连接")
        }
    }

    /// The page a board doing `activity` is controlled from, for "前往…".
    static func homePage(of activity: BoardActivity) -> ContentPage? {
        switch activity {
        case .idle, .manualFace, .firmwareAuto, .syncedCycle, .liveStream: return .control
        case .textScroll, .syncedText, .stitched, .otherDeviceTimeline: return .text
        case .lipSync: return .lipSync
        case .performance: return .performance
        case .video: return .video
        case .offline, .reading, .debug: return nil
        }
    }

    /// The page a board in `mode` is controlled from, for "前往…".
    static func homePage(of mode: OutputArbitration.BoardMode) -> ContentPage? {
        ContentPage.allCases.first { $0.modeGroup == mode.modeGroup }
    }
}
