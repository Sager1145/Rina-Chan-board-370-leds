import Foundation
import RinaCore

/// What one physical board's output is doing right now.
struct BoardRuntime: Equatable, Sendable {
    let physicalBoardID: String
    var mode: OutputArbitration.BoardMode
    /// How many boards the stitch this board plays in has ("拼接 2/3").
    var stitchSize: Int?
    /// The auto interval the board reports ("自动 2.5 秒").
    var autoIntervalMs: Int?
    /// The face cycle is the app's device-clock one ("同步轮播"), not the
    /// firmware's own auto mode. Both are `.auto`.
    var isSyncedCycle = false
}

/// One `BoardRuntime` per physical board, keyed by `physicalBoardID`.
///
/// Nothing is stored: each read derives the mode from the board's output
/// lease and its reported status, so a row can never show a mode that has
/// drifted from them.
@Observable
@MainActor
final class BoardRuntimeStore {
    /// The group scroll a board holds a `.group` lease for.
    struct GroupPlayback: Equatable, Sendable {
        var slot: Int
        var memberCount: Int
        var isStitched: Bool
        var phase: OutputArbitration.StitchPhase
    }

    private let sessions: BoardSessionStore
    private let groups: BoardGroupStore
    private let coordinator: BoardGroupPlayback
    /// Whether the device-clock face cycle runs. Its boards stay in
    /// firmware manual mode, so their status cannot tell.
    private let isInSyncedAuto: (BoardConnection) -> Bool

    init(sessions: BoardSessionStore, groups: BoardGroupStore, coordinator: BoardGroupPlayback,
         isInSyncedAuto: @escaping (BoardConnection) -> Bool) {
        self.sessions = sessions
        self.groups = groups
        self.coordinator = coordinator
        self.isInSyncedAuto = isInSyncedAuto
    }

    func runtime(for physicalBoardID: String) -> BoardRuntime {
        runtime(for: physicalBoardID, on: sessions.session(matchingGroupMember: physicalBoardID)?.connection)
    }

    /// The board on `connection`, which may not have said who it is yet.
    func runtime(on connection: BoardConnection) -> BoardRuntime {
        runtime(for: connection.boardIdentity ?? connection.lastKnownBoardIdentity ?? "", on: connection)
    }

    private func runtime(for physicalBoardID: String, on connection: BoardConnection?) -> BoardRuntime {
        let lease = connection?.output.source
        let playback = lease == .group ? groupPlayback(of: physicalBoardID) : nil
        let mode = Self.mode(
            isConnected: connection?.connectionState == .connected,
            lease: lease,
            status: connection?.status,
            preview: connection?.preview,
            groupPlayback: playback,
            sharesScrollTimeline: connection.map { sharesScrollTimeline($0, boardID: physicalBoardID) } ?? false,
            syncedAutoRunning: connection.map(isInSyncedAuto) ?? false)
        var runtime = BoardRuntime(physicalBoardID: physicalBoardID, mode: mode)
        if case .stitched = mode { runtime.stitchSize = playback?.memberCount }
        // Only the firmware's own cycle reports its interval; the synced
        // cycle runs on the app's.
        runtime.isSyncedCycle = mode == .auto && lease == .automatic && (connection.map(isInSyncedAuto) ?? false)
        if mode == .auto, !runtime.isSyncedCycle, let ms = connection?.status?.renderer?.autoIntervalMs, ms > 0 {
            runtime.autoIntervalMs = ms
        }
        return runtime
    }

    /// Whether another board is scrolling the upload this board holds. Each
    /// upload has its own timeline id, so only a group upload shares one.
    private func sharesScrollTimeline(_ connection: BoardConnection, boardID: String) -> Bool {
        guard let timelineID = connection.status?.renderer?.scrollTimelineId, !timelineID.isEmpty else { return false }
        return sessions.sessions.contains { session in
            let other = session.connection
            // The same board over its second link is not another board.
            guard other.connectionState == .connected, other.boardIdentity != boardID,
                  let renderer = other.status?.renderer else { return false }
            return renderer.firmwareScrollActive == true && renderer.scrollTimelineId == timelineID
        }
    }

