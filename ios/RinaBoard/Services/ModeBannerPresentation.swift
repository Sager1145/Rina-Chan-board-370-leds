import Foundation
import RinaCore

/// A8: the words and buttons of a page's mode banner, decided apart from the
/// view so each page and state can be checked without mounting one.
@MainActor
struct ModeBannerPresentation: Equatable {
    /// The banner is the orange or blue notice with its consequence, not the
    /// neutral one-line status.
    let isWarning: Bool
    let headline: String
    /// What acting on the page would do; empty unless `isWarning`.
    let consequence: String
    /// The page's main action under its consequence title; nil when the page
    /// has no action or no board would switch.
    let switchTitle: String?
    /// "接管…": the text page when another device runs the timeline.
    let showsTakeOver: Bool
    /// "连接面板": nothing is connected.
    let showsConnect: Bool

    /// `switchTitle` is the title `PageScope.switchTitle(for:)` computes for the
    /// page (it depends on how many boards are connected); the button needs
    /// the page to have an action and a board that would switch.
    static func make(banner: ModeBanner, page: ContentPage, hasAction: Bool, switchTitle: String?) -> ModeBannerPresentation {
        let isWarning: Bool
        switch banner.tone {
        case .switchNeeded, .mixed, .lockedByOtherDevice: isWarning = true
        case .neutral, .notConnected, .reading: isWarning = false
        }
        let connected = banner.lines.filter { $0.relation != .offline }.count
        return ModeBannerPresentation(
            isWarning: isWarning,
            headline: headline(banner, connected: connected),
            consequence: isWarning ? consequence(banner, page: page) : "",
            switchTitle: hasAction && !banner.switching.isEmpty ? (switchTitle ?? "") : nil,
            showsTakeOver: banner.tone == .lockedByOtherDevice && page == .text,
            showsConnect: banner.tone == .notConnected)
    }

    private static func headline(_ banner: ModeBanner, connected: Int) -> String {
        switch banner.tone {
        case .neutral:
            // The name and count are the mode line's (or the control centre's);
            // the banner says only what the boards are doing.
            return banner.activity.map { ModeSwitchText.headline($0, boards: connected) }
                ?? String(localized: "\(connected) 块面板处于不同模式")
        case .notConnected: return String(localized: "未连接面板")
        case .reading: return String(localized: "正在读取面板状态…")
        // The status carries no device or app name, so it is "另一台设备".
        case .lockedByOtherDevice: return String(localized: "另一台设备正在播放同步时间线")
        case .mixed: return String(localized: "\(connected) 块面板处于不同模式")
        case .switchNeeded:
            return banner.activity.map { ModeSwitchText.headline($0, boards: connected) } ?? ""
        }
    }

    private static func consequence(_ banner: ModeBanner, page: ContentPage) -> String {
        let others = banner.switching
        switch banner.tone {
        case .mixed:
            return banner.takesOver || banner.leavesStitch
                ? ModeSwitchText.consequence(page, count: others.count, leavesStitch: banner.leavesStitch,
                                             takesOver: banner.takesOver)
                : String(localized: "在本页操作会把其中 \(others.count) 块切换到\(ModeSwitchText.modeName(page))；本页的内容还没有发送。")
        case .lockedByOtherDevice where others.isEmpty:
            return String(localized: "这些面板正在播放另一台设备发起的同步时间线。")
        default:
            return ModeSwitchText.consequence(page, count: others.count, leavesStitch: banner.leavesStitch,
                                              takesOver: banner.takesOver)
        }
    }
}
