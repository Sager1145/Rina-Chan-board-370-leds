import SwiftUI
import RinaCore

@main
struct RinaBoardApp: App {
    @UIApplicationDelegateAdaptor(RinaOrientationDelegate.self) private var orientationDelegate
    @Environment(\.scenePhase) private var scenePhase
    /// The persisted "控制对象" selection `Settings`/`BoardControlCenterView`/
    /// etc. read; `ControlTargetWiring` feeds it to the group services.
    @State private var selectionStore: BoardSelectionStore
    // Each board retains its own connection; tabs control the selected session.
    // Draft models remain app-scoped so switching tabs preserves unsent work.
    @State private var router: AppRouter
    @State private var sessions: BoardSessionStore
    @State private var boardStore = RinaPerf.measure("ModelInit.boardStore") { BoardStore() }
    @State private var boardGroupStore: BoardGroupStore
    @State private var boardGroupCoordinator: BoardGroupPlayback
    /// Auto-connects every member of a targeted board group in the
    /// background (user requirement: "切换到多板组时自动连接多个板子"; root cause of
    /// "多板组同步功能没有生效" — output only reaches members that are
    /// connected). Driven by the "控制对象" `onChange` below.
    @State private var groupAutoConnector: GroupAutoConnector
    /// Synced auto face cycling on several boards (BOARD_GROUP_SPEC.md §3
    /// addendum, user requirement "自动轮播表情必须同步"): built in `init()`
    /// since it needs live references to `controlCenter`/`faceLibrary`,
    /// which are likewise built as `init()` locals below rather than via
    /// their own property-default expressions.
    @State private var groupAutoCycle: SyncedAutoCycle
    @State private var boardRuntimes: BoardRuntimeStore
    @State private var peerSettings: PeerSettingsDispatcher
    /// Changes the "控制对象" target for the pages' menu and the menu bar.
    @State private var targetSwitcher: ControlTargetSwitcher
    /// What the boards in scope are doing, for the pages that show them.
    @State private var pageScope: PageScope
    /// The app's one pending confirmation; `RootTabView` presents it.
    @State private var confirmations: ConfirmationPresenter
    @State private var bootLoader = RinaPerf.measure("ModelInit.bootLoader") { BootLoaderModel() }
    @State private var controlCenter: BoardControlCenterModel
    @State private var settingsWorkspace = SettingsWorkspace()
    /// Settings' own "config board" choice, separate from `sessions.active`.
    @State private var settingsBoardStore: SettingsBoardStore
    @State private var faceLibrary: FaceLibraryModel
    @State private var editor = RinaPerf.measure("ModelInit.editor") { ControlViewModel() }
    @State private var textModel: TextViewModel
    @State private var lipSyncModel = RinaPerf.measure("ModelInit.lipSyncModel") { LipSyncModel() }
    @State private var presetLiveModel = RinaPerf.measure("ModelInit.presetLiveModel") { PresetLiveModel() }
    @State private var videoModel = RinaPerf.measure("ModelInit.videoModel") { VideoPlayerModel() }
    /// The Apple Watch companion's phone end (`WatchLinkService`): built in
    /// `.task` below, once every model it mirrors exists as installed state,
    /// and kept for the app's lifetime.
    @State private var watchLink: WatchLinkService?

