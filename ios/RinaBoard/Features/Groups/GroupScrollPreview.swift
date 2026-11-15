import SwiftUI
import RinaCore

/// Multi-board scroll preview for a targeted `BoardGroup` (BOARD_GROUP_SPEC.md
/// §3): every member is drawn side by side with a visible gap and a label
/// (number + name + status) underneath, and can be reordered by long-press
/// dragging one board to a new position. Cells only light up for content the boards
/// are confirmed to be running; nothing uploaded or synced means a dark row.
struct GroupScrollPreview: View {
    let group: BoardGroup
    /// `nil` follows the Control Center draft, like `BoardPreviewRow`.
    var color: Color? = nil
    var brightness: Int? = nil
    /// A mirror group shows the same on every board: one board stands for
    /// them all, drawn from the group's playback.
    var showsOneBoard = false
    /// Commits one insertion move after the local drag preview settles.
    let onMove: (String, String) async throws -> Void

    @Environment(BoardGroupPlayback.self) private var coordinator
    /// Optional for the same reason as in `BoardPreviewRow`: test hosts and
    /// previews don't inject it.
    @Environment(BoardControlCenterModel.self) private var controlCenter: BoardControlCenterModel?
    /// Same reasoning: optional so test hosts and `#Preview`s that don't
    /// inject `AppRouter` don't crash. While its gate is pending (user
    /// requirement: "刚打开app同步时，完成同步再显示预览画面，不要让预览画面闪一下"), this preview
    /// holds every cell blank.
    @Environment(AppRouter.self) private var router: AppRouter?
    /// Same setting as the single-board preview's board photo.
    @AppStorage(AppSettingsKey.showBoardPhoto) private var showBoardPhoto = true

    private var resolvedColor: Color {
        color ?? controlCenter?.draftColor ?? .rinaPink
    }

    private var resolvedBrightness: Int {
        brightness ?? controlCenter.map(\.draftBrightness) ?? RinaLinkConstants.brightnessDefault
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The page's cap for a preview row (30% of a phone's screen); the
    /// group's row obeys it like a single board's row does.
    @Environment(\.boardPreviewMaximumHeight) private var paneMaximumHeight
    @GestureState private var isSwiftUIDragging = false
    @State private var isNativeDragging = false
    private var isDragging: Bool {
        #if targetEnvironment(macCatalyst)
        isSwiftUIDragging
        #else
        isNativeDragging
        #endif
    }
    @State private var drag: MemberDrag?
    @State private var dragTranslation: CGSize = .zero
    @State private var memberFrames: [String: CGRect] = [:]
    /// A drag was refused because the text scrolls; the note under the row
    /// says why until the layout unlocks.
    @State private var showsLockedNote = false

    private struct MemberDrag {
        let sourceID: String
        let originalIDs: [String]
        let slotCenters: [CGFloat]
        var previewIDs: [String]
        var released = false
    }

