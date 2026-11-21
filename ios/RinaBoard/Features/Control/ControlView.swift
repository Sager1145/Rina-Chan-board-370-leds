import SwiftUI
import RinaCore

/// Control tab (design guide §15, §16, §18, §19): the face/frame creation
/// surface, including sending the draft and the saved-face list. Board-global
/// brightness, colour, prev/next and auto mode are deliberately absent — they
/// belong to the Control Center (§63).
struct ControlView: View {
    @Environment(\.scenePhase) private var scenePhase
    private var connection: BoardConnection { sessions.active.connection }
    @Environment(BoardSessionStore.self) private var sessions
    @Environment(ControlViewModel.self) private var model
    @Environment(BoardControlCenterModel.self) private var controlCenter
    @Environment(FaceLibraryModel.self) private var faceLibrary
    @Environment(BootLoaderModel.self) private var bootLoader
    /// Optional, like every object a preview or a test host may leave out.
    @Environment(PageScope.self) private var scope: PageScope?
    @Environment(ConfirmationPresenter.self) private var confirmations: ConfirmationPresenter?
    /// False while the Control Center is up (`RootTabView`); this page only
    /// narrows it further.
    @Environment(\.windowErrorOnPreview) private var parentErrorOnPreview

    @AppStorage(AppSettingsKey.hapticsEnabled) private var hapticsEnabled = true

    @State private var toggleCount = 0
    /// True while a finger is on the board. The list stands down for that
    /// stretch: on this tab a single finger on the board paints or holds it,
    /// never scrolls the page — only the commands and parts below scroll
    /// (§16).
    @State private var isTouchingBoard = false
    /// The one save sheet (表情 > 保存); everything it needs is frozen when it opens.
    @State private var facesSave: FaceSaveController?
    /// Lets the open sheet reach this view's adoption without capturing a stale copy of it.
    @State private var saveBridge = FaceSaveBridge()
    @State private var isShowingSavedFaces = false
    @State private var multiSave = MultiBoardFaceSaveCoordinator()
    @State private var adoptedMultiOperationID: UUID?
    @State private var adoptingMultiOperationID: UUID?
    @State private var confirmingDiscardPendingSave = false
    /// The picture the preview draws, once the user or 同步 chose one; nil
    /// follows the default (C7).
    @State private var previewChoice: Bool?
    /// Whether the draft was empty when the page opened: decides the picture
    /// and, through the same value, the line under it.
    @State private var openedOnEmptyDraft: Bool?
    @State private var isSyncing = false
    /// How many boards the last 同步 could not read.
    /// The boards the last 同步 could not read, and when. A later read of a
    /// board clears it.
    @State private var syncFailedAt: [String: Date] = [:]
    private var syncFailures: Int { syncFailedAt.count }

    private var isConnected: Bool { connection.connectionState == .connected }
    private var canSaveToBoard: Bool { !FrozenFaceSaveDestination.connected(in: sessions).isEmpty }
    private var boardColor: Color { controlCenter.draftColor }
    private var boardBrightness: Int { controlCenter.draftBrightness }

