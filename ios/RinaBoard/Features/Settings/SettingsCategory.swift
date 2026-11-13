import SwiftUI

/// The top-level groups of the Settings tab. The raw value is the route: it
/// never changes with the language, so a restored or launch-argument route
/// means the same page in every locale.
enum SettingsCategory: String, CaseIterable, Codable, Hashable, Identifiable {
    /// iOS 17–25 single column only — see `ControlCenterPlacement.settingsLink`.
    case controlCenter
    case connection
    case groups
    case board
    case network
    case debug
    case application
    case about
    case log

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .controlCenter: "面板控制中心"
        case .connection: "连接"
        case .groups: "多板组"
        case .board: "璃奈板信息"
        case .network: "连接方式与网络"
        case .debug: "调试工具"
        case .application: "通用"
        case .about: "关于"
        case .log: "日志"
        }
    }

    var systemImage: String {
        switch self {
        case .controlCenter: "slider.horizontal.below.rectangle"
        case .connection: "antenna.radiowaves.left.and.right"
        case .groups: "rectangle.split.3x1"
        case .board: "rectangle.grid.3x2"
        case .network: "wifi"
        case .debug: "ladybug"
        case .application: "gearshape"
        case .about: "info.circle"
        case .log: "list.bullet.rectangle"
        }
    }

    /// Which group of the category list the category is listed under.
    var section: SettingsCategorySection {
        switch self {
        case .controlCenter: .controlCenter
        case .connection, .groups: .boards
        case .board, .network, .debug: .thisBoard
        case .application, .about: .app
        case .log: .diagnostics
        }
    }

    /// A route saved before a page was folded into another still decodes, to
    /// the page that took it over.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let route = SettingsRoute(rawValue: raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Unknown Settings route \(raw)"))
        }
        self = route.category
    }
}

/// Where Settings opens: a page, and whether the add-board sheet is up over
/// it. Adding a board used to be a page of its own (`addBoard`); it is now
/// an action of 连接, so its old route and launch argument open 连接 with
/// the sheet presented.
struct SettingsRoute: Equatable {
    var category: SettingsCategory
    var addsBoard = false

    init(category: SettingsCategory, addsBoard: Bool = false) {
        self.category = category
        self.addsBoard = addsBoard
    }

    /// A category's raw value, current or retired.
    init?(rawValue: String) {
        if rawValue == "addBoard" {
            self.init(category: .connection, addsBoard: true)
        } else if let category = SettingsCategory(rawValue: rawValue) {
            self.init(category: category)
        } else {
            return nil
        }
    }

    /// `-initialTab debug` / `-initialTab connect` / `-initialTab add-board`,
    /// the automated-simulator-run affordance `AppTab(launchArgument:)` maps
    /// onto the Settings tab. The arguments are older than the pages' current
    /// names and places in the list, and keep meaning the same things.
    init?(launchArgument raw: String?) {
        switch raw {
        case "debug": self.init(category: .debug)
        case "connect": self.init(category: .connection)
        case "add-board": self.init(category: .connection, addsBoard: true)
        default: return nil
        }
    }
}

/// The groups of the category list, in order. Everything under `.thisBoard`
/// acts on one board, the Settings config board (`SettingsBoardStore`); the
/// other groups are not tied to a board: the log under `.diagnostics` covers
/// every board and the app.
enum SettingsCategorySection: CaseIterable, Hashable {
    case controlCenter
    case boards
    case thisBoard
    case app
    case diagnostics

    var title: LocalizedStringKey? {
        switch self {
        case .controlCenter: nil
        case .boards: "璃奈板"
        case .thisBoard: "此璃奈板"
        // Its own catalog entry: "应用" is the debug log's source tag.
        case .app: "settingsSection.app"
        case .diagnostics: "诊断"
        }
    }
}

/// How the Settings tab lays out its categories and the selected page.
enum SettingsLayoutMode: Equatable {
    /// One column: the category list, pushing each page on a stack.
    case compact
    /// Two columns: the category list beside the selected page.
    case split
}

/// Picks the Settings layout from the width Settings actually has, never from
/// the device model or orientation, so an iPad window being resized, a folding
/// phone switching screens and a Mac window being dragged all go through the
/// same rule.
///
/// The two thresholds form a hysteresis band: a window dragged back and forth
/// across one edge does not flip between the layouts on every point. The band
/// deliberately contains no common full-screen width (744 iPad mini portrait,
/// 768, 810, 820, 834 …): inside it the layout depends on the previous one,
/// and a device that rests there would come back from a rotation in a
/// different layout than it started in.
enum SettingsLayoutPolicy {
    /// Widths for text at or below the default large size.
    static let enterSplitWidth: CGFloat = 800
    static let leaveSplitWidth: CGFloat = 770
    /// Accessibility text sizes need a wider page before half of it leaves the
    /// detail enough room to read.
    static let accessibilityEnterSplitWidth: CGFloat = 1024
    static let accessibilityLeaveSplitWidth: CGFloat = 960

    /// How wide the category column is beside the page, or `nil` for the
    /// equal columns of the other tabs. A list of short names does not need
    /// half a window; a Duo workspace keeps its halves, because there the
    /// fold decides where the columns meet.
    static func sidebarWidth(dynamicTypeSize: DynamicTypeSize, duoWorkspace: Bool) -> CGFloat? {
        guard !duoWorkspace else { return nil }
        return dynamicTypeSize.isAccessibilitySize ? 360 : 280
    }

    static func resolve(width: CGFloat,
                        horizontalSizeClass: UserInterfaceSizeClass?,
                        dynamicTypeSize: DynamicTypeSize,
                        previous: SettingsLayoutMode?,
                        duoWorkspace: Bool = false) -> SettingsLayoutMode {
        if duoWorkspace, width > 0, !dynamicTypeSize.isAccessibilitySize { return .split }
        // The other tabs' pages are one column in a compact width class
        // (`BoardPageColumns`); two columns here would not match them.
        guard horizontalSizeClass == .regular, width > 0 else { return .compact }
        let large = dynamicTypeSize.isAccessibilitySize
        let enter = large ? accessibilityEnterSplitWidth : enterSplitWidth
        let leave = large ? accessibilityLeaveSplitWidth : leaveSplitWidth
        switch previous {
        case .split: return width < leave ? .compact : .split
        case .compact, nil: return width >= enter ? .split : .compact
        }
    }
}
