import SwiftUI
import RinaCore

/// What the app does when the board the pages look at reports, or its link
/// changes: hands the board's status to the Control Center and the text
/// page, and runs the connection sync for that board's link. A modifier of
/// its own, rather than part of `RootTabView`, so a test mounts exactly what
/// the app mounts.
///
/// Everything here shows a board's state. None of it starts, stops or changes
/// a board's output because the pages now look at another board: that is the
/// sync coordinator's rule, and the tests of "viewing is not claiming" hold it
/// to that through this wiring.
struct BoardSyncWiring: ViewModifier {
    @Environment(BoardSessionStore.self) private var sessions
    private var connection: BoardConnection { sessions.active.connection }
    @Environment(AppRouter.self) private var router
    @Environment(BoardStore.self) private var boardStore
    @Environment(ControlViewModel.self) private var editor
    @Environment(TextViewModel.self) private var textModel
    @Environment(LipSyncModel.self) private var lipSyncModel
    @Environment(BoardControlCenterModel.self) private var controlCenter
    @Environment(PeerSettingsDispatcher.self) private var peerSettings
    @Environment(FaceLibraryModel.self) private var faceLibrary
    @Environment(PresetLiveModel.self) private var performance
    @Environment(VideoPlayerModel.self) private var video

    let coordinator: BoardSyncCoordinator
    let draftsRestored: Bool
    let resumeGeneration: Int
    /// True only for `.background`.
    let isBackgrounded: Bool
    /// The scene phase as it is now, read at every await of one sync run.
    let scenePhase: @MainActor () -> ScenePhase
    let showControlCenter: Binding<Bool>

    /// The viewed board's report reaches the Control Center and the text page.
    @MainActor
    static func statusChanged(_ status: DeviceStatus?, connection: BoardConnection,
                              controlCenter: BoardControlCenterModel, textModel: TextViewModel) {
        controlCenter.sync(from: status)
        // Here, not on the text page: a scroll the board runs is
        // bound whether or not that page has ever appeared.
        textModel.observe(status: status, connection: connection)
    }

    func body(content: Content) -> some View {
#if DEBUG // VBC
        let _ = ViewBodyCounter.hit(Self.self) // VBC
#endif // VBC
        content
            .onChange(of: connection.status) { _, status in
                Self.statusChanged(status, connection: connection, controlCenter: controlCenter, textModel: textModel)
            }
            // The other selected boards' reports move the shared
            // settings too, not only the current board's.
            .onChange(of: peerSettings.sharedValues) { _, _ in
                controlCenter.sync(from: connection.status)
            }
            .task(id: BoardSynchronizationID(generation: connection.connectionGeneration,
                                              connected: connection.connectionState == .connected,
                                              draftsRestored: draftsRestored,
                                              resumeGeneration: resumeGeneration,
                                              isBackgrounded: isBackgrounded)) {
                await coordinator.synchronize(
                    connection: connection,
                    deps: BoardSyncCoordinator.Dependencies(
                        router: router, boardStore: boardStore,
                        editor: editor, textModel: textModel, lipSyncModel: lipSyncModel,
                        controlCenter: controlCenter, faceLibrary: faceLibrary,
                        performance: performance, video: video,
                        scenePhase: scenePhase
                    ),
                    draftsRestored: draftsRestored,
                    showControlCenter: showControlCenter
                )
            }
    }
}

private struct BoardSynchronizationID: Hashable {
    let generation: UUID
    let connected: Bool
    let draftsRestored: Bool
    let resumeGeneration: Int
    /// True only for `.background` — entering it changes this id, which
    /// cancels any in-flight synchronize task via `.task(id:)` instead of
    /// leaving it to run to a restore/start that the background handler
    /// (`RootTabView`'s `onChange(of: scenePhase)`) already paused around.
    let isBackgrounded: Bool
}