    var body: some View {
#if DEBUG // VBC
        let _ = ViewBodyCounter.hit(Self.self) // VBC
#endif // VBC
        NavigationStack {
            BoardSplitPage {
                previewBoard
            } status: {
                previewStatus
            } controls: {
                BoardStateCard(page: .control)
                commandSection
                partsSection
            }
            .listSectionSpacing(.compact)
            .rinaScrollBackground()
            // The face library sheet states the window's error itself, and so
            // does the Control Center while it is up.
            .environment(\.windowErrorOnPreview, parentErrorOnPreview && !isShowingSavedFaces)
            .scrollDisabled(isTouchingBoard)
            // Every finger up ends the drag stroke, so the next one is its
            // own undo step.
            .onChange(of: isTouchingBoard) { _, touching in
                if !touching { model.endStroke() }
            }
            // A pencil held still over the board sends no hover events, so
            // anything that changes whether (or where) the board mirrors it
            // re-decides here: 即时预览, the drawing 镜像 (which adds or drops
            // the mirrored LED), another feature taking the output, or a
            // switch to another board.
            .onChange(of: model.livePreview) { _, _ in
                model.syncBoardHint(connection: connection)
            }
            .onChange(of: model.mirrorDrawing) { _, _ in
                model.syncBoardHint(connection: connection)
            }
            .onChange(of: connection.output.source) { _, _ in
                model.syncBoardHint(connection: connection)
            }
            // A failure count belongs to the boards it was counted for.
            .onChange(of: scope?.boards.map(\.id) ?? []) { _, _ in syncFailedAt = [:] }
            .onChange(of: isConnected) { _, _ in syncFailedAt = [:] }
            .onChange(of: frameReadTimes) { _, _ in
                syncFailedAt = syncFailedAt.filter { id, failedAt in
                    guard let read = scope?.connection(of: id)?.currentFrameReadAt else { return true }
                    return read <= failedAt
                }
            }
            .onChange(of: ObjectIdentifier(connection)) { _, _ in
                model.syncBoardHint(connection: connection)
            }
            .modifier(FoldedControlCenterToolbar())
            // No navigation bar, so the list's default top margin only pushes
            // the board away from the status bar.
            .modifier(BoardPageTopMargin())
            .sheet(item: $facesSave) { controller in
                let _ = saveBridge.adopt = { await adoptOriginMultiSaveResult() }
                FaceSaveSheet(controller: controller)
            }
            .sensoryFeedback(.impact(weight: .light), trigger: toggleCount) { _, _ in hapticsEnabled }
            .sheet(isPresented: $isShowingSavedFaces) { savedFacesSheet }
        }
        .errorAlert(Bindable(model).errorMessage)
        .onAppear { bootLoader.beginWaterfall(count: 3) }
        .task {
            await multiSave.restore()
            await adoptOriginMultiSaveResult()
        }
        .onChange(of: isConnected) { _, connected in
            if !connected {
                isShowingSavedFaces = false
                if facesSave?.presentation.closesOnReconnect == true { facesSave = nil }
            }
        }
        .onChange(of: connection.connectionGeneration) { _, _ in
            isShowingSavedFaces = false
            if facesSave?.presentation.closesOnReconnect == true { facesSave = nil }
        }
        .task(id: isConnected && scenePhase == .active ? connection.connectionGeneration : nil) {
            guard isConnected, scenePhase == .active else { return }
            await model.runDisplayRefreshLoop(connection: connection)
        }
    }

    // MARK: §16 Interactive preview

    /// The one editable board in the app: `.editable` is what separates this
    /// preview from the read-only ones in Text, Live Video and Debug.
    ///
    /// A tap toggles the LED under it. A drag paints the brush's value
    /// (§18.5) instead, so the finger can light or clear a whole run of LEDs
    /// in one stroke; the brush toggle has no say over taps.
    @ViewBuilder
    private var previewBoard: some View {
        BoardPagePreview(page: .control, draftIsEmpty: model.draftFrame.litCount == 0,
                         choice: $previewChoice, entrySnapshot: $openedOnEmptyDraft,
                         isEnabled: isConnected && !model.isSending && model.canSend,
                         disabledReason: model.canSend ? nil : ControlViewModel.emptyDraftReason,
                         action: requestSend) { editorBoard.overlay(alignment: .bottom) { drawingHint } }
            .bootReveal(index: 0)
    }

    private var editorBoard: some View {
        BoardPreviewRow(
            frame: model.draftFrame,
            interaction: .editable(
                onTap: { led in
                    model.toggle(led: led, connection: connection)
                    toggleCount += 1
                },
                onDrag: { led in
                    // Only a real change is worth a haptic: a stroke that
                    // runs over cells already in the brush's state must
                    // stay silent.
                    if model.paint(led: led, connection: connection) {
                        toggleCount += 1
                    }
                },
                onPencilHover: { led in
                    model.pencilHover(led: led, connection: connection)
                },
                pencilHoverMirror: { led in model.pencilHoverMirror(of: led) }
            ),
            zoom: .pinchable(isTouching: $isTouchingBoard),
            accessibilityDescription: previewAccessibilityDescription
        )
    }

