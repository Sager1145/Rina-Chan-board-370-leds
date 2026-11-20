import SwiftUI
import RinaCore

/// Multi-board scroll preview for a targeted `BoardGroup` (BOARD_GROUP_SPEC.md
/// §3): every member is drawn side by side with a visible gap and a label
/// (number + name + status) underneath, and can be reordered by dragging
/// one board to a new position (a click-and-drag on the Mac, a long press on
/// iPhone and iPad; `BoardReorderHandle`). Cells only light up for content the boards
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
    /// Which members are paused (J9): only a member's own tile holds still.
    @Environment(PageScope.self) private var scope: PageScope?
    /// The last live frame of each tile, for a tile that is paused.
    @State private var holds = GroupTileHolds()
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
    @State private var drag: MemberDrag?
    /// The dragged board's offset from its slot, kept apart from `drag` so it
    /// tracks the pointer with no animation while neighbours spring.
    @State private var dragTranslation: CGSize = .zero
    @State private var memberFrames: [String: CGRect] = [:]
    /// A drag while the text scrolls: the note under the row says why the
    /// order cannot change until the layout unlocks.
    @State private var showsLockedNote = false
    /// Restarts the countdown that hides the note after a refused drag
    /// (`lockedNoteDuration`); nil while no countdown runs.
    @State private var lockedNoteCountdown: UUID?

    private struct MemberDrag {
        /// One drop; its commit and its fallback never touch a later drag.
        let id = UUID()
        var reorder: BoardReorderDrag
        /// Dropped on a new slot; the row keeps the new order until the
        /// store has it.
        var released = false
        /// `onMove` returned without an error.
        var committed = false
        /// The row draws the boards in `previewIDs` order (`drawnIDs`).
        var orderDrawn = false
        var sourceID: String { reorder.sourceID }
        var previewIDs: [String] { reorder.previewIDs }
        var originalIDs: [String] { reorder.originalIDs }
    }

    /// Neighbours make room like widgets on the Home Screen: SwiftUI's
    /// native `snappy` spring (bounce 0.15). They only ever travel one slot,
    /// so the small overshoot stays a couple of points.
    private var reorderAnimation: Animation? {
        reduceMotion ? nil : .snappy(duration: 0.3)
    }

    /// The dragged board settling into its slot, or springing back: SwiftUI's
    /// native `smooth` spring (bounce 0), so a long throw never overshoots
    /// its slot. A bouncy spring overshoots in proportion to the distance,
    /// which sent a far drop well past its place (owner, 2026-11-15). It is
    /// still a spring, so it keeps the velocity of whatever interrupts it
    /// and a new drag can pick the board up again at once.
    private var dropAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.32)
    }

    /// When a drop is committed, after the release: `dropAnimation` is then
    /// within 0.1% of the distance from its slot (under half a point), so the
    /// redraw the commit causes lands after the motion. SwiftUI's own
    /// `.removed` completion of the spring came only after about 0.85 s, and
    /// a new lift waits for the commit; `.logicallyComplete` (0.35 s) still
    /// left the board a few points out (O5, measured in
    /// `GroupPreviewDragTests`).
    static let dropSettle: Duration = .milliseconds(500)

    /// Identity of what the boards run; a held frame never outlives it.
    private var contentKey: String {
        guard let snapshot = engine.playbackSnapshot else { return "" }
        return "\(snapshot.groupID)|\(snapshot.sourceText)|\(snapshot.frameCount)|\(snapshot.viewportXs)"
    }

    /// The text scrolls: the order waits for Stop (B6).
    private var isLocked: Bool { coordinator.isLayoutLocked(group: group) }
    /// This group's own playback; another set playing does not touch the preview.
    private var engine: BoardGroupCoordinator { coordinator.engine(for: group.id) }

    /// How long the note stays after a refused drag ends (O4).
    static let lockedNoteDuration: Duration = .seconds(3)

    private static let minCellSide: CGFloat = 70
    /// Covers the lift: scale 1.08 of a board plus its shadow.
    private static let liftMargin: CGFloat = 16

    /// The playback the row draws, or nil for the dark row: the launch
    /// gate is pending, or nothing is uploaded or synced.
    private var liveSnapshot: BoardGroupCoordinator.PlaybackSnapshot? {
        guard router?.launchPreviewPending != true, let snapshot = engine.playbackSnapshot,
              GroupPreviewPolicy.mode(snapshotGroupID: snapshot.groupID, groupID: group.id,
                                      isPaused: engine.isPaused) != .dark
        else { return nil }
        return snapshot
    }

    /// The boards in the order the row draws them.
    private var drawnIDs: [String] {
        (liveSnapshot?.memberOrder ?? group.members).map(\.physicalBoardID)
    }

    var body: some View {
        Group {
            if showsOneBoard {
                oneBoardPreview
            } else if let snapshot = liveSnapshot {
                livePreview(snapshot: snapshot)
            } else {
                // No preview. The dark row stays so boards can still be
                // drag-reordered.
                boardRow(members: group.members) { _ in PackedFrame() }
            }
        }
        .statusProbe(showsOneBoard ? "previewGroupOneBoard" : "previewSideBySide")
        // One tick when a neighbour makes room, not one per cell, and none on
        // the lift or the drop (those have their own feedback).
        .sensoryFeedback(.selection, trigger: drag?.previewIDs) { old, new in old != nil && new != nil }
        // Over the row's bottom edge (the lift margin under the boards'
        // labels), so the note coming and going never resizes the preview.
        .overlay(alignment: .bottomLeading) {
            if showsLockedNote && isLocked {
                Text(engine.display.isStatic
                     ? "静态显示中不能修改布局，请先切换到滚动并停止。"
                     : "播放中不能修改布局，请先停止。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.thinMaterial, in: Capsule())
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("group.preview.lockedNote")
                    .statusProbe("groupLockedNote")
                    .transition(.opacity)
            }
        }
        .task(id: lockedNoteCountdown) {
            guard lockedNoteCountdown != nil else { return }
            try? await Task.sleep(for: Self.lockedNoteDuration)
            guard !Task.isCancelled else { return }
            withAnimation { showsLockedNote = false }
        }
        #if DEBUG
        .overlay(alignment: .topLeading) {
            if GroupDragTrace.isExposed {
                // UI tests cannot look while a press runs; this says what
                // the last drag did.
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityLabel(Text(verbatim: "drag trace"))
                    .accessibilityValue(GroupDragTrace.shared.summary)
                    .accessibilityIdentifier("group.preview.dragTrace")
            }
        }
        #endif
        .onChange(of: isLocked) { _, locked in
            if !locked {
                showsLockedNote = false
                lockedNoteCountdown = nil
            }
            // Play or Stop during a drag: the neighbours go back to their
            // slots or make room again; the drop decides with the new lock.
            guard var current = drag, !current.released else { return }
            current.reorder.setLocked(locked)
            if locked {
                lockedNoteCountdown = nil
                showsLockedNote = true
            }
            withAnimation(reorderAnimation) { drag = current }
        }
        .onChange(of: engine.isStarting) { _, starting in
            if starting, drag?.released == false { cancelDrag() }
        }
        .onChange(of: group.members.map(\.physicalBoardID)) { _, ids in
            if let drag, !drag.released, ids != drag.originalIDs { cancelDrag() }
        }
        // The dropped order reached the row (often one update after the
        // store has it): only now may the drag go (J14b).
        .onChange(of: drawnIDs) { _, ids in
            if let drag, drag.released, ids == drag.previewIDs { noteDrop(drag.id, orderDrawn: true) }
        }
        .onChange(of: group.id) { _, _ in
            flushPendingDrop()
            cancelDrag()
            holds.reset()
        }
        .onChange(of: contentKey) { _, _ in holds.reset() }
        .onDisappear {
            flushPendingDrop()
            cancelDrag()
        }
    }

    // MARK: - Live (playing/paused) preview

    /// Per cell: only a board the coordinator has positive evidence is
    /// actually running this content (`GroupPreviewPolicy.cellIsLive`) draws
    /// the live bitmap window; every other cell (offline, superseded,
    /// uploading, not yet a participant) draws a dark placeholder frame.
    @ViewBuilder
    private func livePreview(snapshot: BoardGroupCoordinator.PlaybackSnapshot) -> some View {
        let row = { (frameIndex: Int) in
            boardRow(members: snapshot.memberOrder) { index in
                liveFrame(snapshot: snapshot, member: index, at: frameIndex)
            }
        }
        if engine.isPaused {
            // A still frame; step() changes pausedFrame, which re-renders.
            row(engine.currentFrame() ?? 0)
        } else {
            TimelineView(.animation(minimumInterval: Double(max(snapshot.intervalMs, 1)) / 1000)) { _ in
                row(engine.currentFrame() ?? 0)
            }
        }
    }

    /// What member `index` of `snapshot` shows at `frameIndex`. Only a board
    /// the coordinator has positive evidence is running this content
    /// (`GroupPreviewPolicy.cellIsLive`) draws the live window; any other
    /// draws a dark frame.
    private func liveFrame(snapshot: BoardGroupCoordinator.PlaybackSnapshot, member index: Int,
                           at frameIndex: Int) -> PackedFrame {
        let member = snapshot.memberOrder[index]
        let isLive = GroupPreviewPolicy.cellIsLive(
            coordinator.status(for: member, in: group.id),
            isLiveParticipant: engine.isLiveParticipant(member),
            groupPaused: engine.isPaused
        )
        let live = isLive
            ? snapshot.playback.frame(of: snapshot.bitmap, at: frameIndex, viewportX: snapshot.viewportXs[index])
            : PackedFrame()
        // A member outside the page's mode holds its last frame; the
        // others keep scrolling.
        return holds.frame(for: member.physicalBoardID, live: live, isLive: isLive,
                           paused: scope?.pausesGroupMember(member) ?? false)
    }

    // MARK: - One board for a mirror group

    /// A mirror group shows the same on every board, so one board stands for
    /// them all, drawn in the single-board row (`BoardPreviewRow`): the same
    /// width, the same phone cap and no caption, so going between a board
    /// and its group never changes the preview's height (N1 a). One board
    /// has nothing to reorder.
    @ViewBuilder
    private var oneBoardPreview: some View {
        if let snapshot = liveSnapshot, !snapshot.memberOrder.isEmpty {
            if engine.isPaused {
                oneBoardRow(liveFrame(snapshot: snapshot, member: 0, at: engine.currentFrame() ?? 0))
            } else {
                TimelineView(.animation(minimumInterval: Double(max(snapshot.intervalMs, 1)) / 1000)) { _ in
                    oneBoardRow(liveFrame(snapshot: snapshot, member: 0, at: engine.currentFrame() ?? 0))
                }
            }
        } else {
            oneBoardRow(PackedFrame())
        }
    }

    private func oneBoardRow(_ frame: PackedFrame) -> some View {
        BoardPreviewRow(frame: frame, color: color, brightness: brightness,
                        accessibilityDescription: String(localized: "\(group.name) 的预览"))
    }

    // MARK: - Draft (not yet playing) preview

    // MARK: - Shared row layout

    @ViewBuilder
    private func boardRow(members allMembers: [BoardGroup.Member], frame: @escaping (Int) -> PackedFrame) -> some View {
        let members = showsOneBoard ? Array(allMembers.prefix(1)) : allMembers
        let usePhoto = LEDBoardPreview.drawsPhoto(showBoardImage: showBoardPhoto)
        let layout = BoardRowLayout(
            columnFraction: LEDBoardLayout.columnWidthFraction(usePhoto: usePhoto),
            minBoardWidth: Self.minCellSide,
            // The lift margin above and below counts inside the page's cap, so
            // the row is the same height whether it scrolls or not.
            maxHeight: paneMaximumHeight.isFinite ? max(0, paneMaximumHeight - 2 * Self.liftMargin) : paneMaximumHeight
        )
        // Fit every board across the width; once they'd shrink below
        // `minCellSide`, keep that size and scroll sideways instead.
        ViewThatFits(in: .horizontal) {
            layout { boardCells(members: members, frame: frame) }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Self.liftMargin)
            ScrollView(.horizontal, showsIndicators: false) {
                layout { boardCells(members: members, frame: frame) }
                    // Room inside the clip for the lifted board (scale, shadow).
                    .padding(Self.liftMargin)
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
                // Mac: a click-and-drag; iPhone and iPad: a long press, so a
                // quick swipe still scrolls the row.
                .overlay {
                    BoardReorderHandle(isEnabled: !engine.isStarting) { phase in
                        switch phase {
                        case .began: return beginMemberDrag(memberID: member.physicalBoardID, ids: ids)
                        case .changed(let translation): updateDrag(translation: translation)
                        case .ended(let translation): finishDrag(at: translation)
                        case .cancelled: cancelDrag(outcome: "cancelled")
                        }
                        return true
                    }
                    .accessibilityHidden(true)
                }
                .accessibilityActions {
                    if index > 0 {
                        Button("向左移动") { moveAccessibly(member.physicalBoardID, to: ids[index - 1]) }
                    }
                    if index + 1 < ids.count {
                        Button("向右移动") { moveAccessibly(member.physicalBoardID, to: ids[index + 1]) }
                    }
                }
                // VoiceOver: swipe up or down moves the board right or left.
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment where index + 1 < ids.count:
                        moveAccessibly(member.physicalBoardID, to: ids[index + 1])
                    case .decrement where index > 0:
                        moveAccessibly(member.physicalBoardID, to: ids[index - 1])
                    default:
                        break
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
        .overlay(alignment: .top) {
            if scope?.showsGroupTileNotice(member) == true { GroupTilePausedNotice() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("板 \(index + 1)，\(name)，\(BoardGroupStatusFormatting.text(status))")
        .accessibilityIdentifier("group.preview.member.\(member.physicalBoardID)")
        .accessibilityValue("\(frame.litCount) / \(PackedFrame.ledCount)")
        .disabled(engine.isStarting)
    }

    /// A new lift needs no drag under way and none still committing its drop
    /// (`released`): a drag value exists until the commit has finished and
    /// the row draws the new order.
    /// `dragReleased` is nil without a drag, else the drag's `released`.
    static func mayLift(isStarting: Bool, dragReleased: Bool?) -> Bool { !isStarting && dragReleased == nil }

    /// False while another board is lifted (a second finger) or the row
    /// cannot be dragged: that board's handle then ignores its press.
    private func beginMemberDrag(memberID: String, ids: [String]) -> Bool {
        guard Self.mayLift(isStarting: engine.isStarting, dragReleased: drag?.released),
              let reorder = BoardReorderDrag(sourceID: memberID, ids: ids, frames: memberFrames, locked: isLocked)
        else { return false }
        withTransaction(Transaction(animation: nil)) { dragTranslation = .zero }
        drag = MemberDrag(reorder: reorder)
        // B6: the drag may start while the text scrolls; the note says at
        // once that the order will not change.
        if isLocked {
            // Stays for the whole drag; the countdown starts when it ends.
            lockedNoteCountdown = nil
            withAnimation { showsLockedNote = true }
        }
        #if DEBUG
        GroupDragTrace.shared.began(locked: isLocked)
        #endif
        return true
    }

    private func updateDrag(translation: CGSize) {
        guard var current = drag, !current.released else { return }
        let before = current.previewIDs
        current.reorder.move(to: translation)
        // The board follows the pointer directly, locked or not.
        var direct = Transaction()
        direct.disablesAnimations = true
        withTransaction(direct) { dragTranslation = current.reorder.translation }
        #if DEBUG
        GroupDragTrace.shared.followed(current.reorder.translation)
        #endif
        guard current.previewIDs != before else {
            withTransaction(direct) { drag = current }
            return
        }
        // Neighbours make room with a spring.
        withAnimation(reorderAnimation) { drag = current }
        #if DEBUG
        GroupDragTrace.shared.slotChanged()
        #endif
    }

    /// Shows the note and starts its countdown: the drag that was refused
    /// has ended (or VoiceOver's move was refused).
    private func announceLocked() {
        showsLockedNote = true
        lockedNoteCountdown = UUID()
        AccessibilityNotification.Announcement(String(localized: "播放中不能修改布局，请先停止。")).post()
    }

    @State private var dropTask: Task<Void, Never>?

    /// The release's last move goes into the drop's own animated update. A
    /// separate unanimated write of the drag just before it (as a `changed`
    /// would make) could take the whole release update with it, and the
    /// board then snapped into its slot instead of gliding (Z1).
    private func finishDrag(at translation: CGSize) {
        guard var current = drag, !current.released else { return }
        current.reorder.move(to: translation)
        switch current.reorder.end() {
        case .springBack(.locked):
            // Refused: the board springs back, nothing is sent (B6).
            announceLocked()
            cancelDrag(outcome: "locked")
        case .springBack(.noMove):
            cancelDrag(outcome: "noMove")
        case .commit(let sourceID, let targetID):
            // The board settles into its new slot; the coordinator commits
            // the same remove/insert once, when the board has settled (O5):
            // the store change redraws the whole page, which held the main
            // thread for several frames and froze the board mid-flight when
            // it ran at the release. Until then the row keeps the dropped
            // order (`released`), so nothing on screen waits for the store.
            current.released = true
            let dropID = current.id
            withAnimation(dropAnimation) {
                drag = current
                dragTranslation = .zero
            }
            engine.pendingMove = (sourceID, targetID)
            commitDrop(dropID, from: sourceID, to: targetID, after: dropAnimation == nil ? .zero : Self.dropSettle)
            #if DEBUG
            GroupDragTrace.shared.ended("commit")
            #endif
        }
    }

    /// Hands drop `dropID` to `onMove` `delay` after the release.
    /// Cancelling `dropTask` ends the wait: the commit then runs at once
    /// (`flushPendingDrop`), and so does a Play pressed meanwhile
    /// (`BoardGroupCoordinator.applyPendingMove`, which takes it first).
    private func commitDrop(_ dropID: UUID, from sourceID: String, to targetID: String, after delay: Duration) {
        let pendingEngine = engine
        dropTask = Task { @MainActor in
            if delay > .zero { try? await Task.sleep(for: delay) }
            let committed: Bool
            do {
                if pendingEngine.pendingMove != nil {
                    pendingEngine.pendingMove = nil
                    try await onMove(sourceID, targetID)
                }
                committed = true
            } catch BoardGroupCoordinator.GroupPlayError.layoutLocked {
                announceLocked()
                committed = false
            } catch {
                // The caller presents the existing reorder error.
                committed = false
            }
            guard drag?.id == dropID else { return }
            guard committed else {
                cancelDrag()
                return
            }
            noteDrop(dropID, committed: true)
            guard drag?.id == dropID else { return }
            // The new order never reached the row: spring back to the
            // order it draws rather than keep the next lift blocked.
            try? await Task.sleep(for: .seconds(1))
            if drag?.id == dropID { cancelDrag() }
        }
    }

    /// Records the commit or the drawn order of drop `id`. Once both are in,
    /// the drag goes with no animation: every board already sits in the slot
    /// it keeps, so nothing moves. Clearing it earlier, while the row still
    /// had the old order, sent every board towards its old slot and the new
    /// order then landed under that spring: the dropped board bounced out
    /// and the neighbours were knocked a slot away (J14b).
    private func noteDrop(_ id: UUID, committed: Bool = false, orderDrawn: Bool = false) {
        guard var current = drag, current.id == id, current.released else { return }
        current.committed = current.committed || committed
        current.orderDrawn = current.orderDrawn || orderDrawn
        var quiet = Transaction()
        quiet.disablesAnimations = true
        withTransaction(quiet) { drag = current.committed && current.orderDrawn ? nil : current }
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

    /// A released drop whose commit still waits: store it now, so what the
    /// row shows when the drag is cleared is what the store holds.
    private func flushPendingDrop() { dropTask?.cancel() }

    /// Settles the board back into its slot (or ends a committed drop);
    /// `outcome` records why a drag under way ended.
    private func cancelDrag(outcome: String? = nil) {
        #if DEBUG
        if let outcome, drag?.released == false { GroupDragTrace.shared.ended(outcome) }
        #endif
        // A locked drag that was cancelled rather than dropped: its note
        // goes the same way.
        if showsLockedNote, lockedNoteCountdown == nil { lockedNoteCountdown = UUID() }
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

/// Boards left to right at one shared width, one LED column apart (see
/// `spacing`): the stitch gap setting drives the content, never the preview
/// spacing (J1). With no width proposed (inside a horizontal scroll view)
/// boards use `minBoardWidth`.
struct BoardRowLayout: Layout {
    /// One LED column's width as a fraction of a board's width.
    let columnFraction: CGFloat
    let minBoardWidth: CGFloat
    /// The tallest the row may be; boards narrow to fit and the row is
    /// centred in the width it was given.
    var maxHeight: CGFloat = .infinity

    /// Space between two adjacent boards: always exactly one LED column of
    /// the drawn board, so boards never touch whatever the gap setting is.
    static func spacing(boardWidth: CGFloat, columnFraction: CGFloat) -> CGFloat {
        boardWidth * columnFraction
    }

    /// Left edge of each slot, one column of spacing apart.
    static func slotXs(boardWidth: CGFloat, columnFraction: CGFloat, count: Int, startX: CGFloat) -> [CGFloat] {
        (0..<count).map { startX + CGFloat($0) * (boardWidth + spacing(boardWidth: boardWidth, columnFraction: columnFraction)) }
    }

    private func gap(boardWidth: CGFloat) -> CGFloat {
        Self.spacing(boardWidth: boardWidth, columnFraction: columnFraction)
    }

    private func totalWidth(boardWidth: CGFloat, count: Int) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * boardWidth + CGFloat(count - 1) * gap(boardWidth: boardWidth)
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
        let slotXs = Self.slotXs(boardWidth: width, columnFraction: columnFraction, count: subviews.count,
                                 startX: bounds.minX + max(0, (bounds.width - totalWidth(boardWidth: width, count: subviews.count)) / 2))
        for subview in subviews {
            let slot = min(max(0, subview[BoardSlotKey.self]), max(0, slotXs.count - 1))
            subview.place(at: CGPoint(x: slotXs[slot], y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: nil))
        }
    }
}


/// The last live frame of each tile of the group row, so a paused tile keeps
/// the picture it had (`PausedHold`) while the other tiles keep scrolling.
/// A reference type: the row's body calls it while drawing.
final class GroupTileHolds {
    private var lastLive: [String: PackedFrame] = [:]

    /// Only a frame that was really live (`isLive`) is remembered: the blank
    /// of a member that just left the stitch must not become its held picture.
    func frame(for boardID: String, live: PackedFrame, isLive: Bool, paused: Bool) -> PackedFrame {
        if paused {
            if let held = lastLive[boardID] { return held }
            if isLive { lastLive[boardID] = live }
            return live
        }
        if isLive { lastLive[boardID] = live }
        return live
    }

    func reset() { lastLive.removeAll() }
}

/// One small line on a paused tile: the picture stays visible, no black layer.
private struct GroupTilePausedNotice: View {
    var body: some View {
        Text("此板不在当前模式，预览已暂停")
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .foregroundStyle(.orange)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(4)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .statusProbe("groupTilePaused")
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

#if DEBUG
/// What the last preview drag did, for tests: hosted tests read it, and with
/// the launch argument `-groupDragTrace YES` a hidden element carries it for
/// UI tests, which cannot look while a press runs. Compiled out of Release.
@MainActor @Observable final class GroupDragTrace {
    static let shared = GroupDragTrace()
    static var isExposed: Bool { UserDefaults.standard.bool(forKey: "groupDragTrace") }

    private(set) var lifts = 0
    private(set) var locked = false
    /// The furthest the board followed the pointer sideways.
    private(set) var maxFollow: CGFloat = 0
    private(set) var slotChanges = 0
    private(set) var outcome = ""

    var summary: String {
        "lifts=\(lifts) locked=\(locked ? 1 : 0) follow=\(Int(maxFollow.rounded())) slots=\(slotChanges) outcome=\(outcome)"
    }

    func reset() {
        lifts = 0
        locked = false
        maxFollow = 0
        slotChanges = 0
        outcome = ""
    }

    func began(locked: Bool) {
        reset()
        lifts = 1
        self.locked = locked
    }

    func followed(_ translation: CGSize) { maxFollow = max(maxFollow, abs(translation.width)) }
    func slotChanged() { slotChanges += 1 }
    func ended(_ outcome: String) { self.outcome = outcome }
}
#endif