    init() {
        AppSettingsKey.registerDefaults()
        // The loader is the first thing on screen; get its texture and
        // images ready in the background before the first frame.
        BootLoaderOverlay.prewarm()

        // Board groups (BOARD_GROUP_SPEC.md §3): the coordinator needs the
        // same session store instance the app injects everywhere else.
        let sessions = RinaPerf.measure("ModelInit.sessions") { BoardSessionStore() }
        let boardStore = RinaPerf.measure("ModelInit.boardStore") { BoardStore() }
        _boardStore = State(initialValue: boardStore)
        let router = RinaPerf.measure("ModelInit.router") { AppRouter() }
        // Only when a board is known to reconnect to — a fresh install has
        // nothing for `autoReconnect` to wait on, so gating its preview would
        // just hold a blank board for the unused `timeout` for no reason.
        if !boardStore.boards.isEmpty {
            router.armLaunchPreviewGate()
        }
        _router = State(initialValue: router)
        let boardGroupStore = BoardGroupStore()
        let coordinator = BoardGroupPlayback(store: boardGroupStore, sessions: sessions)
        _sessions = State(initialValue: sessions)
        _settingsBoardStore = State(initialValue: SettingsBoardStore(sessions: sessions, boardStore: boardStore))
        _boardGroupStore = State(initialValue: boardGroupStore)
        _boardGroupCoordinator = State(initialValue: coordinator)
        let engagedConnector = GroupAutoConnector(
            sessions: sessions, groupStore: boardGroupStore, boardStore: boardStore
        )
        _groupAutoConnector = State(initialValue: engagedConnector)
        let controlCenter = RinaPerf.measure("ModelInit.controlCenter") { BoardControlCenterModel() }
        let faceLibrary = RinaPerf.measure("ModelInit.faceLibrary") { FaceLibraryModel() }
        _controlCenter = State(initialValue: controlCenter)
        _faceLibrary = State(initialValue: faceLibrary)
        let groupAutoCycle = SyncedAutoCycle(
            faceLibrary: faceLibrary,
            intervalProvider: { [controlCenter] in controlCenter.autoIntervalDraft }
        )
        _groupAutoCycle = State(initialValue: groupAutoCycle)
        let boardRuntimes = BoardRuntimeStore(
            sessions: sessions, groups: boardGroupStore, coordinator: coordinator,
            isInSyncedAuto: { [groupAutoCycle] in groupAutoCycle.isCycling($0) }
        )
        _boardRuntimes = State(initialValue: boardRuntimes)
        engagedConnector.engagedGroupIDs = { [boardRuntimes] in boardRuntimes.engagedGroups().map(\.id) }
        // A saved board whose address reports its UUID for the first time
        // re-keys the group members saved with its pre-UUID id.
        boardStore.onIdentityRekey = { [boardGroupStore] old, uuid in
            boardGroupStore.rekeyMembers(from: old, to: uuid)
        }
        // Before any service acts on the target: this is where the previous
        // version's target is read once and carried over.
        let selectionStore = BoardSelectionStore(
            groups: boardGroupStore, sessions: sessions, boards: boardStore,
            lastBoardID: boardStore.boards
                .max { ($0.lastSeen ?? .distantPast) < ($1.lastSeen ?? .distantPast) }?.physicalBoardID
        )
        _selectionStore = State(initialValue: selectionStore)
        _targetSwitcher = State(initialValue: ControlTargetSwitcher(
            boardStore: boardStore, sessions: sessions, groups: boardGroupStore, selection: selectionStore,
            engagedGroups: { [boardRuntimes] in boardRuntimes.engagedGroups() }
        ))
        // An output started from a page goes to the boards in scope.
        sessions.arbiter.scope = { [selectionStore] in selectionStore.outputMembers }
        // Numbers asked for in the control centre belong to the control target.
        coordinator.numbers.targetedGroupID = { [selectionStore] in selectionStore.targetedGroup?.id }
        let peerSettings = PeerSettingsDispatcher(
            groups: boardGroupStore, selection: selectionStore
        )
        controlCenter.peerSettings = peerSettings
        _peerSettings = State(initialValue: peerSettings)
        let pageScope = PageScope(selection: selectionStore, sessions: sessions, runtimes: boardRuntimes)
        _pageScope = State(initialValue: pageScope)
        let confirmations = ConfirmationPresenter(scope: pageScope)
        _confirmations = State(initialValue: confirmations)
        let textModel = RinaPerf.measure("ModelInit.textModel") { TextViewModel() }
        _textModel = State(initialValue: textModel)
        // A group scroll left running is taken over when its boards report
        // it, whatever page is showing; the speed control then shows its rate.
        sessions.arbiter.onBoardReported = { [coordinator] in coordinator.boardReported($0) }
        // Only the targeted group's rate belongs on the Text page's speed control.
        coordinator.onScrollAdopted = { [textModel, selectionStore] groupID, fps in
            if case .group(let id) = selectionStore.resolvedTarget, id == groupID { textModel.adoptGroupFps(fps) }
        }
        #if DEBUG
        Self.seedDemoGroupIfNeeded(store: boardGroupStore, selection: selectionStore)
        #if targetEnvironment(simulator)
        if SimulatorBoardGroupFixtures.requested {
            SimulatorBoardGroupFixtures.seed(in: boardGroupStore)
            let name = SimulatorBoardGroupFixtures.argument("testGroupName") ?? "Test · 3 boards"
            // `-testControlTarget single` leaves the first test board as
            // the one board in scope.
            if SimulatorBoardGroupFixtures.argument("testControlTarget") != "single",
               let group = boardGroupStore.groups.first(where: { $0.name == name }) {
                selectionStore.target = .group(group.id)
            }
        }
        #endif
        #endif
    }

