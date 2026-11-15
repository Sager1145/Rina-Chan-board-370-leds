import SwiftUI
import RinaCore

/// The primary destinations (design guide §4.1, §66).
enum AppTab: String, CaseIterable {
    case control, text, lipSync, presetLive, settings

    /// Accepts the older `-initialTab` values used by automated simulator
    /// runs, mapping the retired tabs onto their new homes.
    init(launchArgument raw: String) {
        switch raw {
        case "control", "faces": self = .control
        case "text": self = .text
        // `liveVideo` was the single placeholder tab both live features grew
        // out of; it opens the one that needs no material to show something.
        case "lipSync", "lipsync": self = .lipSync
        case "presetLive", "liveVideo": self = .presetLive
        case "video":
            // 视频 is a page inside the 演出 tab; open the tab on that page.
            UserDefaults.standard.set(PerformanceTabMode.video.rawValue, forKey: PerformanceTabMode.storageKey)
            self = .presetLive
        case "settings", "debug", "connect", "add-board": self = .settings
        default: self = .control
        }
    }

    /// The tab to open on launch: an explicit `-initialTab` launch argument
    /// (used by automated simulator runs) wins, then the remembered tab when
    /// "restore last tab" is on, then Control.
    static func initialSelection() -> AppTab {
        let defaults = UserDefaults.standard
        if let argument = defaults.string(forKey: "initialTab") {
            return AppTab(launchArgument: argument)
        }
        if defaults.bool(forKey: AppSettingsKey.restoreLastTab),
           let raw = defaults.string(forKey: AppSettingsKey.lastSelectedTab),
           let tab = AppTab(rawValue: raw) {
            return tab
        }
        return .control
    }
}

/// Root navigation: a native `TabView` with the five primary destinations,
/// plus the global Control Center.
///
/// The Control Center never replaces the selected tab. On iOS 26 it is a
/// draggable menu card above the native tab bar. On iOS 17–25 it lives at
/// the top of Settings. The two-column iPad layout has neither: every
/// page carries the panel under its own board preview — see
/// `ControlCenterPlacement`.
struct RootTabView: View {
    @Environment(BoardSessionStore.self) private var sessions
    @Environment(AppRouter.self) private var router
    @Environment(PresetLiveModel.self) private var performance
    @Environment(VideoPlayerModel.self) private var video
    @Environment(\.scenePhase) private var scenePhase
    @Environment(BoardConnection.self) private var connection
    @Environment(BoardStore.self) private var boardStore
    @Environment(BootLoaderModel.self) private var bootLoader
    @Environment(ControlViewModel.self) private var editor
    @Environment(TextViewModel.self) private var textModel
    @Environment(LipSyncModel.self) private var lipSyncModel
    @Environment(BoardControlCenterModel.self) private var controlCenter
    @Environment(FaceLibraryModel.self) private var faceLibrary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage(AppSettingsKey.keepScreenAwake) private var keepScreenAwake = false
    @AppStorage(AppSettingsKey.restoreLastTab) private var restoreLastTab = false

    @State private var didAutoReconnect = false
    @State private var reconnectModel = ConnectionViewModel(startBonjourBrowsing: false)
    private var selectedTab: AppTab { router.selectedTab }
    /// `-openControlCenter YES` presents the Control Center at launch, the
    /// same automated-simulator-run affordance as `-initialTab`.
    @State private var showControlCenter = UserDefaults.standard.bool(forKey: "openControlCenter")
    @State private var controlCenterCardStop: ControlCenterCardStop = UserDefaults.standard.bool(forKey: "openControlCenter") ? .half : .collapsed
    /// Shared identity for native Control Center buttons in cards and Duo toolbars.
    @Namespace private var controlCenterNamespace
    /// Launch defaults are loaded and the loader's first frame is out. The
    /// tabs themselves wait for `contentMounted`.
    @State private var contentReady = false
    @State private var draftsRestored = false
    @State private var wasBackgrounded = false
    @State private var resumeGeneration = 0
    @State private var syncCoordinator = BoardSyncCoordinator()
    /// A live mirror of `scenePhase`, kept in `@State` (persistent storage
    /// shared across every `RootTabView` value SwiftUI creates while this
    /// task keeps running) rather than read directly from `@Environment`:
    /// the `.task(id:)` closure below only restarts when its id changes, so
    /// an `@Environment` property captured into that closure would freeze at
    /// whatever phase was current when the task started. `BoardSyncCoordinator`
    /// needs the current phase at every await inside a single run.
    @State private var liveScenePhase: ScenePhase = .active
    /// One scroll offset for the Control Center column every tab's
    /// `BoardSplitPage` shows on iPad, so the column stays put across tabs.
    @State private var controlCenterColumnScroll = ControlCenterColumnScroll()