    /// The group scroll being prepared wins over the one still playing: a
    /// board claimed for the new one has already left the old one.
    private func groupPlayback(of physicalBoardID: String) -> GroupPlayback? {
        let starting = coordinator.startingGroupIDs
        // A board in two sets belongs to the one whose playback holds its lease.
        let lease = sessions.session(matchingGroupMember: physicalBoardID)?.connection
        var candidates: [(groupID: UUID, group: BoardGroup, slot: Int, phase: OutputArbitration.StitchPhase)] = []
        for groupID in starting + coordinator.activeGroupIDs {
            guard let group = groups.groups.first(where: { $0.id == groupID }),
                  let slot = group.members.firstIndex(where: { $0.physicalBoardID == physicalBoardID }),
                  !candidates.contains(where: { $0.groupID == groupID })
            else { continue }
            let engine = coordinator.engine(for: groupID)
            let phase: OutputArbitration.StitchPhase
            if starting.contains(groupID) {
                phase = .preparing
            } else if engine.isPaused {
                phase = .paused
            } else if engine.isPlaying {
                phase = .playing
            } else {
                continue
            }
            candidates.append((groupID, group, slot, phase))
        }
        let chosen = candidates.first { candidate in
            lease.map { coordinator.engine(for: candidate.groupID).holdsLease(on: $0) } ?? false
        } ?? candidates.first
        guard let chosen else { return nil }
        return GroupPlayback(slot: chosen.slot, memberCount: chosen.group.members.count,
                             isStitched: chosen.group.mode == .stitched, phase: chosen.phase)
    }

    /// The stitch this app is preparing, playing or holding paused, as the
    /// arbitration sees it: its members in slot order.
    func engagedStitches() -> [EngagedStitch] {
        var engaged: [EngagedStitch] = []
        for groupID in coordinator.startingGroupIDs + coordinator.activeGroupIDs {
            guard !engaged.contains(where: { $0.id == groupID }),
                  let group = groups.groups.first(where: { $0.id == groupID }),
                  group.mode == .stitched, group.members.count >= EngagedStitch.minMembers else { continue }
            engaged.append(EngagedStitch(id: groupID, memberIDs: group.members.map(\.physicalBoardID)))
        }
        return engaged
    }

    /// The groups this app is preparing, playing or holding paused, mirror or
    /// stitched, for labelling their boards. Arbitration uses `engagedStitches()`.
    func engagedGroups() -> [BoardGroup] {
        var ids: [UUID] = []
        for id in coordinator.startingGroupIDs + coordinator.activeGroupIDs where !ids.contains(id) {
            ids.append(id)
        }
        return ids.compactMap { id in groups.groups.first { $0.id == id } }
    }

    func stopStitch(_ id: UUID) async {
        guard let group = groups.groups.first(where: { $0.id == id }) else { return }
        await coordinator.stop(group: group)
    }

    /// Whether every connected board an output asked of `connection` would
    /// go to shows a plain face: nothing runs on it that a frame would stop.
    static func showsPlainFaces(around connection: BoardConnection) -> Bool {
        let boards = connection.arbiter.members(around: connection).compactMap { $0.connection() }
            .filter { $0.connectionState == .connected }
        return !boards.isEmpty && boards.allSatisfy { board in
            // Without the stores, the lease stands for what they would say:
            // a group lease is a scroll, an automatic one the synced cycle.
            let mode = mode(isConnected: true, lease: board.output.source, status: board.status,
                            preview: board.preview, groupPlayback: nil, sharesScrollTimeline: false,
                            syncedAutoRunning: true)
            return board.output.source != .group && (mode == .idle || mode == .manualFace)
        }
    }

    /// Lease source + reported status → mode.
    ///
    /// The lease is trusted for what the app streams itself (lip sync,
    /// performance, video, debug, a group scroll): only the app knows it is
    /// sending those frames. The board is trusted for what its firmware runs
    /// by itself (auto, a scroll), which a button on the board can start or
    /// end under a lease that still names something else.
    nonisolated static func mode(
        isConnected: Bool,
        lease: BoardOutputSource?,
        status: DeviceStatus?,
        preview: PreviewSync?,
        groupPlayback: GroupPlayback?,
        sharesScrollTimeline: Bool,
        syncedAutoRunning: Bool
    ) -> OutputArbitration.BoardMode {
        guard isConnected else { return .offline }
        if lease == .group, let groupPlayback {
            return groupPlayback.isStitched
                ? .stitched(slot: groupPlayback.slot, phase: groupPlayback.phase)
                : .syncedText
        }
        guard let status else { return .unknown }

        switch lease {
        case .lipSync: return .lipSync
        case .performance: return .performance
        case .video: return .video
        case .debug: return .debug
        case .automatic:
            if syncedAutoRunning { return .auto }
        case .manual, .text, .group, nil:
            break
        }

        switch BoardResumeMode.resolve(status: status, preview: preview) {
        case .text:
            // A group scroll this app is not playing was started elsewhere,
            // or before this launch. A pause takes the firmware out of group
            // timing, so a paused one is known by its upload instead.
            let isGroupScroll = BoardResumeMode.isGroupTimed(status: status, preview: preview)
                || (sharesScrollTimeline && BoardResumeMode.isScrollPaused(status: status, preview: preview))
            return isGroupScroll ? .observedTimeline : .textScroll
        case .lipSync: return .lipSync
        case .performance: return .performance
        case .video: return .video
        case .control, nil:
            if BoardResumeMode.isAuto(status: status, preview: preview) { return .auto }
            return lease == .manual ? .manualFace : .idle
        }
    }
}