    /// Neighbours make room like icons on the Home Screen: a lively spring.
    private var reorderAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.75)
    }

    /// The dragged board settling into its slot, or springing back: a
    /// little more bounce. A spring keeps the velocity of whatever
    /// interrupts it, so a new drag can pick the board up again at once.
    private var dropAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.65)
    }

    /// The text scrolls: the order waits for Stop (B6).
    private var isLocked: Bool { coordinator.isLayoutLocked(group: group) }
    /// This group's own playback; another set playing does not touch the preview.
    private var engine: BoardGroupCoordinator { coordinator.engine(for: group.id) }

    private static let minCellSide: CGFloat = 70

    var body: some View {
        Group {
            if router?.launchPreviewPending == true {
                boardRow(members: group.members) { _ in PackedFrame() }
            } else {
                let snapshot = engine.playbackSnapshot
                let mode = GroupPreviewPolicy.mode(
                    snapshotGroupID: snapshot?.groupID, groupID: group.id, isPaused: engine.isPaused
                )
                if let snapshot, mode != .dark {
                    livePreview(snapshot: snapshot)
                } else {
                    // Nothing uploaded or synced: no preview. The dark row
                    // stays so boards can still be drag-reordered.
                    boardRow(members: group.members) { _ in PackedFrame() }
                }
            }
        }
        .statusProbe(showsOneBoard ? "previewGroupOneBoard" : "previewSideBySide")
        // One tick when a neighbour makes room, not one per cell, and none on
        // the lift or the drop (those have their own feedback).
        .sensoryFeedback(.selection, trigger: drag?.previewIDs) { old, new in old != nil && new != nil }
        .safeAreaInset(edge: .bottom, spacing: 4) {
            if showsLockedNote && isLocked {
                Text("播放中不能修改布局，请先停止。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("group.preview.lockedNote")
                    .transition(.opacity)
            }
        }
        .onChange(of: isLocked) { _, locked in
            if !locked { showsLockedNote = false }
        }
        .onChange(of: isDragging) { _, active in
            // GestureState also resets when the system cancels a drag.
            if !active, drag?.released == false { cancelDrag() }
        }
        .onChange(of: engine.isStarting) { _, starting in
            if starting, drag?.released == false { cancelDrag() }
        }
        .onChange(of: group.members.map(\.physicalBoardID)) { _, ids in
            if let drag, !drag.released, ids != drag.originalIDs { cancelDrag() }
        }
        .onChange(of: group.id) { _, _ in cancelDrag() }
        .onDisappear { cancelDrag() }
    }

    // MARK: - Live (playing/paused) preview

    /// Per cell: only a board the coordinator has positive evidence is
    /// actually running this content (`GroupPreviewPolicy.cellIsLive`) draws
    /// the live bitmap window; every other cell (offline, superseded,
    /// uploading, not yet a participant) draws a dark placeholder frame.
    @ViewBuilder
    private func livePreview(snapshot: BoardGroupCoordinator.PlaybackSnapshot) -> some View {
        let groupPaused = engine.isPaused
        let row = { (frameIndex: Int) in
            boardRow(members: snapshot.memberOrder) { index in
                let member = snapshot.memberOrder[index]
                let isLive = GroupPreviewPolicy.cellIsLive(
                    coordinator.status(for: member, in: group.id),
                    isLiveParticipant: engine.isLiveParticipant(member),
                    groupPaused: groupPaused
                )
                guard isLive else { return PackedFrame() }
                return GroupScrollBitmap.frame(bitmap: snapshot.bitmap, viewportX: snapshot.viewportXs[index], frameIndex: frameIndex)
            }
        }
        if groupPaused {
            // A still frame; step() changes pausedFrame, which re-renders.
            row(engine.currentFrame() ?? 0)
        } else {
            TimelineView(.animation(minimumInterval: Double(max(snapshot.intervalMs, 1)) / 1000)) { _ in
                row(engine.currentFrame() ?? 0)
            }
        }
    }

    // MARK: - Draft (not yet playing) preview

    // MARK: - Shared row layout

    @ViewBuilder
    private func boardRow(members allMembers: [BoardGroup.Member], frame: @escaping (Int) -> PackedFrame) -> some View {
        let members = showsOneBoard ? Array(allMembers.prefix(1)) : allMembers
        let usePhoto = LEDBoardPreview.drawsPhoto(showBoardImage: showBoardPhoto)
        let layout = BoardRowLayout(
            gapColumns: group.mode == .mirror ? [] : group.gapsAfter,
            columnFraction: LEDBoardLayout.columnWidthFraction(usePhoto: usePhoto),
            minBoardWidth: Self.minCellSide,
            maxHeight: paneMaximumHeight
        )
        // Fit every board across the width; once they'd shrink below
        // `minCellSide`, keep that size and scroll sideways instead.
        ViewThatFits(in: .horizontal) {
            layout { boardCells(members: members, frame: frame) }
                .frame(maxWidth: .infinity)
            ScrollView(.horizontal, showsIndicators: false) {
                layout { boardCells(members: members, frame: frame) }
            }
            .accessibilityIdentifier("group.preview.scroll")
        }
        .coordinateSpace(name: group.id)
        .onPreferenceChange(MemberFrameKey.self) { memberFrames = $0 }
    }

    @ViewBuilder
    private func boardCells(members: [BoardGroup.Member], frame: @escaping (Int) -> PackedFrame) -> some View {
        ForEach(Array(members.enumerated()), id: \.element.physicalBoardID) { index, member in
            let ids = members.map(\.physicalBoardID)
            let previewIndex = drag?.previewIDs.firstIndex(of: member.physicalBoardID) ?? index
            let tracksPointer = drag?.sourceID == member.physicalBoardID && drag?.released == false
            boardCell(member: member, index: previewIndex, frame: frame(index))
                // Keep the dragged view at its original slot until release;
                // changing preview slots must never move it away from the finger.
                .layoutValue(key: BoardSlotKey.self, value: tracksPointer ? index : previewIndex)
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(key: MemberFrameKey.self, value: [
                            member.physicalBoardID: geometry.frame(in: .named(group.id))
                        ])
                    }
                }
                // The lift is animated (a spring, none under Reduce Motion);
                // the tracking after it is direct.
                .scaleEffect(tracksPointer ? 1.08 : 1)
                .shadow(color: .black.opacity(tracksPointer ? 0.3 : 0), radius: tracksPointer ? 10 : 0, y: tracksPointer ? 6 : 0)
                .animation(dropAnimation, value: tracksPointer)
                .offset(tracksPointer ? dragTranslation : .zero)
                .zIndex(drag?.sourceID == member.physicalBoardID ? 1 : 0)
                .sensoryFeedback(.impact(weight: .medium), trigger: tracksPointer) { _, lifted in lifted }
                // A short swipe remains available to the horizontal scroll
                // view; only a completed long press activates board movement.
                #if targetEnvironment(macCatalyst)
                .gesture(memberDrag(memberID: member.physicalBoardID, ids: ids))
                #else
                .overlay {
                    NativeMemberDragHandle(
                        isEnabled: !engine.isStarting,
                        onBegan: {
                            beginMemberDrag(memberID: member.physicalBoardID, ids: ids)
                            isNativeDragging = drag != nil
                        },
                        onChanged: { updateDrag(translation: $0) },
                        onEnded: {
                            updateDrag(translation: $0)
                            finishDrag()
                            isNativeDragging = false
                        },
                        onCancelled: {
                            isNativeDragging = false
                            cancelDrag()
                        }
                    )
                }
                #endif
                .accessibilityActions {
                    if index > 0 {
                        Button("向左移动") { moveAccessibly(member.physicalBoardID, to: ids[index - 1]) }
                    }
                    if index + 1 < ids.count {
                        Button("向右移动") { moveAccessibly(member.physicalBoardID, to: ids[index + 1]) }
                    }
                }
        }
    }

    @ViewBuilder
    private func boardCell(member: BoardGroup.Member, index: Int, frame: PackedFrame) -> some View {
        let status = coordinator.status(for: member, in: group.id)
        let name = coordinator.session(for: member)?.connection.deviceName ?? member.displayName
        let isTargeted = drag?.sourceID == member.physicalBoardID
        VStack(spacing: 4) {
            LEDBoardPreview(
                frame: frame,
                color: resolvedColor,
                brightness: resolvedBrightness,
                showBoardImage: showBoardPhoto,
                // Bloom only while boards are big enough for it to read.
                bloom: group.members.count <= 2,
                showsUnlitCells: true
            )
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.accentColor, lineWidth: 2)
                }
            }
            HStack(spacing: 4) {
                Text("\(index + 1)")
                    .font(.caption2.bold())
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(.secondary.opacity(0.2)))
                Text(name)
                    .font(.caption2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .foregroundStyle(.secondary)
            GroupPreviewMemberStatus(status: status)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("板 \(index + 1)，\(name)，\(BoardGroupStatusFormatting.text(status))")
        .accessibilityIdentifier("group.preview.member.\(member.physicalBoardID)")
        .accessibilityValue("\(frame.litCount) / \(PackedFrame.ledCount)")
        .disabled(engine.isStarting)
    }

    private func memberDrag(memberID: String, ids: [String]) -> some Gesture {
        LongPressGesture(minimumDuration: 0.25)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(group.id)))
            .updating($isSwiftUIDragging) { value, active, _ in
                if case .second(true, _) = value { active = true }
            }
            .onChanged { value in
                guard !engine.isStarting, case .second(true, let movement) = value else { return }
                beginMemberDrag(memberID: memberID, ids: ids)
                guard let movement else { return }
                updateDrag(translation: movement.translation)
            }
            .onEnded { value in
                guard drag?.released != true else { return }
                guard case .second(true, let movement) = value, let movement else {
                    cancelDrag()
                    return
                }
                updateDrag(translation: movement.translation)
                finishDrag()
            }
    }

    private func beginMemberDrag(memberID: String, ids: [String]) {
        guard !engine.isStarting, drag == nil || drag?.released == true else { return }
        let centers = ids.compactMap { memberFrames[$0]?.midX }
        guard centers.count == ids.count else { return }
        drag = MemberDrag(sourceID: memberID, originalIDs: ids,
                          slotCenters: centers, previewIDs: ids)
    }

    private func updateDrag(translation: CGSize) {
        guard var current = drag, !current.released,
              let source = current.originalIDs.firstIndex(of: current.sourceID) else { return }
        // Tracking is direct; only discrete neighbour displacement gets a spring.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        // While the text scrolls the board resists like a rubber band and
        // its neighbours stay where they are.
        let tracked = isLocked
            ? CGSize(width: Self.rubberBand(translation.width), height: Self.rubberBand(translation.height))
            : translation
        withTransaction(transaction) { dragTranslation = tracked }
        guard !isLocked else { return }
        let center = current.slotCenters[source] + translation.width
        let target = current.slotCenters.indices.min {
            abs(current.slotCenters[$0] - center) < abs(current.slotCenters[$1] - center)
        } ?? source
        var order = current.originalIDs
        order.remove(at: source)
        order.insert(current.sourceID, at: target)
        guard order != current.previewIDs else { return }
        current.previewIDs = order
        withAnimation(reorderAnimation) { drag = current }
    }

    /// Resistance of a refused drag: grows with the pull but saturates.
    private static func rubberBand(_ distance: CGFloat, limit: CGFloat = 70) -> CGFloat {
        let pull = abs(distance)
        let resisted = (1 - 1 / (pull * 0.55 / limit + 1)) * limit
        return distance < 0 ? -resisted : resisted
    }

    private func announceLocked() {
        showsLockedNote = true
        AccessibilityNotification.Announcement(String(localized: "播放中不能修改布局，请先停止。")).post()
    }

    private func finishDrag() {
        if drag?.released == false, isLocked {
            // Refused: the board springs back, nothing is sent (B6).
            announceLocked()
            cancelDrag()
            return
        }
        guard var current = drag, !current.released,
              let source = current.originalIDs.firstIndex(of: current.sourceID),
              let destination = current.previewIDs.firstIndex(of: current.sourceID) else {
            cancelDrag()
            return
        }
        guard source != destination else {
            cancelDrag()
            return
        }
        // The target is the original occupant of the destination slot. The
        // coordinator commits the same remove/insert operation once, on release.
        let targetID = current.originalIDs[destination]
        current.released = true
        withAnimation(dropAnimation) {
            drag = current
            dragTranslation = .zero
        }
        Task { @MainActor in
            do { try await onMove(current.sourceID, targetID) }
            catch { /* The caller presents the existing reorder error. */ }
            // Retain the local order until the commit/replay completes, avoiding
            // a flash back to the old playback snapshot while it restarts.
            if drag?.sourceID == current.sourceID, drag?.released == true {
                cancelDrag()
            }
        }
    }

    private func moveAccessibly(_ memberID: String, to targetID: String) {
        guard !engine.isStarting, drag == nil else { return }
        guard !isLocked else {
            announceLocked()
            return
        }
        Task { @MainActor in
            do { try await onMove(memberID, targetID) }
            catch { /* The caller presents the existing reorder error. */ }
        }
    }

    private func cancelDrag() {
        isNativeDragging = false
        withAnimation(dropAnimation) {
            drag = nil
            dragTranslation = .zero
        }
    }

}