    /// The tabs are in the hierarchy: launch defaults are loaded *and* the
    /// boot loader allows it (`BootLoaderModel.allowsContentMount`: launch
    /// loading done, minimum display passed). Keeping them out while the
    /// loader breathes means a rotation, fold or resize then lays out the
    /// loader alone, so it turns with the system's rotation instead of being
    /// shown stretched while the tabs' first layout at the new size holds the
    /// main thread.
    private var contentMounted: Bool {
        contentReady && bootLoader.allowsContentMount
    }

    var body: some View {
        ZStack {
            if !contentMounted {
                // The ground the tabs will paint, so the frosted loader looks
                // the same with nothing mounted behind it. Cheap to resize.
                RinaAppBackdrop()
            }
            if contentMounted {
                tabs
                .accessibilityIdentifier("app.content")
                .task {
                    // `onAppear`/`task` run before the first render commits;
                    // a timer hop lands after the tabs' first build and draw
                    // (the build holds the main thread), which is what the
                    // boot loader's outro waits for.
                    try? await Task.sleep(for: .milliseconds(32))
                    bootLoader.markContentMounted()
                }
                .modifier(ControlCenterPresenter(isPresented: $showControlCenter,
                                                 namespace: controlCenterNamespace))
                .tint(Color("AccentColor"))
                .onChange(of: selectedTab) { previous, tab in
                    // Leaving 口型 releases the microphone. Beyond not leaving
                    // a recording indicator lit on a tab the user walked away
                    // from, this is what keeps the two live features from
                    // fighting over the audio session: 演出 sets the category
                    // to `.playback`, which would reconfigure the engine out
                    // from under a live input tap.
                    if previous == .lipSync, tab != .lipSync {
                        lipSyncModel.stop(connection: connection)
                    }
                    guard restoreLastTab else { return }
                    UserDefaults.standard.set(tab.rawValue, forKey: AppSettingsKey.lastSelectedTab)
                }
                .onChange(of: keepScreenAwake, initial: true) { _, enabled in
                    UIApplication.shared.isIdleTimerDisabled = enabled
                }
                .onChange(of: connection.status) { _, status in
                    controlCenter.sync(from: status)
                }
                .task(id: BoardSynchronizationID(generation: connection.connectionGeneration,
                                                  connected: connection.connectionState == .connected,
                                                  draftsRestored: draftsRestored,
                                                  resumeGeneration: resumeGeneration,
                                                  isBackgrounded: scenePhase == .background)) {
                    await syncCoordinator.synchronize(
                        connection: connection,
                        deps: BoardSyncCoordinator.Dependencies(
                            sessions: sessions, router: router, boardStore: boardStore,
                            editor: editor, textModel: textModel, lipSyncModel: lipSyncModel,
                            controlCenter: controlCenter, faceLibrary: faceLibrary,
                            performance: performance, video: video,
                            scenePhase: { liveScenePhase }
                        ),
                        draftsRestored: draftsRestored,
                        showControlCenter: Binding(
                            get: { showControlCenter || controlCenterCardStop != .collapsed },
                            set: { presented in
                                showControlCenter = presented
                                if !presented { controlCenterCardStop = .collapsed }
                            }),
                        configureOutputHandlers: configureOutputHandlers
                    )
                }
                // 演出 and 视频 both play sound on the phone. Taking the board
                // already pauses the other while connected; this covers the
                // disconnected case, where no lease changes hands.
                .onChange(of: performance.isPlaying) { _, playing in
                    if playing { video.pause() }
                }
                .onChange(of: video.isPlaying) { _, playing in
                    if playing { performance.pause() }
                }
            }

            if bootLoader.isVisible {
                BootLoaderOverlay()
            }
        }
        .onChange(of: faceLibrary.pendingEditRequest) { _, request in
            guard let request else { return }
            editor.loadForEditing(request)
            router.selectedTab = .control
            faceLibrary.consumePendingEditRequest(id: request.id)
        }
        .errorAlert($reconnectModel.lastErrorMessage)
        .onChange(of: scenePhase, initial: true) { _, phase in
            liveScenePhase = phase
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { wasBackgrounded = true }
            if phase == .active, wasBackgrounded {
                wasBackgrounded = false
                resumeGeneration += 1
            }
            lipSyncModel.scenePhaseChanged(phase, connection: connection)
            if phase != .active {
                performance.pause()
                Task { await editor.persistDraft(); await textModel.persistDraft() }
            }
            // 视频 plays through brief .inactive moments (Notification Center,
            // the app-switcher peek); in the background the video output
            // stops delivering frames, so pause there.
            if phase == .background {
                video.pause()
            }
        }
        .onAppear {
            configureOutputHandlers()
            bootLoader.start(reduceMotion: reduceMotion)
        }
        .task {
            let initialSession = sessions.active
            let initialBoardID = initialSession.boardID
            // Let the overlay's first frame go out before the app is built.
            // A bare `Task.yield()` can resume inside the same run-loop turn,
            // before Core Animation commits; a timer hop crosses a real frame.
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            controlCenter.loadDefaultsIfNeeded()
            textModel.loadDefaultsIfNeeded()
            // The tabs mount once this is set *and* the loader allows it
            // (`contentMounted`); the disk reads below run while the loader
            // breathes.
            contentReady = true
            RinaPerf.signposter.emitEvent("ContentReady")
            // PR-14 measurement: one summary line covering every model's
            // construction time (recorded during `RinaBoardApp.init()` and
            // this view's `reconnectModel` init) plus process-start →
            // `ContentReady`, for reading numbers without attaching
            // Instruments. Debug-only; see `LaunchTiming`.
            #if DEBUG || RINA_PERF_LOG
            LaunchTiming.logSummary(eventName: "ContentReady")
            #endif
            // Everything the tabs would otherwise load on first use runs
            // now, behind the loader, which holds its outro until it is done.
            async let preload: Void = preloadTabContent()
            await editor.restoreDraft()
            await textModel.restoreDraft()
            await preload
            guard !Task.isCancelled else { return }
            draftsRestored = true
            bootLoader.markLoadingComplete()
            // Keep board synchronization behind draft restoration even
            // though the interface is already available.
            await autoReconnect(ifSelectionRemains: initialSession, boardID: initialBoardID)
        }
        .task {
            // `-replayBootAfter <seconds>`: the same automated-simulator-run
            // affordance as `-initialTab`, for recording the loader over a
            // given tab without tapping the Debug screen's replay button.
            let delay = UserDefaults.standard.double(forKey: "replayBootAfter")
            guard delay > 0 else { return }
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            bootLoader.replay()
        }
        #if DEBUG || RINA_PERF_LOG
        .task {
            // `-videoPerfProbe`: PR-11 item 2 measurement bootstrap. See
            // `VideoPerfProbe` for what it does; inert unless the launch
            // argument is set. `connection` here is whatever this session
            // holds, typically disconnected on a simulator with no paired
            // board — sufficient, since `tick()` decodes/converts/quantizes
            // every frame regardless of connection state.
            await VideoPerfProbe.run(video: video, connection: connection)
        }
        #endif
        #if DEBUG
        .task {
            // PR-11 item 3 measurement harness only: `-perfProbeScenario
            // textHighFps` (paired with `-initialTab text` so the row is
            // actually mounted) seeds a draft and starts the Text tab's local
            // preview loop, so the bloom/frame-drop probes have something
            // genuinely redrawing without a human typing and tapping Send.
            // Absent the argument this task returns immediately and touches
            // nothing.
            guard UserDefaults.standard.string(forKey: "perfProbeScenario") == "textHighFps" else { return }
            while !contentMounted { try? await Task.sleep(for: .milliseconds(16)); if Task.isCancelled { return } }
            await textModel.debugBootstrapPreviewLoop()
        }
        #endif
        .modifier(DuoWorkspaceAdapter())
    }