    #if DEBUG
    /// Screenshot-tooling only: `-seedDemoGroup YES` creates a fixed
    /// three-board demo group (if one by this name doesn't already exist)
    /// and points the "控制对象" menu at it, so a fresh simulator can be
    /// screenshotted in multi-board mode without pairing real hardware.
    /// Compiled out of Release.
    private static func seedDemoGroupIfNeeded(store: BoardGroupStore, selection: BoardSelectionStore) {
        guard UserDefaults.standard.string(forKey: "seedDemoGroup") == "YES" else { return }
        let name = "演示组"
        if let existing = store.groups.first(where: { $0.name == name }) {
            selection.target = .group(existing.id)
            return
        }
        let group = store.create(name: name)
        let members: [(id: String, displayName: String)] = [
            ("DE000000-0000-0000-0000-00000000000A", "璃奈板 A"),
            ("DE000000-0000-0000-0000-00000000000B", "璃奈板 B"),
            ("DE000000-0000-0000-0000-00000000000C", "璃奈板 C"),
        ]
        for member in members {
            try? store.addMember(
                groupID: group.id,
                member: BoardGroup.Member(physicalBoardID: member.id, displayName: member.displayName)
            )
        }
        store.setMode(id: group.id, mode: .stitched)
        try? store.setGap(groupID: group.id, afterSlot: 0, columns: 2)
        try? store.setGap(groupID: group.id, afterSlot: 1, columns: 2)
        selection.target = .group(group.id)
    }
    #endif

