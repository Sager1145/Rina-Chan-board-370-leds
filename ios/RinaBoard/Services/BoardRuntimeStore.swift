import Foundation
import RinaCore

/// What one physical board's output is doing right now.
struct BoardRuntime: Equatable, Sendable {
    let physicalBoardID: String
    var mode: OutputArbitration.BoardMode
    /// How many boards the stitch this board plays in has ("拼接 2/3").
    var stitchSize: Int?
    /// The auto interval the board reports ("自动 12 秒").
    var autoIntervalSeconds: Int?
}

/// One `BoardRuntime` per physical board, keyed by `physicalBoardID`.
///
/// Nothing is stored: each read derives the mode from the board's output
/// lease and its reported status, so a row can never show a mode that has
/// drifted from them. Read-only; no caller acts on the answer yet.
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
    private let coordinator: BoardGroupCoordinator
    /// Whether the device-clock face cycle of the controlled group runs. Its
    /// boards stay in firmware manual mode, so their status cannot tell.
    private let isSyncedAutoRunning: () -> Bool

    init(sessions: BoardSessionStore, groups: BoardGroupStore, coordinator: BoardGroupCoordinator,
         isSyncedAutoRunning: @escaping () -> Bool) {
        self.sessions = sessions
        self.groups = groups
        self.coordinator = coordinator
        self.isSyncedAutoRunning = isSyncedAutoRunning
    }

    func runtime(for physicalBoardID: String) -> BoardRuntime {
        let connection = sessions.session(matchingGroupMember: physicalBoardID)?.connection
        let lease = connection?.output.source
        let playback = lease == .group ? groupPlayback(of: physicalBoardID) : nil
        let mode = Self.mode(
            isConnected: connection?.connectionState == .connected,
            lease: lease,
            status: connection?.status,
            preview: connection?.preview,
            groupPlayback: playback,
            syncedAutoRunning: isSyncedAutoRunning())
        var runtime = BoardRuntime(physicalBoardID: physicalBoardID, mode: mode)
        if case .stitched = mode { runtime.stitchSize = playback?.memberCount }
        if mode == .auto, let ms = connection?.status?.renderer?.autoIntervalMs, ms > 0 {
            runtime.autoIntervalSeconds = Int((Double(ms) / 1000).rounded())
        }
        return runtime
    }

    /// The group scroll being prepared wins over the one still playing: a
    /// board claimed for the new one has already left the old one.
    private func groupPlayback(of physicalBoardID: String) -> GroupPlayback? {
        let starting = coordinator.isStarting ? coordinator.startingGroupID : nil
        for groupID in [starting, coordinator.activeGroupID] {
            guard let groupID, let group = groups.groups.first(where: { $0.id == groupID }),
                  let slot = group.members.firstIndex(where: { $0.physicalBoardID == physicalBoardID })
            else { continue }
            let phase: OutputArbitration.StitchPhase
            if groupID == starting {
                phase = .preparing
            } else if coordinator.isPaused {
                phase = .paused
            } else if coordinator.isPlaying {
                phase = .playing
            } else {
                continue
            }
            return GroupPlayback(slot: slot, memberCount: group.members.count,
                                 isStitched: group.mode == .stitched, phase: phase)
        }
        return nil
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
        case .automatic, .groupControl:
            if syncedAutoRunning { return .auto }
        case .manual, .text, .group, nil:
            break
        }

        switch BoardResumeMode.resolve(status: status, preview: preview) {
        case .text:
            // Group timing nobody here holds a lease for was started elsewhere.
            let groupTimed = status.renderer?.groupTimed ?? preview?.groupTimed
            return groupTimed == true ? .observedTimeline : .textScroll
        case .lipSync: return .lipSync
        case .performance: return .performance
        case .video: return .video
        case .control, nil:
            if BoardResumeMode.isAuto(status: status, preview: preview) { return .auto }
            // A board fed by the group's control mirror holds a frame the
            // app sent it, like the board that frame was sent through.
            return lease == .manual || lease == .groupControl ? .manualFace : .idle
        }
    }
}