    /// When each board in scope last had a frame read or sent.
    private var frameReadTimes: [Date?] {
        (scope?.boards ?? []).map { scope?.connection(of: $0.id)?.currentFrameReadAt }
    }

    /// Sending the draft is the page's explicit output. Over boards in
    /// another mode it asks first, under the labelled "switch" title.
    private func requestSend() {
        guard model.canSend else { return }
        // The board is the one shown when the send was asked for: a board
        // switch while the confirmation waits cannot redirect it.
        let connection = self.connection
        confirmations.request(.showFace) {
            Task { await model.send(connection: connection) }
        }
    }

    /// 同步: reads what each board in scope shows now and puts it in the
    /// 板上 picture. Read-only: nothing is written to a board.
    private func syncNow() {
        guard let scope, !isSyncing else { return }
        previewChoice = false
        isSyncing = true
        Task {
            let outcome = await OnBoardFrameSync.refresh(scope: scope)
            let now = Date()
            syncFailedAt = Dictionary(uniqueKeysWithValues: outcome.failedBoards.map { ($0, now) })
            isSyncing = false
        }
    }

    /// The one line under the preview describes the picture on screen. Draft
    /// state is never shown as board-confirmed state (§37), so an unsent
    /// draft wins over every other state, and "已同步" needs a real send
    /// that the board's last read bears out (C7). One line in every state
    /// (N1): what else there is to say takes the place of the number at its
    /// end (`statusDetail`), never a line of its own.
    @ViewBuilder
    private var previewStatus: some View {
        let litCount = Text("点亮 \(model.draftFrame.litCount) / \(PackedFrame.ledCount)")
        let showsDraft = PagePreviewChoice.showsDraft(choice: previewChoice, page: .control, scope: scope,
                                                      draftIsEmpty: openedOnEmptyDraft ?? (model.draftFrame.litCount == 0))
        Group {
            if !showsDraft {
                boardPictureStatus.statusProbe("controlStatusBoard")
            } else if model.hasUnsentChanges {
                BoardPreviewStatus("未发送", systemImage: "pencil.circle", tone: .pending) { statusDetail(litCount) }
            } else if !isConnected {
                BoardPreviewDetailOnly { statusDetail(litCount) }
            } else if let source = connection.output.source, source != .manual {
                // Identify the feature whose current frame the preview follows.
                BoardOwnerStatus(source: source)
            } else {
                let status = model.syncStatus(connection: connection)
                if status.state == .synced {
                    BoardPreviewStatus("已同步", systemImage: "checkmark.circle", tone: .live) { statusDetail(litCount) }
                } else if status.state == .fromBoard {
                    BoardPreviewStatus("来自面板", systemImage: "square.and.arrow.down", tone: .neutral) {
                        statusDetail(litCount)
                    }
                } else if status.state == .boardChanged {
                    BoardPreviewStatus("面板已改变", systemImage: "exclamationmark.arrow.triangle.2.circlepath",
                                       tone: .pending) { statusDetail(litCount) }
                } else {
                    BoardPreviewStatus("未同步", systemImage: "arrow.triangle.2.circlepath", tone: .pending) {
                        statusDetail(readDetail(status.readAt, fallback: litCount))
                    }
                }
            }
        }
        .background { if showsDraft { Color.clear.statusProbe("controlStatusDraft") } }
    }

    /// The end of the status line: its usual number, or for as long as it
    /// holds the one more pressing thing, in this order: a read that failed,
    /// the send the board just confirmed, why an empty face is not sent.
    /// Under the board's picture (`aboutDraft` false) only the failed read
    /// applies: the other two are about the draft, and the line describes the
    /// picture on screen.
    @ViewBuilder
    private func statusDetail(_ usual: Text, aboutDraft: Bool = true) -> some View {
        if syncFailures > 0 {
            Text("有 \(syncFailures) 块面板读取失败").foregroundStyle(.red)
        } else if !aboutDraft {
            usual
        } else if let confirmation = model.sendConfirmationMessage {
            Text(confirmation)
        } else if ControlViewModel.statusShowsEmptyDraftReason(
            canSend: model.canSend, isConnected: isConnected,
            stateCardHasSwitchButton: scope?.switchTitle(for: .control) != nil) {
            // The short form: the whole sentence is the send button's hint
            // and the notice's detail.
            Text("草稿为空，不会发送")
        } else {
            usual
        }
    }