    private var tabs: some View {
        TabView(selection: Bindable(router).selectedTab) {
            ControlView()
                .modifier(ControlCenterMenuCard(stop: $controlCenterCardStop, namespace: controlCenterNamespace))
                .tabItem { Label("表情显示", image: "TabRinaFace").accessibilityIdentifier("tab.control") }
                .tag(AppTab.control)

            ScrollTextView()
                .modifier(ControlCenterMenuCard(stop: $controlCenterCardStop, namespace: controlCenterNamespace))
                .tabItem { Label("文字滚动", image: "TabScrollText").accessibilityIdentifier("tab.text") }
                .tag(AppTab.text)

            LipSyncView()
                .modifier(ControlCenterMenuCard(stop: $controlCenterCardStop, namespace: controlCenterNamespace))
                .tabItem { Label("嘴形识别", systemImage: "waveform").accessibilityIdentifier("tab.lipSync") }
                .tag(AppTab.lipSync)

            PerformanceTabView()
                .modifier(ControlCenterMenuCard(stop: $controlCenterCardStop, namespace: controlCenterNamespace))
                .tabItem { Label("演出", systemImage: "music.note").accessibilityIdentifier("tab.presetLive") }
                .tag(AppTab.presetLive)

            SettingsView()
                .modifier(ControlCenterMenuCard(stop: $controlCenterCardStop, namespace: controlCenterNamespace))
                .tabItem { Label("设定", image: "TabRinaSettings").accessibilityIdentifier("tab.settings") }
                .tag(AppTab.settings)
        }
        .environment(controlCenterColumnScroll)
        #if targetEnvironment(macCatalyst)
        .modifier(MacWindowScrollEdges())
        #endif
    }