    var body: some Scene {
        WindowGroup {
            RootTabView()
                #if DEBUG
                .environment(\.statusProbeExcluded, true)
                #endif
                #if targetEnvironment(macCatalyst)
                .modifier(MacWindowLayout())
                #endif
                .background { KeyboardDismissal().allowsHitTesting(false) }
                .environment(sessions)
                .environment(router)
                .environment(boardStore)
                .environment(boardGroupStore)
                .environment(boardGroupCoordinator)
                .environment(selectionStore)
                .environment(targetSwitcher)
                .environment(groupAutoConnector)
                .environment(groupAutoCycle)
                .environment(boardRuntimes)
                .environment(peerSettings)
                .environment(pageScope)
                .environment(confirmations)
                .environment(bootLoader)
                .environment(controlCenter)
                .environment(settingsWorkspace)
                .environment(settingsBoardStore)
                .modifier(DebugLogLinks(log: settingsWorkspace.log, sessions: sessions))
                .environment(faceLibrary)
                .environment(editor)
                .environment(textModel)
                .environment(lipSyncModel)
                .environment(presetLiveModel)
                .environment(videoModel)
                .onChange(of: scenePhase, initial: true) { _, newPhase in
                    // BOARD_GROUP_SPEC §3 / M1: re-anchoring only runs while
                    // the app is active; it must not exit a running group
                    // play just because the app went to the background.
                    boardGroupCoordinator.isAppActive = newPhase == .active
                    // "App backgrounded": the synced cycle holds on the face
                    // it shows and goes on from the clock on the next
                    // foreground. `.inactive` (e.g. the app switcher, a system sheet, or
                    // Control Center momentarily covering the app) must not
                    // suspend the cycle — only a real background transition
                    // does (L2).
                    if newPhase == .active, !MacHardwareTestLaunch.isActive {
                        groupAutoCycle.resumeForForeground()
                        // Re-kick the auto-connector on every foreground, not
                        // just launch — a member that dropped while
                        // backgrounded (no reconnect loop runs off-screen)
                        // needs a fresh attempt now that the app is back.
                        // Not explicit: a foreground must not clear a
                        // member's user-disconnect block or retry cap.
                        groupAutoConnector.setTarget(selectionStore.target, isExplicit: false)
                    } else if newPhase == .background {
                        groupAutoCycle.suspendForBackground()
                        // Nobody is there to answer; nothing is carried out.
                        confirmations.cancel()
                        // Nobody is looking at the numbers either.
                        boardGroupCoordinator.hideAllNumbers()
                    }
                }
                .modifier(ControlTargetWiring(
                    selection: selectionStore, sessions: sessions, groups: boardGroupStore,
                    autoConnector: groupAutoConnector, editor: editor,
                    autoConnectsGroups: !MacHardwareTestLaunch.isActive
                ))
                .task {
                    // Wired once; both models are app-scoped for the app's
                    // lifetime, so there's no teardown to mirror.
                    if watchLink == nil {
                        let service = WatchLinkService(deps: .init(
                            sessions: sessions, controlCenter: controlCenter, lipSync: lipSyncModel,
                            text: textModel, groupStore: boardGroupStore,
                            groupAutoCycle: groupAutoCycle, groupCoordinator: boardGroupCoordinator,
                            controlTarget: { [selectionStore] in selectionStore.resolvedTarget },
                            engagedGroups: { [boardRuntimes] in boardRuntimes.engagedGroups() }
                        ))
                        service.activate()
                        watchLink = service
                    }
                    #if DEBUG && targetEnvironment(simulator)
                    await SimulatorBoardGroupFixtures.prepare(store: boardGroupStore, sessions: sessions,
                        coordinator: boardGroupCoordinator, textModel: textModel,
                        boardStore: boardStore)
                    // An explicit -initialTab (screenshot audits) keeps its tab.
                    if SimulatorBoardGroupFixtures.requested,
                       SimulatorBoardGroupFixtures.argument("initialTab") == nil {
                        router.selectedTab = .text
                    }
                    #endif
                }
        }
        .commands {
            // ⌘, is where a Mac app keeps its settings; here they are a tab.
            // It answers a hardware keyboard on iPad too.
            CommandGroup(replacing: .appSettings) {
                Button("设置…") { router.selectedTab = .settings }
                    .keyboardShortcut(",", modifiers: .command)
            }
            #if targetEnvironment(macCatalyst)
            BoardMenuCommands(switcher: targetSwitcher)
            #endif
        }
    }
}

/// Test hosts own their links; saved app targets must not reconnect during
/// unit tests or behind hardware cleanup. Release apps use normal behavior.
enum MacHardwareTestLaunch {
    static var isActive: Bool {
        #if DEBUG && targetEnvironment(macCatalyst)
        ProcessInfo.processInfo.environment["RINA_MAC_HARDWARE_TESTS"] == "1"
            || ProcessInfo.processInfo.environment["RINA_MAC_TEST_HOST"] == "1"
        #else
        false
        #endif
    }
}
