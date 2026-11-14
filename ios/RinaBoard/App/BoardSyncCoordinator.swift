import SwiftUI
import RinaCore

/// Runs the connection-lifecycle synchronization that used to live directly
/// in `RootTabView`'s `.task(id:)` closure (§40: after a (re)connection,
/// re-read the board's authoritative state and reconcile drafts — never the
/// other way round). Extracted so host-level tests can drive board-session
/// switches without going through SwiftUI's view body.
///
/// It follows the link it is given, by that link's generation. Which board
/// the pages look at is not its business: when they move to another board
/// its caller cancels the run and starts one for that board's link, and
/// nothing here stops, restores or sends because of the move.
///
/// Also fixes: a resume-only re-run (foreground return bumping
/// `resumeGeneration` with the same connection generation and the same
/// link) must still perform its resync reads, but must not run the
/// destructive "connection changed" clearing that a real generation/session
/// change requires — otherwise returning from background can cancel an
/// in-flight text upload (`TextViewModel.releaseOutput()`, which
/// `connectionChanged()` calls, cancels `uploadTask`).
@MainActor
final class BoardSyncCoordinator {
    private struct HandledKey: Equatable {
        let link: ObjectIdentifier
        let generation: UUID
        let connected: Bool
    }
    private var lastHandledKey: HandledKey?
    /// Links this sync saw drop and come back, whose interrupted activity
    /// has not been restored yet. A run may be cut short by the app being in
    /// the background; the restore then waits for the foreground run.
    private var reconnectedLinks: Set<ObjectIdentifier> = []
    /// True once any board has answered a control connection this app run —
    /// gates the one-time "connected" greeting vs. the "connected again"
    /// reconnect greeting (design guide secondary-copy pass, 2026-09-17).
    private var hasConnectedSuccessfullyThisRun = false

    /// The environment objects `RootTabView`'s `.task(id:)` closure used to
    /// capture directly. Grouped so call sites (and tests) pass them once.
    struct Dependencies {
        let router: AppRouter
        let boardStore: BoardStore
        let editor: ControlViewModel
        let textModel: TextViewModel
        let lipSyncModel: LipSyncModel
        let controlCenter: BoardControlCenterModel
        let faceLibrary: FaceLibraryModel
        let performance: PresetLiveModel
        let video: VideoPlayerModel
        /// Reads `RootTabView`'s current `scenePhase` at the moment it is
        /// called, not a value captured when `synchronize` started. BLE round
        /// trips can suspend long enough for the app to background in
        /// between, and every site that gates a playback/mic start on the
        /// phase needs that answer, not a stale one from before the awaits.
        let scenePhase: @MainActor () -> ScenePhase
    }

    /// Mirrors the previous `.task(id:)` closure body exactly, except for the
    /// resume-only `textModel.connectionChanged()` guard described above.
    func synchronize(
        connection: BoardConnection,
        deps: Dependencies,
        draftsRestored: Bool,
        showControlCenter: Binding<Bool>
    ) async {
        deps.faceLibrary.synchronizeBoardGeneration(connection.connectionGeneration)

        let previousKey = lastHandledKey
        let key = HandledKey(link: ObjectIdentifier(connection), generation: connection.connectionGeneration,
                             connected: connection.connectionState == .connected)
        let isResumeOnly = previousKey == key
        lastHandledKey = key
        // A genuine reconnect: the same link was connected before, dropped
        // (its `connected` flag went false, which only happens on a real
        // disconnect/reconnecting transition — see `HandledKey`), and is
        // connected again. The very first successful connection this run is
        // reported separately below, once the board actually answers.
        let isGenuineReconnect = key.connected && !isResumeOnly && hasConnectedSuccessfullyThisRun
            && previousKey?.link == key.link && previousKey?.connected == false
        let isFirstConnectionThisRun = key.connected && !isResumeOnly && !hasConnectedSuccessfullyThisRun
        // The same link on a new connection generation also counts: a quick
        // reconnect may never be seen as disconnected between two runs.
        if key.connected, !isResumeOnly, previousKey?.link == key.link,
           previousKey?.connected == false || previousKey?.generation != key.generation {
            reconnectedLinks.insert(key.link)
        }
        // A reconnect belongs to the run that follows it. When the pages move
        // to another link, a run that was cut short leaves nothing behind:
        // looking back at that board later is a look, not a reconnect.
        if previousKey?.link != key.link {
            reconnectedLinks = reconnectedLinks.filter { $0 == key.link }
        }

        deps.controlCenter.connectionChanged()
        // A pure resume (same generation, same link) must not
        // cancel an in-flight text upload; a real generation/session change
        // still clears it exactly as before.
        if !isResumeOnly {
            deps.textModel.connectionChanged()
        }
        deps.editor.connectionChanged(generation: connection.connectionGeneration)
        // Nothing is stopped here: an output ends when its own boards leave
        // it, not because the pages now show another board or link.
        if draftsRestored, connection.connectionState == .connected {
            await resynchronizeWithBoard(connection: connection, deps: deps,
                                         showControlCenter: showControlCenter,
                                         isFirstConnectionThisRun: isFirstConnectionThisRun,
                                         isGenuineReconnect: isGenuineReconnect)
        }
    }

