import Foundation

/// Which board(s) the board-wide controls act on: the Control Center's board
/// summary/brightness/mode/colour sections, its accessory, and the Text
/// tab's send/stop (BOARD_GROUP_SPEC.md §3's "多板组" menu requirement).
/// `BoardSelectionStore` holds and persists the current one.
enum ControlTarget: Equatable, Sendable {
    case single
    case group(UUID)
}
