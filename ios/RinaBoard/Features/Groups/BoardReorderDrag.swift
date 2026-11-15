import CoreGraphics

/// One board being dragged to a new place in a group's preview row (B6/B7),
/// with no SwiftUI: where it would go, and what dropping it does.
/// `GroupScrollPreview` only animates what this decides.
///
/// The slots are the boards' centres measured when the drag began, so
/// unequal gaps between boards work and neighbours sliding aside cannot feed
/// back into the insertion point.
struct BoardReorderDrag: Equatable {
    enum Outcome: Equatable {
        /// Move `sourceID` to the slot `targetID` held: the same remove and
        /// insert as `BoardGroupStore.moveMember`.
        case commit(sourceID: String, targetID: String)
        /// The board settles back into its own slot; the order is unchanged.
        case springBack(Reason)
    }

    enum Reason: Equatable {
        /// The text scrolls: the order waits for Stop.
        case locked
        /// Released over its own slot.
        case noMove
    }

    /// How much nearer a new slot must be than the current one, as a fraction
    /// of the slot pitch, before the insertion point moves. Without it the
    /// neighbours would flip back and forth around the midpoint.
    static let hysteresis: CGFloat = 0.12

    let sourceID: String
    let originalIDs: [String]
    private let slotCenters: [CGFloat]
    private let sourceIndex: Int
    /// The pointer's movement since the press; the board follows it one to
    /// one, locked or not.
    private(set) var translation: CGSize = .zero
    /// The order the row shows now: the dragged board at its insertion point.
    private(set) var previewIDs: [String]
    private(set) var isLocked: Bool
    private var insertionIndex: Int

    /// `nil` if `sourceID` is not in `ids` or a board's frame is missing.
    init?(sourceID: String, ids: [String], frames: [String: CGRect], locked: Bool) {
        let centers = ids.compactMap { frames[$0]?.midX }
        guard centers.count == ids.count, let source = ids.firstIndex(of: sourceID) else { return nil }
        self.sourceID = sourceID
        originalIDs = ids
        slotCenters = centers
        sourceIndex = source
        insertionIndex = source
        previewIDs = ids
        isLocked = locked
    }

    mutating func move(to translation: CGSize) {
        self.translation = translation
        updateInsertion()
    }

    /// The layout locks (Play) or unlocks (Stop) during the drag: the
    /// neighbours go back to their own slots, or make room again.
    mutating func setLocked(_ locked: Bool) {
        isLocked = locked
        insertionIndex = sourceIndex
        updateInsertion()
    }

    func end() -> Outcome {
        if isLocked { return .springBack(.locked) }
        guard insertionIndex != sourceIndex else { return .springBack(.noMove) }
        return .commit(sourceID: sourceID, targetID: originalIDs[insertionIndex])
    }

    private mutating func updateInsertion() {
        guard !isLocked, let first = slotCenters.first, let last = slotCenters.last else {
            insertionIndex = sourceIndex
            previewIDs = originalIDs
            return
        }
        let center = min(max(slotCenters[sourceIndex] + translation.width, min(first, last)), max(first, last))
        let nearest = slotCenters.indices.min {
            abs(slotCenters[$0] - center) < abs(slotCenters[$1] - center)
        } ?? sourceIndex
        let pitch = slotCenters.count > 1 ? abs(last - first) / CGFloat(slotCenters.count - 1) : 0
        let gain = abs(slotCenters[insertionIndex] - center) - abs(slotCenters[nearest] - center)
        if nearest != insertionIndex, gain > Self.hysteresis * pitch {
            insertionIndex = nearest
        }
        var order = originalIDs
        order.remove(at: sourceIndex)
        order.insert(sourceID, at: insertionIndex)
        previewIDs = order
    }
}
