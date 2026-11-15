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
        case .synced: String(localized: "同步")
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

/// One short status line while a board group is the target: its name and how
/// it runs here, with the page's explanation and warning under it. Nothing
/// when a single board is the target.
struct GroupRunModeLine: View {
    let page: ContentPage

    @Environment(BoardSelectionStore.self) private var selection
    @Environment(BoardGroupPlayback.self) private var playback

    var body: some View {
        if let group = selection.targetedGroup {
            let mode = GroupRunMode.decide(for: group, engaged: playback.isEngaged(group.id), page: page)
            VStack(alignment: .leading, spacing: 2) {
                Label {
                    Text(verbatim: "\(group.name) · \(mode.labelText)")
                        .fontWeight(.semibold)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } icon: {
                    Image(systemName: mode.symbolName)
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
