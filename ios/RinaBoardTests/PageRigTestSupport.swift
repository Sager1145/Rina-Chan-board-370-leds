import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// The services and page models of one app launch over fake boards, wired
/// the way `RinaBoardApp` wires them, so a test can look at boards from the
/// real pages and see exactly what each board was sent.
@MainActor
final class PageRig {
    let defaults: UserDefaults
    let boards: PeerOutputRig
    let knownBoards: BoardStore
    let cycle: SyncedAutoCycle
    let runtimes: BoardRuntimeStore
    let scope: PageScope
    let confirmations: ConfirmationPresenter
    let router = AppRouter()
    let controlCenter = BoardControlCenterModel()
    let faceLibrary = FaceLibraryModel()
    /// Drafts of a rig live in their own folder: the shared one is the real
    /// app's (the Mac test host has the app's bundle id).
    let draftDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("PageRig-\(UUID().uuidString)", isDirectory: true)
    var draftStorage: DraftStorage { DraftStorage(directory: draftDirectory) }
    /// Replaced by a test that relaunches the app over the same drafts.
    var editor: ControlViewModel
    let text = TextViewModel()
    let lipSync: LipSyncModel
    let performance = PresetLiveModel()
    let video = VideoPlayerModel()
    let connector: GroupAutoConnector
    let targetSwitcher: ControlTargetSwitcher
    let bootLoader = BootLoaderModel()
    let peerSettings: PeerSettingsDispatcher
    /// The app's own connection-lifecycle sync, which `RootTabView` runs for
    /// whichever board the pages look at.
    let sync = BoardSyncCoordinator()
    private var window: UIWindow?
    /// Mounted pages carry the app's own `BoardSyncWiring`, which reacts to
    /// the scope changing by itself.
    private var isMounted: Bool { window != nil }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        editor = ControlViewModel(draftStorage: DraftStorage(directory: draftDirectory))
        boards = PeerOutputRig(defaults: defaults)
        knownBoards = BoardStore(defaults: defaults)
        cycle = SyncedAutoCycle(faceLibrary: faceLibrary, intervalProvider: { 60 })
        runtimes = BoardRuntimeStore(
            sessions: boards.sessions, groups: boards.groups, coordinator: boards.coordinator,
            isInSyncedAuto: { [cycle] in cycle.isCycling($0) }
        )
        scope = PageScope(selection: boards.selection, sessions: boards.sessions, runtimes: runtimes)
        confirmations = ConfirmationPresenter(scope: scope)
        lipSync = LipSyncModel(defaults: defaults, capture: RigSilentCapture(), permissionRequest: { .granted })
        // Never dials: the boards here are connected by the test.
        connector = GroupAutoConnector(sessions: boards.sessions, groupStore: boards.groups,
                                       boardStore: knownBoards) { _, _ in }
        peerSettings = PeerSettingsDispatcher(groups: boards.groups, selection: boards.selection, defaults: defaults)
        targetSwitcher = ControlTargetSwitcher(boardStore: knownBoards, sessions: boards.sessions,
                                               groups: boards.groups, selection: boards.selection)
    }

    /// The board the pages show.
    var current: BoardConnection { boards.sessions.active.connection }

    /// Makes board `id` the one the pages show, as picking it in the
    /// "控制对象" menu does.
    func look(at id: String) {
        boards.sessions.select(boards.session(id))
        scope.refresh()
    }

    /// What the app does when the pages move to board `id`: the scope
    /// changes, and the app's `BoardSyncWiring` hands the viewed board's
    /// status to the pages and runs the connection sync for that board's
    /// link. With the pages mounted that wiring is the one in the view tree,
    /// so this looks and lets it run; without them the same steps are run
    /// directly. `look(at:)` alone changes the scope and nothing else.
    func lookAndSync(at id: String) async {
        look(at: id)
        let connection = current
        if isMounted {
            await settle()
        } else {
            BoardSyncWiring.statusChanged(connection.status, connection: connection,
                                          controlCenter: controlCenter, textModel: text)
            await synchronize(connection)
        }
    }

    /// Runs the connection sync for `connection`, as `BoardSyncWiring`'s task does.
    func synchronize(_ connection: BoardConnection) async {
        await sync.synchronize(connection: connection, deps: dependencies,
                               draftsRestored: true, showControlCenter: .constant(false))
    }

    private var dependencies: BoardSyncCoordinator.Dependencies {
        BoardSyncCoordinator.Dependencies(
            router: router, boardStore: knownBoards, editor: editor, textModel: text,
            lipSyncModel: lipSync, controlCenter: controlCenter, faceLibrary: faceLibrary,
            performance: performance, video: video, scenePhase: { .active })
    }

    /// Scrolls the text page's draft on board `id`, and has the board
    /// report the scroll as the firmware does once one starts.
    func scrollText(on id: String) async throws {
        await text.send(connection: boards.connection(id))
        boards.transport(id).rendererFields = ["firmwareScrollActive": true]
        _ = try await boards.connection(id).getStatus()
        scope.refresh()
    }

    /// Everything board `id` was sent on its current link that could change
    /// what it shows or what it is doing: frames, uploads, and every command
    /// that is not a read.
    func writes(_ id: String) -> [String] {
        let wire = boards.transport(id)
        let commands = wire.receivedCmdNames.filter { !$0.hasPrefix("get_") && $0 != "clock_sample" }
        return commands
            + Array(repeating: "SET_FRAME", count: wire.receivedFrameBytes.count)
            + Array(repeating: "BLOB_BEGIN", count: wire.blobBeginCount)
    }

    /// The lease each board holds, to tell that none was taken or given up.
    func leases(_ ids: [String]) -> [UUID?] {
        ids.map { boards.connection($0).output.session }
    }

    /// Puts `view` on screen with everything the app's pages read from the
    /// environment, wrapped in the app's own scope wiring.
    func mount(_ view: some View) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let root = view
            .modifier(ControlTargetWiring(selection: boards.selection, sessions: boards.sessions,
                                          groups: boards.groups, autoConnector: connector,
                                          editor: editor, autoConnectsGroups: true))
            .modifier(BoardSyncWiring(coordinator: sync, draftsRestored: true, resumeGeneration: 0,
                                      isBackgrounded: false, scenePhase: { .active },
                                      showControlCenter: .constant(false)))
            .environment(boards.sessions)
            .environment(router)
            .environment(knownBoards)
            .environment(boards.groups)
            .environment(boards.coordinator)
            .environment(boards.selection)
            .environment(targetSwitcher)
            .environment(connector)
            .environment(cycle)
            .environment(runtimes)
            .environment(peerSettings)
            .environment(scope)
            .environment(confirmations)
            .environment(bootLoader)
            .environment(controlCenter)
            .environment(SettingsWorkspace())
            .environment(faceLibrary)
            .environment(editor)
            .environment(text)
            .environment(lipSync)
            .environment(performance)
            .environment(video)
        window.rootViewController = UIHostingController(rootView: ActiveBoardEnvironment(sessions: boards.sessions, content: root))
        window.isHidden = false
        window.rootViewController?.view.layoutIfNeeded()
        self.window = window
    }

    /// The view controller `mount` put on screen, which presents sheets and alerts.
    var hostController: UIViewController? { window?.rootViewController }

    func unmount() {
        try? FileManager.default.removeItem(at: draftDirectory)
        window?.isHidden = true
        window = nil
        lipSync.stop()
        performance.stop()
        video.stop()
        for session in boards.sessions.sessions { session.connection.disconnect() }
    }

    /// Lets appear handlers, `.task`s and change handlers run. This is a
    /// settle window before asserting that nothing happened, so it cannot be
    /// a wait on a condition.
    func settle() async {
        try? await Task.sleep(for: .milliseconds(300))
    }
}