    /// §40: after a (re)connection, re-read the board's authoritative state
    /// and reconcile drafts — never the other way round.
    private func resynchronizeWithBoard(
        connection: BoardConnection,
        deps: Dependencies,
        showControlCenter: Binding<Bool>,
        isFirstConnectionThisRun: Bool = false,
        isGenuineReconnect: Bool = false
    ) async {
        // This is the connected resync path — the only place the launch
        // preview gate is released. `defer` so every early return below
        // (a stale generation, cancellation, a failed `getStatus`) still
        // opens it, not just the happy path all the way to `faceLibrary.reload`.
        // The `synchronize` caller above never reaches here while still
        // disconnected, so a board that never connects keeps the gate closed
        // until `AppRouter`'s own timeout, not this.
        defer { deps.router.releaseLaunchPreviewGate() }
        let generation = connection.connectionGeneration
        let session = connection.output.session
        let initialTab = deps.router.selectedTab
        // A run only restores when it began in the foreground. After that,
        // only `.background` stops it: `.inactive` (a banner, the app
        // switcher, a permission alert) must let it finish, because nothing
        // re-triggers a sync when the phase returns to `.active` from there.
        let startedActive = deps.scenePhase() == .active
        guard connection.connectionState == .connected, !Task.isCancelled else { return }
        // Always re-read. Status events are held for at least 200 ms and
        // preview for 100/250 ms, and preview is sent only when it changes,
        // so a change between the handshake read and this sync may not have
        // arrived as an event yet. Resume mode must not decide from that gap.
        guard let status = try? await connection.getStatus() else { return }
        let preview = try? await connection.getPreviewSync()
        // `deps.scenePhase()` is read live here. A status or preview round
        // trip above can outlast foregrounding. This is the last check before
        // playback or mic restores.
        guard !Task.isCancelled, generation == connection.connectionGeneration,
              session == connection.output.session,
              initialTab == deps.router.selectedTab,
              startedActive, deps.scenePhase() != .background else { return }
        // The board has answered on this link — the proof the greeting
        // lines require, not merely the transport reporting `.connected`.
        if isFirstConnectionThisRun {
            hasConnectedSuccessfullyThisRun = true
            deps.controlCenter.showConnectionGreeting(
                NSLocalizedString("已连接到璃奈板", comment: "secondary caption shown once after the first successful board connection this app run")
            )
        } else if isGenuineReconnect {
            deps.controlCenter.showConnectionGreeting(
                NSLocalizedString("已重新连接", comment: "secondary caption shown after reconnecting to the board following a genuine drop")
            )
        }
        deps.controlCenter.sync(from: status)

        if let mode = BoardResumeMode.resolve(status: status, preview: preview) {
            let stream = BoardResumeMode.streamState(status: status, preview: preview)
            let streamID = stream.id.flatMap { $0.isEmpty ? nil : $0 }
            // What this board reports neither stops nor restores a
            // performance or a video that other boards are playing, whether
            // or not this board is one of them. Asked again at each use: the
            // awaits below can outlast a start or a stop.
            let reconcilesPerformance = { !deps.performance.playsElsewhere(than: connection) }
            let reconcilesVideo = { !deps.video.playsElsewhere(than: connection) }
            if mode != .performance, reconcilesPerformance() { deps.performance.pause() }
            if mode != .video, reconcilesVideo() { deps.video.pause() }
            // Only the first connection after a cold start moves to the tab
            // owning the board's mode: the person has no page in mind yet.
            // Looking at another board later, or a reconnect, keeps the tab
            // they chose; that page shows what the board is doing instead.
            // Connections made from Settings also stay there.
            #if DEBUG && targetEnvironment(simulator)
            // A screenshot audit that names its tab keeps it.
            let keepsLaunchTab = SimulatorBoardGroupFixtures.argument("initialTab") != nil
            #else
            let keepsLaunchTab = false
            #endif
            let movesToBoardMode = isFirstConnectionThisRun && initialTab != .settings && !keepsLaunchTab
            if movesToBoardMode { deps.router.showBoardMode(mode) }
            // Neither of these is user-initiated, and written back to back
            // they land in one SwiftUI update: the sheet's collapse and a tab
            // change then play over each other. Crossing a frame first lets
            // the tab change commit while it is still hidden behind the
            // sheet, so the collapse runs alone and reveals the destination
            // already in place. A bare `Task.yield()` can resume inside the
            // same run-loop turn, so this is a timer hop (see RootTabView's
            // boot sequence). Only when there is actually a sheet to collapse.
            if movesToBoardMode, showControlCenter.wrappedValue {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled, generation == connection.connectionGeneration,
                      deps.scenePhase() != .background else { return }
                showControlCenter.wrappedValue = false
            }
            if mode == .control {
                deps.editor.boardModeSynchronized(generation: generation)
                // `currentFrame` is the handshake sample and is not updated
                // by later status events, so it can be stale. Always read.
                await deps.editor.refreshBoardDisplay(connection: connection)
            }
            if mode != .text, BoardResumeMode.isPlaybackPaused(status: status, preview: preview) {
                if reconcilesPerformance() { deps.performance.pause() }
                if reconcilesVideo() { deps.video.pause() }
                await deps.faceLibrary.reload(connection: connection)
                return
            }
            // The microphone and playback come back only for what this app
            // itself was playing on the board when its link dropped. A board
            // found in a mode (after a cold start, when looked at for the
            // first time, driven by another device) is shown, never joined:
            // that takes the person's explicit start.
            // Only a reconnect of the link this sync was following restores
            // it. A board that came back while the pages looked elsewhere
            // has its record consumed: looking at it later is not a reconnect.
            let reconnected = reconnectedLinks.remove(ObjectIdentifier(connection)) != nil
            let interruption = connection.arbiter.takeInterrupted(on: connection)
            let interrupted = reconnected ? interruption?.source : nil
            // It restarts on the boards it was playing on, not on whatever
            // the scope has become while the link was down.
            await BoardOutputContext.$memberLimit.withValue(reconnected ? interruption?.members : nil) {
                switch mode {
                case .control:
                    break
                case .text:
                    // Reads the scroll the board runs so the page's transport
                    // shows it; nothing is uploaded or started.
                    await deps.textModel.restoreOnConnect(connection: connection, interrupted: interrupted == .text)
                case .lipSync:
                    guard interrupted == .lipSync else { break }
                    guard let streamID else {
                        deps.lipSyncModel.errorMessage = String(localized: "面板未提供原同步记录，无法自动恢复嘴形同步。")
                        break
                    }
                    await deps.lipSyncModel.start(connection: connection, resumingStreamID: streamID) { [weak self] in
                        guard let self, deps.router.selectedTab == .lipSync else { return false }
                        return await self.boardStillMatches(mode, streamID: streamID, generation: generation,
                                                            session: session, connection: connection, deps: deps)
                    }
                case .performance:
                    guard interrupted == .performance, reconcilesPerformance() else { break }
                    guard let streamID else {
                        deps.performance.pause()
                        deps.performance.errorMessage = String(localized: "面板未提供原播放记录，无法自动恢复演出。")
                        break
                    }
                    await deps.performance.restorePlaybackFromBoard(connection: connection,
                                                                     streamID: streamID, positionMs: stream.positionMs) { [weak self] in
                        guard let self, deps.router.selectedTab == .presetLive
                            && UserDefaults.standard.string(forKey: PerformanceTabMode.storageKey)
                                == PerformanceTabMode.performance.rawValue else { return false }
                        return await self.boardStillMatches(mode, streamID: streamID, generation: generation,
                                                            session: session, connection: connection, deps: deps)
                    }
                case .video:
                    guard interrupted == .video, reconcilesVideo() else { break }
                    guard let streamID else {
                        deps.video.pause()
                        deps.video.errorMessage = String(localized: "面板未提供原播放记录，无法自动恢复视频。")
                        break
                    }
                    await deps.video.restorePlaybackFromBoard(connection: connection,
                                                               streamID: streamID, positionMs: stream.positionMs) { [weak self] in
                        guard let self, deps.router.selectedTab == .presetLive
                            && UserDefaults.standard.string(forKey: PerformanceTabMode.storageKey)
                                == PerformanceTabMode.video.rawValue else { return false }
                        return await self.boardStillMatches(mode, streamID: streamID, generation: generation,
                                                            session: session, connection: connection, deps: deps)
                    }
                }
            }
        }
        guard !Task.isCancelled, generation == connection.connectionGeneration else { return }

        await deps.faceLibrary.reload(connection: connection)
    }

    /// Media loading and microphone permission can suspend long enough for
    /// another client or a GPIO button to take over. Recheck before sending.
    private func boardStillMatches(
        _ mode: BoardResumeMode, streamID: String?, generation: UUID, session: UUID?,
        connection: BoardConnection, deps: Dependencies
    ) async -> Bool {
        guard !Task.isCancelled, deps.scenePhase() != .background,
              generation == connection.connectionGeneration,
              session == connection.output.session else { return false }
        guard let status = try? await connection.getStatus() else { return false }
        let preview = try? await connection.getPreviewSync()
        guard !Task.isCancelled, deps.scenePhase() != .background,
              generation == connection.connectionGeneration,
              session == connection.output.session,
              BoardResumeMode.resolve(status: status, preview: preview) == mode,
              !BoardResumeMode.isPlaybackPaused(status: status, preview: preview) else { return false }
        let currentID = BoardResumeMode.streamState(status: status, preview: preview).id
            .flatMap { $0.isEmpty ? nil : $0 }
        return currentID == streamID
    }
}