    private func preloadTabContent() async {
        async let inputFont: Void = Task.detached(priority: .userInitiated) {
            // An 843 KB woff2 read plus font-descriptor creation (perf PR-9).
            ArkPixelInputFont.prewarm()
        }.value
        async let scrollFont: Void = textModel.prewarmFont()
        _ = await (inputFont, scrollFont)
        // Parses on the main actor, so it goes last, after the fonts; the
        // loader is still breathing and the tabs are not mounted yet.
        let mode = PerformanceTabMode.stored
        mode.restore(presetLive: performance, video: video)
        if mode == .video { await video.waitForRestore() }
    }

    private func configureOutputHandlers() {
        connection.output.register(.manual) {
            guard sessions.active.connection === connection else { return }
            editor.releaseOutput()
        }
        connection.output.register(.text) {
            guard sessions.active.connection === connection else { return }
            if connection.output.source != .text { textModel.releaseOutput() }
        }
        connection.output.register(.lipSync) {
            guard sessions.active.connection === connection else { return }
            lipSyncModel.stop()
        }
        connection.output.register(.performance) {
            guard sessions.active.connection === connection else { return }
            if connection.connectionState == .connected { performance.pause() }
            else { performance.suspendBoardOutput() }
        }
        connection.output.register(.video) {
            guard sessions.active.connection === connection else { return }
            video.releaseOutput(connected: connection.connectionState == .connected)
        }
    }

    /// On launch, try to reconnect to the most recently used board via its
    /// remembered preferred transport. Runs at most once per app launch; BLE
    /// readiness is handled inside `BLETransport.connect()`.
    private func autoReconnect(
        ifSelectionRemains initialSession: BoardSession,
        boardID initialBoardID: String?
    ) async {
        guard !didAutoReconnect, !MacHardwareTestLaunch.isActive else {
            router.releaseLaunchPreviewGate()
            return
        }
        didAutoReconnect = true
        guard let last = boardStore.boards.max(by: {
            ($0.lastSeen ?? .distantPast) < ($1.lastSeen ?? .distantPast)
        }) else {
            router.releaseLaunchPreviewGate()
            return
        }
        guard let target = sessions.sessionForAutomaticReconnect(
            id: last.id,
            name: last.name,
            ifCurrent: initialSession,
            withBoardID: initialBoardID
        ) else {
            router.releaseLaunchPreviewGate()
            return
        }
        await reconnectModel.connectSavedBoard(
            last, ble: target.bleTransport,
            connection: target.connection, boardStore: boardStore,
            disconnectOtherHotspotSessions: {
                for session in sessions.sessions
                where session.connection !== target.connection && session.connection.transportKind == .hotspot {
                    session.connection.disconnect()
                }
            }
        )
        if target.connection.connectionState != .connected {
            router.releaseLaunchPreviewGate()
        }
    }
}