/// The line under one board of a group row. A member that is simply
/// connected, ready or playing is described by the group's own status line
/// (the page's mode line and footer), so repeating it under every board said
/// the same thing three times; only what differs for this board (offline,
/// unsupported, uploading, an error) is written. The line keeps its height
/// either way, so a status appearing cannot move the whole preview row.
struct GroupPreviewMemberStatus: View {
    let status: BoardGroupCoordinator.MemberStatus

    /// True where the group's status line already states it for every board.
    static func isStatedByTheGroup(_ status: BoardGroupCoordinator.MemberStatus) -> Bool {
        switch status {
        case .connected, .ready, .playing: true
        case .offline, .unsupported, .uploading, .playingInOtherSet, .error: false
        }
    }

    var body: some View {
        Text(BoardGroupStatusFormatting.text(status))
            .font(.caption2)
            .lineLimit(1)
            .foregroundStyle(BoardGroupStatusFormatting.color(status))
            .opacity(Self.isStatedByTheGroup(status) ? 0 : 1)
            .accessibilityHidden(true)
    }
}

/// Boards left to right at one shared width, spaced by the configured gap
/// columns (see `spacing`). With no width proposed (inside a horizontal scroll view) boards use
/// `minBoardWidth`.
struct BoardRowLayout: Layout {
    let gapColumns: [Int]
    /// One LED column's width as a fraction of a board's width.
    let columnFraction: CGFloat
    let minBoardWidth: CGFloat
    /// The tallest the row may be; boards narrow to fit and the row is
    /// centred in the width it was given.
    var maxHeight: CGFloat = .infinity

