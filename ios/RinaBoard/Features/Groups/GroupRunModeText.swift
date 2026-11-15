import SwiftUI
import RinaCore

/// The words and the status line for `GroupRunMode` (J13): whether the group
/// that is the target runs stitched or synced on this page.
extension GroupRunMode {
    static func decide(for group: BoardGroup, engaged: Bool, page: ContentPage?) -> GroupRunMode {
        decide(savedAsStitch: group.mode == .stitched, stitchEngaged: engaged && group.mode == .stitched, page: page)
    }

    var labelText: String {
        switch label {
        case .stitched: String(localized: "拼接")
        case .synced: String(localized: "同步运行", comment: "Group mode label: every board shows the same content (not the faces page button)")
        }
    }

    var noteText: String? {
        note.map { _ in String(localized: "此页面多板组以同步方式运行：每块板子显示相同内容") }
    }

    var warningText: String? {
        warning.map { _ in String(localized: "多板组正在拼接。使用此页面会让它退出拼接，改为同步。") }
    }

    var symbolName: String {
        label == .stitched ? "rectangle.split.3x1" : "rectangle.on.rectangle"
    }
}

extension AppTab {
    /// The content page this tab shows, for the group's run mode; nil for Settings.
    var contentPage: ContentPage? {
        switch self {
        case .control: .control
        case .text: .text
        case .lipSync: .lipSync
        case .presetLive: .performance
        case .settings: nil
        }
    }
}

/// How the targeted group runs on `page`, or nil when a single board is the target.
struct GroupRunModeLine: View {
    let page: ContentPage
    /// False where the control centre already shows the group's label; the
    /// page then adds only its explanation and warning.
    var showsLabel = true

    @Environment(BoardSelectionStore.self) private var selection
    @Environment(BoardGroupPlayback.self) private var playback

    static func mode(selection: BoardSelectionStore, playback: BoardGroupPlayback, page: ContentPage) -> GroupRunMode? {
        selection.targetedGroup.map {
            GroupRunMode.decide(for: $0, engaged: playback.isEngaged($0.id), page: page)
        }
    }

    var body: some View {
        if let mode = Self.mode(selection: selection, playback: playback, page: page) {
            VStack(alignment: .leading, spacing: 2) {
                if showsLabel {
                    Label {
                        Text(verbatim: mode.labelText).fontWeight(.semibold)
                    } icon: {
                        Image(systemName: mode.symbolName)
                    }
                }
                if let note = mode.noteText {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
                if let warning = mode.warningText {
                    Text(warning).font(.caption.weight(.semibold)).foregroundStyle(.orange)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("board.groupRunMode")
        }
    }
}