/// Hands the pages the board the pages look at now, as `RinaBoardApp` does:
/// the environment follows `sessions.active` instead of freezing the board
/// that was current when the view was mounted.
private struct ActiveBoardEnvironment<Content: View>: View {
    let sessions: BoardSessionStore
    let content: Content

    /// Measurement aid (TargetSwitchCostTests): RINA_FREEZE_CONNECTION_ENV
    /// keeps the first board in the environment while the stores move on,
    /// to tell what swapping the environment object costs by itself.
    @State private var frozen: BoardConnection?

    var body: some View {
        let freezes = ProcessInfo.processInfo.environment["RINA_FREEZE_CONNECTION_ENV"] != nil
        content.environment(freezes ? (frozen ?? sessions.active.connection) : sessions.active.connection)
            .onAppear { if freezes, frozen == nil { frozen = sessions.active.connection } }
    }
}

/// A microphone that hears nothing, so starting lip sync opens no audio.
private final class RigSilentCapture: LipSyncCapturing {
    private(set) var isRunning = false
    var currentSampleRate: Double { 16_000 }
    @MainActor func start() async throws { isRunning = true }
    func stop() { isRunning = false }
    func latestWindow(count: Int) -> (samples: [Float], sampleRate: Double) {
        (Array(repeating: 0, count: count), currentSampleRate)
    }
}