    /// Space between two adjacent boards: the configured gap in LED columns
    /// (at least one column so boards never touch). The photo border is not
    /// subtracted, so every step of the gap is visible with the photo on.
    static func spacing(gapColumns columns: Int, boardWidth: CGFloat, columnFraction: CGFloat) -> CGFloat {
        boardWidth * columnFraction * CGFloat(max(1, columns))
    }

    private func gap(after index: Int, boardWidth: CGFloat) -> CGFloat {
        Self.spacing(gapColumns: index < gapColumns.count ? gapColumns[index] : 0,
                     boardWidth: boardWidth, columnFraction: columnFraction)
    }

    private func totalWidth(boardWidth: CGFloat, count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * boardWidth + (0..<(count - 1)).reduce(0) { $0 + gap(after: $1, boardWidth: boardWidth) }
    }

    /// Widest board width whose row still fits `available` (total width is
    /// monotonic in board width, so bisect), floored at `minBoardWidth`.
    private func boardWidth(available: CGFloat?, count: Int) -> CGFloat {
        guard let available, available.isFinite, count > 0 else { return minBoardWidth }
        var low: CGFloat = 0
        var high = available / CGFloat(count)
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if totalWidth(boardWidth: mid, count: count) <= available { low = mid } else { high = mid }
        }
        return max(low, minBoardWidth)
    }

    private func rowHeight(at width: CGFloat, subviews: Subviews) -> CGFloat {
        subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }.max() ?? 0
    }

    /// The board width that fits the available width and the height cap. A
    /// cell's height is the board's (proportional to its width) plus a caption
    /// of fixed height, so the cap applies to the board part only: two
    /// measurements give the proportion and the caption, and the width solves
    /// the cap directly. Never narrower than `minBoardWidth`: below that the
    /// row scrolls sideways rather than shrinking to slivers.
    private func fittedWidth(available: CGFloat?, subviews: Subviews) -> CGFloat {
        let width = boardWidth(available: available, count: subviews.count)
        guard maxHeight.isFinite, maxHeight > 0, !subviews.isEmpty else { return width }
        let low = rowHeight(at: minBoardWidth, subviews: subviews)
        let high = rowHeight(at: minBoardWidth * 2, subviews: subviews)
        let slope = (high - low) / minBoardWidth
        guard slope > 0.01 else { return width }
        let caption = max(0, low - slope * minBoardWidth)
        let capped = (maxHeight - caption) / slope
        return max(minBoardWidth, min(width, capped))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = fittedWidth(available: proposal.width, subviews: subviews)
        let height = rowHeight(at: width, subviews: subviews)
        return CGSize(width: totalWidth(boardWidth: width, count: subviews.count), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = fittedWidth(available: bounds.width, subviews: subviews)
        // Centre the row when the boards hit their minimum width limit
        // exactly and leave slack.
        var x = bounds.minX + max(0, (bounds.width - totalWidth(boardWidth: width, count: subviews.count)) / 2)
        var slotXs: [CGFloat] = []
        for index in subviews.indices {
            slotXs.append(x)
            x += width + gap(after: index, boardWidth: width)
        }
        for subview in subviews {
            let slot = min(max(0, subview[BoardSlotKey.self]), max(0, slotXs.count - 1))
            subview.place(at: CGPoint(x: slotXs[slot], y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: nil))
        }
    }
}