#if targetEnvironment(macCatalyst)
/// The Mac title/tab bar spans the window, while each split column has its
/// own scroll view. Independent top-edge washes otherwise paint only one
/// half of that shared bar as a column scrolls. Keep one continuous backdrop.
private struct MacWindowScrollEdges: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
                // The lists' bounds extend under Catalyst's native titlebar.
                // Clip the shared page at its safe-area-sized container so
                // scrolling one column cannot paint into half of that bar.
                .clipped()
                .background { RinaAppBackdrop() }
                .toolbarBackground(.hidden, for: .tabBar)
        } else {
            content
                .background { RinaAppBackdrop() }
                .toolbarBackground(.hidden, for: .tabBar)
        }
    }
}
#endif

/// Duo retains its toolbar-launched popup. Ordinary single-column pages
/// host their draggable card inside the native tab bar's safe area.
private struct ControlCenterPresenter: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.duoWorkspace) private var duoWorkspace
    @Environment(\.foldedDuo) private var foldedDuo
    @Binding var isPresented: Bool
    var namespace: Namespace.ID

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var placement: ControlCenterPlacement {
        .resolve(splitLayout: BoardPageColumns.isSplit(horizontalSizeClass, duoWorkspace: duoWorkspace),
                 foldedDuo: foldedDuo)
    }

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), placement != .settingsLink {
            content
                .environment(\.boardControlCenterLauncher, (placement == .statusToolbar || duoWorkspace)
                    ? BoardControlCenterLauncher(namespace: namespace, canExpand: true,
                                                 isFolded: placement == .statusToolbar,
                                                 isPresented: $isPresented,
                                                 open: { openControlCenter() }) : nil)
                .overlay {
                    if placement == .statusToolbar || duoWorkspace {
                        GeometryReader { proxy in
                            // This overlay belongs to the safe page area;
                            // the native navbar and tabbar remain outside it.
                            ZStack(alignment: .bottom) {
                                if isPresented {
                                    Color.black.opacity(0.12)
                                        .contentShape(.rect)
                                        .onTapGesture { isPresented = false }
                                        .accessibilityLabel("关闭控制中心")
                                    NavigationStack {
                                        BoardControlCenterView(onDismiss: { isPresented = false }, usesAppBackground: true)
                                    }
                                    .environment(\.rinaBackdropIsShared, true)
                                    .toolbarTitleDisplayMode(.inline)
                                    .scrollContentBackground(.hidden)
                                    .accessibilityElement(children: .contain)
                                    .accessibilityIdentifier("controlCenter.popup")
                                    .frame(width: min(420, max(200, proxy.size.width - 24)),
                                           height: min(600, proxy.size.height * 0.7))
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
                                    .clipShape(RoundedRectangle(cornerRadius: 24))
                                    .padding(.bottom, 12)
                                    .tint(Color("AccentColor"))
                                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                                }
                            }
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .clipped()
                            .animation(.snappy(duration: 0.25), value: isPresented)
                        }
                    }
                }
                // Widening into the two-column layout closes the sheet, as
                // removing the modifier used to, so it does not reappear when
                // the window is narrowed again.
                .onChange(of: placement) { _, placement in
                    if placement == .previewColumn { isPresented = false }
                }
        } else {
            content
        }
    }

    private func openControlCenter() {
        isPresented = true
    }
}

/// Where the global Control Center lives. A property of the layout, not of
/// the OS version alone: the two-column iPad layout has a home for it on every
/// page and therefore wants neither the accessory nor the Settings link.
enum ControlCenterPlacement {
    /// A draggable card above the native tab bar (iOS 26+, single column).
    case menuCard
    /// One status-only button in Duo’s native vertical bar.
    case statusToolbar
    /// Inline under each page's board preview (the two-column iPad layout).
    /// Mac also embeds it in the single-column page's scrolling list.
    /// Settings has no preview and so shows no panel at all; it is one column
    /// away on every other tab.
    case previewColumn
    /// A pushed screen under Settings (iOS 17–25, single column), where no
    /// persistent system bottom surface exists and the guide forbids faking
    /// one (§2).
    case settingsLink

    static func resolve(splitLayout: Bool, foldedDuo: Bool = false) -> ControlCenterPlacement {
        #if targetEnvironment(macCatalyst)
        // Mac pages embed the panel in either the preview column or the
        // single scrolling list; the native titlebar has no bottom accessory.
        return .previewColumn
        #else
        if splitLayout { return .previewColumn }
        if foldedDuo { return .statusToolbar }
        if #available(iOS 26.0, *) { return .menuCard }
        return .settingsLink
        #endif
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
    /// (this view's `onChange(of: scenePhase)`) already paused around.
    let isBackgrounded: Bool
}