    /// How to start, written in the empty editor itself (owner: a hint must
    /// not cost a line under the preview): only on a new face with nothing
    /// drawn, gone with the first LED. Touches pass through it.
    @ViewBuilder
    private var drawingHint: some View {
        if model.editingFaceId == nil, model.draftFrame.litCount == 0 {
            Text("在面板上点按或拖动即可绘制表情")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.85), in: Capsule())
                .environment(\.colorScheme, .light)
                // Text in the picture, not a row of the page.
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .allowsHitTesting(false)
                .accessibilityIdentifier("control.drawingHint")
                .statusProbe("controlDrawingHint")
        }
    }

    /// Under the 板上 picture: whether it is what the board shows, and when
    /// the board was last read.
    @ViewBuilder
    private var boardPictureStatus: some View {
        let shown = PagePreviewChoice.connectedBoards(scope).first.flatMap { scope?.connection(of: $0.id) }
        let status = PreviewSyncStatus.forBoard(
            isConnected: shown?.connectionState == .connected,
            readVersion: shown?.currentFrameStatusVersion,
            currentVersion: shown?.status.flatMap { $0.v ?? $0.version },
            readAt: shown?.currentFrameReadAt)
        let lit = Text("点亮 \(shown?.currentFrame.litCount ?? 0) / \(PackedFrame.ledCount)")
        if status.state == .synced {
            BoardPreviewStatus("同步", systemImage: "checkmark.circle", tone: .live) {
                statusDetail(readDetail(status.readAt, fallback: lit), aboutDraft: false)
            }
        } else {
            BoardPreviewStatus("未同步", systemImage: "arrow.triangle.2.circlepath", tone: .pending) {
                statusDetail(readDetail(status.readAt, fallback: lit), aboutDraft: false)
            }
        }
    }

    private func readDetail(_ date: Date?, fallback: Text) -> Text {
        guard let date else { return fallback }
        return Text("上次读取 \(date.formatted(date: .omitted, time: .standard))")
    }

    private var previewAccessibilityDescription: String {
        String(format: NSLocalizedString("面板编辑器，%1$lld/%2$lld 颗 LED 点亮",
                                         comment: "editable board preview accessibility summary"),
               model.draftFrame.litCount, PackedFrame.ledCount)
    }

    // MARK: §18 Command section

    /// Editor commands (§18), one section per row: the untitled send /
    /// saved-list / save row, part selection (live preview, random, eye sync)
    /// and manual drawing (clear, the brush that decides whether a touch on
    /// the board lights or clears, invert, undo). Nothing is hidden behind a
    /// toolbar menu any more.
    private var commandSection: some View {
        Group {
            fileCommandSection
            partCommandSection
            drawingCommandSection
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        .bootReveal(index: 1)
    }

    @ViewBuilder
    private var fileCommandSection: some View {
        Section {
            ChipRow(count: 4) {
                Button(action: requestSend) {
                    CommandChip("发送", systemImage: "paperplane.fill")
                }
                .accessibilityIdentifier("control.send")
                .disabled(!isConnected || model.isSending || !model.canSend || scope?.isReading(for: .control) == true)
                // The chip has no room for the long title; the state card
                // above carries the same action under it in full.
                .accessibilityLabel(scope?.switchTitle(for: .control).map { Text(verbatim: $0) } ?? Text("发送"))
                .accessibilityHint(model.canSend ? Text(verbatim: "") : Text(verbatim: ControlViewModel.emptyDraftReason))

                // Reads what each board shows now into the 板上 picture and
                // writes nothing to a board.
                Button(action: syncNow) {
                    CommandChip("同步", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(!isConnected || isSyncing || scope == nil)
                .accessibilityIdentifier("control.sync")
                .accessibilityHint(Text("读取面板现在显示的画面，不会改动面板"))

                Button { isShowingSavedFaces = true } label: {
                    CommandChip("板上表情", systemImage: "list.bullet.rectangle")
                }
                .accessibilityIdentifier("control.savedFaces")
                .disabled(!isConnected)

                Button {
                    beginSave()
                } label: {
                    CommandChip("保存", systemImage: "square.and.arrow.down.fill")
                }
                .accessibilityIdentifier("control.save")
                .disabled(!canSaveToBoard || faceLibrary.isSaving || multiSave.isRunning)
            }
            .buttonStyle(.pill)
            .pillButtonRow()
            if multiSave.hasRetainedResult {
                Button(multiSave.allConfirmed ? "查看上次保存结果" : "继续上次保存", systemImage: "clock.arrow.circlepath") {
                    beginSave()
                }
            }
            if model.hasPendingBoardSave {
                Button("放弃待确认保存", systemImage: "xmark.circle", role: .destructive) {
                    confirmingDiscardPendingSave = true
                }
                .disabled(faceLibrary.isSaving)
                .destructiveConfirmation(String(localized: "放弃待确认保存？"), isPresented: $confirmingDiscardPendingSave) {
                    Button("放弃待确认保存", role: .destructive) {
                        Task { await model.discardPendingBoardSave() }
                    }
                } message: {
                    Text("不会再核对或重试上次保存，也不会撤回；面板上可能已有该表情，请稍后在其表情列表中检查。当前画面会保留。")
                }
            }
        }
    }

    private var partCommandSection: some View {
        Section {
            ChipRow(count: 3, singleLine: true) {
                LivePreviewToggle()

                Button {
                    model.randomizeParts(connection: connection)
                    toggleCount += 1
                } label: {
                    CommandChip("随机", systemImage: "dice.fill")
                }

                Toggle(isOn: Binding(
                    get: { model.syncEyes },
                    set: { model.setSyncEyes($0, connection: connection) }
                )) {
                    CommandChip("镜像", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                }
                .toggleStyle(.pill)
                .disabled(!model.canSyncEyes)
                .accessibilityHint(Text("选择一侧眼睛部件时，另一侧自动使用对称部件"))
            }
            .buttonStyle(.pill)
            .pillButtonRow()
        } header: {
            Text("部件选择")
        }
    }

    private var drawingCommandSection: some View {
        Section {
            // One row of equal-width chips, like the two rows above: the
            // five commands share the width they are given at any size.
            ChipRow(count: 5) {
                Button {
                    model.clear(connection: connection)
                } label: {
                    CommandChip("清空", systemImage: "eraser.fill")
                }

                Toggle(isOn: Bindable(model).brushOn) {
                    CommandChip(model.brushOn ? "绘制" : "擦除",
                                systemImage: model.brushOn ? "lightbulb.fill" : "lightbulb.slash.fill")
                }
                .toggleStyle(.pill)

                Toggle(isOn: Bindable(model).mirrorDrawing) {
                    CommandChip("镜像", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                }
                .toggleStyle(.pill)
                .accessibilityHint(Text("绘制和擦除时，同时修改左右对称位置的 LED"))

                Button {
                    model.invert(connection: connection)
                } label: {
                    CommandChip("反转", systemImage: "circle.lefthalf.filled")
                }

                Button {
                    model.undo(connection: connection)
                } label: {
                    CommandChip("撤销", systemImage: "arrow.uturn.backward")
                }
                .disabled(!model.canUndo)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("control.drawingCommands")
            .buttonStyle(.pill)
            .pillButtonRow()
        } header: {
            Text("手动绘画")
        }
    }

    /// The 实时预览 switch. Its own view: whether it shows on depends on what
    /// the boards report, and only this pill should be redrawn for that.
    private struct LivePreviewToggle: View {
        @Environment(BoardSessionStore.self) private var sessions
        private var connection: BoardConnection { sessions.active.connection }
        @Environment(ControlViewModel.self) private var model
        @Environment(ConfirmationPresenter.self) private var confirmations: ConfirmationPresenter?

        var body: some View {
#if DEBUG // VBC
            let _ = ViewBodyCounter.hit(Self.self) // VBC
#endif // VBC
            Toggle(isOn: Binding(
                get: { model.isLivePreviewOn(connection: connection) },
                set: { enabled in
                    model.requestLivePreview(enabled, connection: connection, confirmations: confirmations)
                }
            )) {
                CommandChip("实时预览", systemImage: "livephoto")
            }
            .toggleStyle(.pill)
        }
    }

    // MARK: §11 Saved faces

    /// The full saved-face list with its edit tools (reorder, rename, delete,
    /// import/export), as a bottom sheet over the editor. Choosing「编辑」on a
    /// row loads it into the editor and closes the sheet.
    private var savedFacesSheet: some View {
        NavigationStack {
            FaceLibraryView()
                .toolbar {
                    MenuToolbarItem(placement: .cancellationAction) {
                        Button("关闭窗口", systemImage: "xmark") { isShowingSavedFaces = false }
                    }
                }
        }
        .presentationDetents([.medium, .rinaTall])
        // Tapping a face here can ask before switching a board's mode.
        .confirmationHost(overSheet: true)
        .task {
            if faceLibrary.faceDocument.faces.isEmpty {
                await faceLibrary.reload(connection: connection)
            }
        }
    }

    /// Opens the one save sheet, freezing the destinations, the draft frame
    /// and the edited face's identity, so a reconnect or board switch while
    /// it is open can never redirect this save.
    private func beginSave() {
        guard canSaveToBoard || multiSave.hasRetainedResult else { return }
        var pendingName: String?
        if !multiSave.hasRetainedResult, model.hasPendingBoardSave {
            guard isConnected else {
                model.errorMessage = NSLocalizedString("请先连接原面板，核对上次保存", comment: "pending single board save must be reconciled first")
                return
            }
            pendingName = model.pendingBoardSaveName
        }
        let presentation = FaceSavePresentation.make(
            model: model, faceLibrary: faceLibrary, multiSave: multiSave,
            sessions: sessions, connection: connection, pendingName: pendingName)
        facesSave = FaceSaveController(
            presentation: presentation, model: model, faceLibrary: faceLibrary, multiSave: multiSave,
            sessions: sessions, adopt: { [saveBridge] in await saveBridge.adopt() })
    }

    private func adoptOriginMultiSaveResult() async {
        guard let operation = multiSave.operation, adoptedMultiOperationID != operation.id,
              adoptingMultiOperationID != operation.id else { return }
        let current = connection
        guard operation.snapshot.originBoardID == current.boardKey,
              operation.targets.contains(where: { $0.id == current.boardKey && $0.status == .confirmed }) else { return }
        adoptingMultiOperationID = operation.id
        defer { adoptingMultiOperationID = nil }
        if await model.adoptMultiBoardSave(operation, connection: current) {
            adoptedMultiOperationID = operation.id
            guard current === connection, operation.snapshot.originBoardID == current.boardKey else { return }
            _ = await faceLibrary.reload(connection: current)
        }
    }

    // MARK: §19 Face parts

    @ViewBuilder
    private var partsSection: some View {
        if let library = model.library {
            ForEach(PartGroup.allCases, id: \.self) { group in
                Section(group.displayName) {
                    FacePartSelectorView(
                        group: group,
                        library: library,
                        selectedId: model.fromParts ? model.selectedCall[group] : nil,
                        color: boardColor,
                        brightness: boardBrightness
                    ) { id in
                        model.selectPart(group: group, id: id, connection: connection)
                        toggleCount += 1
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
            .bootReveal(index: 2)
        } else {
            Section {
                ContentUnavailableView("部件库不可用",
                                       systemImage: "exclamationmark.triangle",
                                       description: Text(model.loadError ?? ""))
            }
            // Same slot in the waterfall as the library it stands in for.
            .bootReveal(index: 2)
        }
    }
}