private struct BoardSlotKey: LayoutValueKey {
    static let defaultValue = 0
}

private struct MemberFrameKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

#if !targetEnvironment(macCatalyst)
/// One native recognizer covers the hold and the movement. A scroll pan waits
/// for this recognizer to fail: short swipes exceed its movement tolerance and
/// scroll normally, while a completed long press owns the subsequent drag.
@MainActor
private struct NativeMemberDragHandle: UIViewRepresentable {
    var isEnabled: Bool
    var onBegan: () -> Void
    var onChanged: (CGSize) -> Void
    var onEnded: (CGSize) -> Void
    var onCancelled: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> HandleView {
        let view = HandleView()
        let recognizer = UILongPressGestureRecognizer(target: context.coordinator,
                                                       action: #selector(Coordinator.handle(_:)))
        recognizer.minimumPressDuration = 0.25
        recognizer.allowableMovement = 10
        recognizer.cancelsTouchesInView = false
        view.addGestureRecognizer(recognizer)
        view.recognizer = recognizer
        return view
    }

    func updateUIView(_ view: HandleView, context: Context) {
        context.coordinator.parent = self
        view.recognizer?.isEnabled = isEnabled
        view.bindScrollPans()
    }

    final class HandleView: UIView {
        weak var recognizer: UILongPressGestureRecognizer?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            bindScrollPans()
        }
        func bindScrollPans() {
            guard let recognizer else { return }
            var ancestor = superview
            while let current = ancestor {
                if let scroll = current as? UIScrollView {
                    scroll.panGestureRecognizer.require(toFail: recognizer)
                }
                ancestor = current.superview
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: NativeMemberDragHandle
        private var origin: CGPoint?
        init(_ parent: NativeMemberDragHandle) { self.parent = parent }

        @objc func handle(_ recognizer: UILongPressGestureRecognizer) {
            guard let view = recognizer.view, let window = view.window else { return }
            let location = view.convert(recognizer.location(in: view), to: window)
            // Keep the origin in window space so moving the cell cannot feed
            // back into tracking. Convert both points using the current view:
            // their difference follows its rotated axes and cancels its offset.
            let translation: CGSize
            if let origin {
                let start = view.convert(origin, from: window)
                let current = view.convert(location, from: window)
                translation = CGSize(width: current.x - start.x, height: current.y - start.y)
            } else {
                translation = .zero
            }
            switch recognizer.state {
            case .began:
                origin = location
                parent.onBegan()
            case .changed:
                parent.onChanged(translation)
            case .ended:
                parent.onEnded(translation)
                origin = nil
            case .cancelled, .failed:
                if origin != nil { parent.onCancelled() }
                origin = nil
            default: break
            }
        }
    }
}
#endif
