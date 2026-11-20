import Foundation

/// How a board group runs on a page: stitched (one wide picture across the
/// boards) or synced (every board shows the same content). A group is only
/// ever stitched on the text page, and only when it is saved as a stitch;
/// every other page runs it synced. The one place that decides this, so the
/// switcher, control centre, Mac menu and the pages' status line agree.
public struct GroupRunMode: Equatable, Sendable {
    public enum Label: Equatable, Sendable {
        case stitched, synced
    }

    public enum Note: Equatable, Sendable {
        /// A group on a page other than text can only run synced.
        case syncedOnly
    }

    public enum Warning: Equatable, Sendable {
        /// The group is stitched now and this page would take it out of the stitch.
        case leavesStitch
    }

    public let label: Label
    /// The explanatory line for pages other than text.
    public let note: Note?
    public let warning: Warning?

    /// - Parameters:
    ///   - savedAsStitch: the group's saved layout is a stitch (not a mirror).
    ///   - stitchEngaged: the group is running (or starting) its stitch now.
    ///   - page: the page looking at the group; nil for a place that shows
    ///     the group itself (a row in a list) and is not about one page.
    public static func decide(savedAsStitch: Bool, stitchEngaged: Bool, page: ContentPage?) -> GroupRunMode {
        guard let page else {
            return GroupRunMode(label: savedAsStitch ? .stitched : .synced, note: nil, warning: nil)
        }
        if page == .text {
            return GroupRunMode(label: savedAsStitch ? .stitched : .synced, note: nil, warning: nil)
        }
        // The block is titled for what this page does: it runs the group
        // synced. While the stitch is running, the warning says the boards are
        // stitched now and that using this page takes them out of it; a
        // "stitched" title over a first line saying "runs synced" contradicted it.
        let engaged = savedAsStitch && stitchEngaged
        return GroupRunMode(label: .synced, note: .syncedOnly, warning: engaged ? .leavesStitch : nil)
    }
}
