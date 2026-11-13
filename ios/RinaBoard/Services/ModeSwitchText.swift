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
    /// The ellipsis says a confirmation follows.
    static func switchTitle(_ page: ContentPage, asks: Bool) -> String {
        let title: String
        switch page {
        case .control: title = String(localized: "切换到表情并显示")
        case .text: title = String(localized: "切换到文字滚动并发送")
        case .lipSync: title = String(localized: "切换到口型同步并开始")
        case .performance: title = String(localized: "切换到演出并播放")
        case .video: title = String(localized: "切换到视频并播放")
        }
        return asks ? title + "…" : title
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

    /// "正在滚动文字": what a board is doing now.
    static func activity(_ mode: OutputArbitration.BoardMode) -> String {
        switch mode {
        case .idle, .manualFace: return String(localized: "正在显示表情")
        case .auto: return String(localized: "正在自动轮播表情")
        case .liveStream: return String(localized: "正在显示编辑器的实时预览")
        case .textScroll, .syncedText, .observedTimeline: return String(localized: "正在滚动文字")
        case .stitched: return String(localized: "正在拼接播放")
        case .lipSync: return String(localized: "正在口型同步")
        case .performance: return String(localized: "正在演出")
        case .video: return String(localized: "正在播放视频")
        case .debug: return String(localized: "正在调试输出")
        // Never asked: a board that is away or unread is not in another mode.
        case .unknown, .offline: return ""
        }
    }

    /// "面板 B 正在显示表情".
    static func fact(_ board: PageScope.Board) -> String {
        String(localized: "\(board.name) \(activity(board.mode))")
    }

    /// The page a board in `mode` is controlled from, for "前往…".
    static func homePage(of mode: OutputArbitration.BoardMode) -> ContentPage? {
        ContentPage.allCases.first { $0.modeGroup == mode.modeGroup }
    }
}
