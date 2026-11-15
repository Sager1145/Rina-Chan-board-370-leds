import Foundation
import RinaCore

/// Control tab state (design guide §15, §63): direct LED editing, live
/// preview, eye sync, clear/full and face-part composition.
///
/// Board-global controls (brightness, colour, prev/next, auto mode, saves)
/// deliberately do **not** live here — they moved to the Control Center.
///
/// The draft frame is local user state and is kept distinct from what the
/// board has confirmed (§37): with Live Preview off, edits stay local until
/// Send; with it on, each edit is submitted to a `LatestValueSender`, which
/// coalesces them so that only the newest draft is sent once the previous
/// send finishes — `BoardConnection.setFrame` still spaces frames ≥ 20 ms
/// apart (depth 6, drop-oldest) on top of that. In-flight frames are never
/// cancelled by a newer edit, so a fast series of taps can never flood the
/// link, and a superseded edit never allocates or quarantines a sequence
/// number (§39).
@Observable
@MainActor
final class ControlViewModel {
    // MARK: Draft state

    private(set) var draftFrame = PackedFrame() { didSet { scheduleDraftSave() } }
    /// True while the draft is exactly the composition of `selectedCall`; a
    /// raw LED edit clears it, because the frame no longer matches the parts.
    private(set) var fromParts = false
    var selectedCall = PartsCall.defaultCall

    /// Whether the draft has unsent changes relative to the last Send.
    var hasUnsentChanges: Bool { draftFrame != lastSentFrame }

    // MARK: Undo
    //
    // Two levels. A *checkpoint* is a part choice, a random roll or a clear;
    // undoing one returns to the state before it. Between checkpoints every
    // hand edit — a tap, a whole drag stroke, an invert — is one undo step,
    // and those steps stop at the checkpoint they were drawn on. Choosing a
    // new part drops them: undoing that choice goes back to the previous
    // part choice itself, not to the drawing that was on top of it.

    private struct EditorSnapshot: Equatable {
        var frame: PackedFrame
        var fromParts: Bool
        var call: PartsCall
    }

    private static let undoLimit = 100
    /// States before each checkpoint, oldest first.
    private var checkpointHistory: [EditorSnapshot] = []
    /// States before each hand edit since the last checkpoint, oldest first.
    /// Element 0 is the state those edits were drawn on — the last checkpoint,
    /// or wherever an undo landed before drawing resumed.
    private var editHistory: [EditorSnapshot] = []
    /// A drag stroke has already recorded its undo step.
    private var strokeIsOpen = false
    var canUndo: Bool { !editHistory.isEmpty || !checkpointHistory.isEmpty }
    private var lastSentFrame = PackedFrame()
    /// Whether the user has touched the editor at all this launch. The
    /// initial default parts composition is *not* user content, so a first
    /// connection is still allowed to populate the preview from the board.
    private var userHasEdited = false

    // MARK: Command row (§18)

    /// The person's choice, which starts on. It takes effect only while
    /// the boards in scope show a plain face (`isLivePreviewOn`), and a
    /// change of scope turns it off: the boards now looked at were never
    /// asked to follow the editor.
    var livePreview = true
    /// §18.3, parts row "镜像": keeps the two eye *parts* mirrored — picking
    /// one eye selects the mirrored part for the other, and 随机 draws a
    /// symmetric pair. It never touches hand-drawn pixels; that is
    /// `mirrorDrawing`. Set through `setSyncEyes(_:connection:)` so that
    /// enabling it also aligns the eye parts that are already selected.
    private(set) var syncEyes = false
    /// Drawing row "镜像": every tap and stroke is also written to the LED
    /// mirrored across the face's vertical centre line. Parts are unaffected.
    var mirrorDrawing = false
    /// §18.5: what a drag across the preview writes. `true` lights the LEDs
    /// the finger crosses, `false` puts them out. Painting an explicit value —
    /// rather than toggling each LED — is what makes dragging usable: a
    /// stroke that crosses its own path must not undo the cells it just
    /// drew. Taps ignore it and always toggle (`toggle(led:connection:)`).
    var brushOn = true

    // MARK: Save target

    var editingFaceId: String?
    /// The face's content (name + frame) as it was when the editor took it
    /// over, used as `face_upsert`'s `expect` optimistic-lock check so a
    /// save cannot silently overwrite a change made elsewhere in the
    /// meantime. `nil` when there is nothing to guard (no face being edited,
    /// or an old draft from before this guard existed).
    private(set) var editingBaseline: FaceExpectation?
    private var editingExpectedBootId: String?
    private var editingExpectedGen: Int?
    var editingLocation: FaceLibraryLocation = .local
    /// Physical board that owns `editingFaceId`. This remains stable across a
    /// reconnect even though `editingBoardGeneration` changes.
    private(set) var editingBoardID: String?
    var editingBoardGeneration: UUID?
    private var editingFaceCanOverwrite = false
    /// True when「保存」has a real choice to offer: overwrite the face being
    /// edited, or save the draft as a new one.
    var canOverwriteEditingFace: Bool { editingFaceId != nil && editingFaceCanOverwrite }
    /// Overwrite is a real choice only where the face lives: a board face
    /// can be replaced only on the board it came from, and the draft is kept
    /// while another board is looked at (M13), so that link is not
    /// necessarily the current one.
    func offersOverwrite(on connection: BoardConnection) -> Bool {
        guard canOverwriteEditingFace else { return false }
        guard editingLocation == .board else { return true }
        return FaceLibraryModel.sameBoard(sourceBoardID: editingBoardID, sourceGeneration: editingBoardGeneration,
                                          currentBoardID: connection.boardKey,
                                          currentGeneration: connection.connectionGeneration)
    }
    /// Latest link session observed by RootTabView. It is only an identity
    /// fallback for firmware/transports that cannot identify the board.
    private var currentBoardGeneration: UUID?
    var boardFaceSaveSource: BoardFaceSaveSource? {
        guard editingFaceId != nil else { return nil }
        return BoardFaceSaveSource(boardID: editingBoardID,
                                   generation: editingBoardGeneration,
                                   expectedBootId: editingExpectedBootId, expectedGen: editingExpectedGen)
    }
    var draftStorageError: String?
    private var restoringDraft = false
    /// Prevents a board preview received during launch from being persisted
    /// over the on-disk draft before `restoreDraft()` has read it.
    private var draftRestoreCompleted = false
    private var draftSaveTask: Task<Void, Never>?
    private var sentGeneration: UUID?
    /// The connection whose board read this draft was taken from (D-i); it
    /// was not sent, so it never counts as synced.
    private var adoptedGeneration: UUID?
    @ObservationIgnored private var liveSender: LatestValueSender<LiveFrameSubmission>?
    /// The boards 即时预览 is sending to.
    @ObservationIgnored private var liveOutput: OutputGroup?
    /// The LED the pencil hovers over in the editor, whether or not the board
    /// is shown it — kept so a change in 即时预览, in who owns the board's
    /// output, or in which board is active can re-decide without waiting for
    /// the pencil to move.
    @ObservationIgnored private var hoveredLED: Int?
    /// The hover as each board in scope is shown it. A hint is a setting:
    /// every board has its own record and its own sender, so a board that is
    /// slow, away or too old for it decides nothing for the others.
    @ObservationIgnored private var boardHints: [ObjectIdentifier: BoardHint] = [:]
    /// Links whose firmware predates `set_hint_led`: stop asking them.
    @ObservationIgnored private var hintUnsupportedGenerations: Set<UUID> = []

    /// One hint as the board shows it: the hovered LED and, while the
    /// drawing 镜像 is on, its mirrored LED.
    private struct HintTarget: Equatable, Sendable {
        let led: Int
        let mirror: Int?
    }

    /// What one board was last asked to show, and on which link.
    @MainActor private final class BoardHint {
        weak var connection: BoardConnection?
        let generation: UUID
        var shown: HintTarget?
        /// A send failed without the board saying no: it may or may not have
        /// taken it, so the next change must be sent even if it looks like a
        /// repeat.
        var uncertain = false
        /// Newest LED only: a pencil sweeping the board crosses LEDs far
        /// faster than commands round-trip.
        let sender: LatestValueSender<HintSubmission>

        init(connection: BoardConnection, sender: LatestValueSender<HintSubmission>) {
            self.connection = connection
            generation = connection.connectionGeneration
            self.sender = sender
        }
    }

    private struct HintSubmission: Sendable {
        let target: HintTarget?
        let generation: UUID
        let connection: BoardConnection
    }
    /// The first board this draft was claimed for. Looking at another board
    /// never changes it (M13).
    private(set) var draftBoardID: String?

    /// One live edit as handed to `liveSender`: everything `sendLive` needs to
    /// validate and send it, captured at edit time so a later edit or board
    /// switch can never retroactively change what an in-flight send does.
    private struct LiveFrameSubmission: Sendable {
        let frame: PackedFrame
        let owner: String?
        let output: OutputGroup
        let generation: UUID
        let connection: BoardConnection
    }

    private struct PendingBoardSave: Codable {
        var payload: FaceUpsertPayload
        var source: BoardFaceSaveSource
        var createOnly: Bool
        var expectedOrder: Int?
    }
    private var pendingBoardSave: PendingBoardSave?
    var hasPendingBoardSave: Bool { pendingBoardSave != nil }
    var pendingBoardSaveName: String? { pendingBoardSave?.payload.name }

    private struct Draft: Codable {
        var version = 1
        var frame: String
        var name: String
        var fromParts: Bool
        var call: PartsCall
        var localFaceID: String?
        var boardID: String?
        /// `editingBaseline`'s content, split into two fields for a stable
        /// on-disk shape; absent (older drafts, or no face being edited)
        /// decodes to `nil` and just means the overwrite guard is unarmed.
        var baseName: String?
        var baseFrame: String?
        var boardFaceID: String?
        var boardGeneration: UUID?
        var expectedBootId: String?
        var expectedGen: Int?
        var canOverwrite: Bool?
        var pendingSave: PendingBoardSave?
        /// Whether the user had touched the editor. `false` marks a frame
        /// merely mirrored from the board (or the untouched default), which
        /// must come back as such; absent (older drafts) decodes to `nil`
        /// and is treated as edited, as every draft was before this field.
        var userEdited: Bool?
    }

    static func hasPendingSave(in storage: DraftStorage) async throws -> Bool {
        guard let data = try await storage.read("face") else { return false }
        return try JSONDecoder().decode(Draft.self, from: data).pendingSave != nil
    }

    func restoreDraft() async {
        guard !draftRestoreCompleted else { return }
        restoringDraft = true
        defer {
            restoringDraft = false
            draftRestoreCompleted = true
            if userHasEdited { scheduleDraftSave() }
        }
        do {
            guard let data = try await draftStorage.read("face"), !userHasEdited else { return }
            let draft = try JSONDecoder().decode(Draft.self, from: data)
            guard draft.version == 1, let frame = PackedFrame(hex94: draft.frame) else { return }
            draftFrame = frame; saveName = draft.name; fromParts = draft.fromParts
            let userEdited = draft.userEdited ?? true
            selectedCall = draft.call; userHasEdited = userEdited
            editingLocation = draft.boardFaceID != nil ? .board : .local
            editingFaceId = draft.boardFaceID ?? draft.localFaceID
            editingBoardID = draft.boardID
            editingBoardGeneration = draft.boardGeneration
            editingExpectedBootId = draft.expectedBootId
            editingExpectedGen = draft.expectedGen
            editingFaceCanOverwrite = draft.canOverwrite ?? false
            pendingBoardSave = draft.pendingSave
            draftBoardID = draft.boardID
            if let baseName = draft.baseName, let baseFrame = draft.baseFrame {
                editingBaseline = FaceExpectation(name: baseName, frameHex: baseFrame)
            } else {
                editingBaseline = nil
            }
            // An untouched editor has no unsent changes, so the board's
            // display can still populate it after a relaunch.
            lastSentFrame = userEdited ? PackedFrame() : frame
            resetUndoHistory()
        } catch {
            draftStorageError = String(
                format: NSLocalizedString("无法恢复草稿：%@", comment: "face draft restore failed"),
                error.rinaUserMessage
            )
        }
    }

    private func scheduleDraftSave() {
        guard !restoringDraft, draftRestoreCompleted || userHasEdited else { return }
        draftSaveTask?.cancel()
        draftSaveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            await self?.persistDraft()
        }
    }

    /// Explicitly gives up reconciling the pending board save so the editor
    /// can save again, e.g. when its board never comes back or cannot be
    /// identified after a reconnect. Nothing is sent and nothing is rolled
    /// back: the board may already hold that face. The drawing is kept.
    @discardableResult
    func discardPendingBoardSave() async -> Bool {
        guard let previous = pendingBoardSave else { return false }
        pendingBoardSave = nil
        guard await persistDraft(force: true) else {
            pendingBoardSave = previous
            return false
        }
        return true
    }

    /// `force` writes even an unedited, unrestored draft, so a cleared
    /// pending save cannot survive in the stored copy.
    @discardableResult
    func persistDraft(force: Bool = false) async -> Bool {
        guard force || draftRestoreCompleted || userHasEdited || pendingBoardSave != nil else { return true }
        let draft = Draft(frame: draftFrame.hex94, name: saveName, fromParts: fromParts,
                          call: selectedCall, localFaceID: editingLocation == .local ? editingFaceId : nil,
                          boardID: editingBoardID ?? draftBoardID,
                          baseName: editingBaseline?.name, baseFrame: editingBaseline?.frameHex,
                          boardFaceID: editingLocation == .board ? editingFaceId : nil,
                          boardGeneration: editingBoardGeneration,
                          expectedBootId: editingExpectedBootId, expectedGen: editingExpectedGen,
                          canOverwrite: editingFaceCanOverwrite, pendingSave: pendingBoardSave,
                          userEdited: userHasEdited)
        do {
            let data = try JSONEncoder().encode(draft)
            try await draftStorage.write(data, name: "face")
            draftStorageError = nil
            return true
        } catch {
            draftStorageError = String(
                format: NSLocalizedString("将草稿保存到本机失败：%@", comment: "face draft persistence failed"),
                error.rinaUserMessage
            )
            return false
        }
    }

    /// Stops 即时预览 sending. The boards keep what they show.
    func releaseOutput() {
        liveSender?.cancel()
        liveOutput?.detach()
        liveOutput = nil
    }

    /// The pages now look at other boards. 即时预览 ends with the scope it
    /// was turned on for: nothing is sent, the boards it ran on keep their
    /// last frame, and the switch is off until it is turned on again.
    func scopeChanged() {
        releaseOutput()
        livePreview = false
    }

    /// Whether the 即时预览 switch shows on: it is sending, or the next edit
    /// would start it. Over an auto cycle or any other mode it shows off,
    /// and only turning it on by hand takes the boards.
    func isLivePreviewOn(connection: BoardConnection) -> Bool {
        guard livePreview, connection.arbiter.anyConnected(around: connection) else { return false }
        return liveOutput?.isCurrent == true || BoardRuntimeStore.showsPlainFaces(around: connection)
    }

    /// The person flipped the 即时预览 switch, on or off.
    func requestLivePreview(_ enabled: Bool, connection: BoardConnection, confirmations: ConfirmationPresenter?) {
        guard enabled else { return setLivePreview(false, connection: connection) }
        // Nothing to take the boards with: no question first, and the switch
        // stays off. The page's line says why (D-c).
        if connection.connectionState == .connected, draftFrame.litCount == 0,
           !BoardRuntimeStore.showsPlainFaces(around: connection) {
            livePreview = false
            return
        }
        // One stream to every board of the scope: it cannot be narrowed.
        confirmations.perform(.liveStream, on: .control, canLimit: false) { [self] in
            setLivePreview(true, connection: connection)
        }
    }

    /// The person flipped the 即时预览 switch. Turning it on over boards
    /// that do something else takes them now and shows them the draft;
    /// over plain faces it waits for the first edit, as it always has.
    func setLivePreview(_ enabled: Bool, connection: BoardConnection) {
        livePreview = enabled
        guard enabled else { return releaseOutput() }
        guard connection.connectionState == .connected,
              liveOutput?.isCurrent != true, !BoardRuntimeStore.showsPlainFaces(around: connection) else { return }
        // An empty draft is never pushed (A6): the switch stays off and the
        // boards keep what they do.
        guard draftFrame.litCount > 0 else {
            livePreview = false
            return
        }
        beginLiveOutput(connection: connection)
        submitLive(connection: connection)
    }
    func connectionChanged(generation: UUID? = nil) {
        clearSendConfirmation()
        hoveredLED = nil
        currentBoardGeneration = generation
        sentGeneration = nil
        adoptedGeneration = nil
        modeSynchronizedGeneration = nil
        releaseOutput()
    }

    /// The link on which RootTabView has resolved the board to Control mode
    /// and switched to this tab. Until then the preview does not follow the
    /// board: the mode is synchronized first, the preview after it.
    private var modeSynchronizedGeneration: UUID?

    func boardModeSynchronized(generation: UUID) {
        modeSynchronizedGeneration = generation
        // Wake a running refresh loop immediately: this is the moment
        // `boardIsInControlMode` can flip true without any status event.
        displayRefreshTrigger?.yield()
    }

    /// Only an explicit send, or an edit under 即时预览, puts the draft on a
    /// board: the first one it reaches owns it. Looking at another board
    /// keeps the draft, its undo history and its save target (M13).
    private func claimDraft(for connection: BoardConnection) {
        if let key = connection.boardKey { boardDidChange(to: key) }
    }

    func boardDidChange(to boardID: String) {
        guard draftBoardID == nil else { return }
        draftBoardID = boardID
        if userHasEdited { scheduleDraftSave() }
    }
    func wasSent(in connection: BoardConnection) -> Bool {
        sentGeneration == connection.connectionGeneration && !hasUnsentChanges
    }

    /// The draft is the picture the app read from the board on this
    /// connection and nothing has been sent or edited since: "来自面板".
    func isFromBoard(in connection: BoardConnection) -> Bool {
        adoptedGeneration == connection.connectionGeneration && !wasSent(in: connection) && !hasUnsentChanges
    }

    /// What the line under the draft preview says: "synced" only after a
    /// real send on this connection that the board's last read bears out.
    func syncStatus(connection: BoardConnection) -> PreviewSyncStatus {
        PreviewSyncStatus.forDraft(
            hasUnsentChanges: hasUnsentChanges,
            isConnected: connection.connectionState == .connected,
            wasSent: wasSent(in: connection),
            isFromBoard: isFromBoard(in: connection),
            boardShowsFace: BoardRuntimeStore.showsPlainFaces(around: connection),
            draft: draftFrame,
            boardFrame: connection.hasCurrentFrame ? connection.currentFrame : nil,
            readAt: connection.currentFrameReadAt)
    }

    /// A blank face is never sent: it would turn the board dark (A6).
    var canSend: Bool { draftFrame.litCount > 0 }

    func loadForEditing(_ request: FaceEditRequest) {
        loadForEditing(request.face)
        editingLocation = request.location
        editingBoardID = request.boardID
        editingBoardGeneration = request.boardGeneration
        editingExpectedBootId = request.expectedBootId
        editingExpectedGen = request.expectedGen
        // Protected faces are already forced non-overwritable by the
        // `SavedFace` overload above; a local-origin face is otherwise fully
        // overwritable in its own (local) library — only an explicit "edit
        // as copy" request (asCopy) forces a new identity.
        if request.asCopy {
            editingFaceCanOverwrite = false
        }
        scheduleDraftSave()
    }
    var saveName = "parts_face" { didSet { scheduleDraftSave() } }

    /// Why an empty draft is not sent (A6).
    /// The reason sits under the page's switch button when the state card
    /// has one (disabled by the same empty draft); the status line keeps it
    /// only where no such button states it, so it is written once.
    nonisolated static func statusShowsEmptyDraftReason(canSend: Bool, isConnected: Bool, stateCardHasSwitchButton: Bool) -> Bool {
        !canSend && isConnected && !stateCardHasSwitchButton
    }

    static let emptyDraftReason = String(localized: "草稿为空，不会发送：空白画面会让面板变暗。请先绘制表情或选择部件。")

    var errorMessage: String?
    var isSending = false
    /// A brief secondary caption shown once `send(connection:)`'s awaited
    /// `setFrame` call has actually returned success — never set on enqueue,
    /// and never set by the live-preview coalesced sender. Cleared a few
    /// seconds later so it never lingers as stale chrome.
    var sendConfirmationMessage: String?
    @ObservationIgnored private var sendConfirmationClearTask: Task<Void, Never>?

    // MARK: Resources

    let library: PartsLibrary?
    let loadError: String?
    private let draftStorage: DraftStorage

    var canSyncEyes: Bool { library != nil }

    init(bundle: Bundle = .main, draftStorage: DraftStorage = .shared) {
        self.draftStorage = draftStorage
        do {
            let library = try RinaResources.partsLibrary(bundle: bundle)
            self.library = library
            self.loadError = nil
            self.selectedCall = .defaultCall
            self.draftFrame = library.compose(call: .defaultCall)
            self.fromParts = true
        } catch {
            self.library = nil
            self.loadError = String(format: NSLocalizedString("无法加载部件库：%@", comment: "parts library load failed"),
                                    error.rinaUserMessage)
        }
        lastSentFrame = draftFrame
        liveSender = LatestValueSender(minInterval: 0) { [weak self] submission in
            await self?.sendLive(submission)
        }
    }

    private var snapshot: EditorSnapshot {
        EditorSnapshot(frame: draftFrame, fromParts: fromParts, call: selectedCall)
    }

    /// Steps back one hand edit, or — with none left since the last
    /// checkpoint — to the state before that checkpoint.
    func undo(connection: BoardConnection) {
        strokeIsOpen = false
        guard let previous = editHistory.popLast() ?? checkpointHistory.popLast() else { return }
        userHasEdited = true
        draftFrame = previous.frame
        fromParts = previous.fromParts
        selectedCall = previous.call
        pushLiveIfNeeded(connection: connection)
    }

    /// The finger that was drawing has lifted: the next stroke is a new step.
    func endStroke() { strokeIsOpen = false }

    /// A new draft identity (loaded, restored, adopted) starts a fresh history.
    private func resetUndoHistory() {
        checkpointHistory.removeAll()
        editHistory.removeAll()
        strokeIsOpen = false
    }

    private func recordEdit(_ before: EditorSnapshot) {
        clearSendConfirmation()
        strokeIsOpen = false
        editHistory.append(before)
        // Trim from index 1: element 0 is the checkpoint state, still needed
        // by the next checkpoint.
        if editHistory.count > Self.undoLimit { editHistory.remove(at: 1) }
    }

    /// - Parameter keepingEdits: `true` for a clear, whose undo brings the
    ///   erased drawing back and then keeps stepping through the edits that
    ///   drew it; `false` for a part choice, whose undo returns to the
    ///   previous part choice without the drawing on top of it.
    private func recordCheckpoint(keepingEdits: Bool) {
        clearSendConfirmation()
        strokeIsOpen = false
        if keepingEdits {
            checkpointHistory.append(contentsOf: editHistory)
            checkpointHistory.append(snapshot)
        } else {
            checkpointHistory.append(editHistory.first ?? snapshot)
        }
        editHistory.removeAll()
        if checkpointHistory.count > Self.undoLimit {
            checkpointHistory.removeFirst(checkpointHistory.count - Self.undoLimit)
        }
    }

    /// Turns eye-part mirroring on or off. Enabling it on a parts-composed
    /// draft selects the part mirrored from the **left** eye for the right
    /// one immediately, so the two are never left mismatched.
    func setSyncEyes(_ enabled: Bool, connection: BoardConnection) {
        guard syncEyes != enabled else { return }
        syncEyes = enabled
        guard enabled else { return }

        // A parts-composed draft syncs at the part level, which keeps
        // `fromParts` (and therefore the part rows) meaningful.
        if fromParts, let library,
           let mirrored = library.mirroredEyeId(selectedCall[.leye]),
           selectedCall[.reye] != mirrored {
            var call = selectedCall
            call[.reye] = mirrored
            applyCall(call, library: library, connection: connection)
        }
    }

    /// The LED mirrored across the face's vertical centre line, or nil when
    /// `led` lies on it. Every row is centred with an even length, so the
    /// mirrored position always exists.
    private func drawingMirror(of led: Int) -> Int? {
        guard mirrorDrawing, let position = MatrixGeometry.xy(ofLed: led),
              let mirrored = MatrixGeometry.ledIndex(x: MatrixGeometry.cols - 1 - position.x, y: position.y),
              mirrored != led else { return nil }
        return mirrored
    }

    // MARK: Direct LED editing (§16)

    /// A tap: flips one physically valid LED, whatever the brush is set to.
    /// Invalid positions never reach here — hit testing rejects them (§17).
    func toggle(led: Int, connection: BoardConnection) {
        recordEdit(snapshot)
        userHasEdited = true
        draftFrame.toggle(led)
        if let mirrored = drawingMirror(of: led) {
            // Mirror the resulting *state*, not another toggle, so repeated
            // edits can't desynchronise the two halves.
            draftFrame[mirrored] = draftFrame[led]
        }
        fromParts = false
        pushLiveIfNeeded(connection: connection)
    }

    /// One LED of a drag stroke: writes the current brush value to one
    /// physically valid LED. Invalid positions never reach here (§17).
    ///
    /// Returns whether the draft actually changed, so a stroke that runs over
    /// LEDs already in the brush's state neither pushes a redundant frame nor
    /// fires feedback for an edit that did not happen.
    @discardableResult
    func paint(led: Int, connection: BoardConnection) -> Bool {
        let on = brushOn
        // Mirror the brush *value*, not a toggle, so a stroke that crosses
        // the centre line can't desynchronise the two halves.
        let mirrored = drawingMirror(of: led)
        guard draftFrame[led] != on || mirrored.map({ draftFrame[$0] != on }) == true else { return false }

        // One undo step per stroke, recorded at its first real change;
        // `endStroke()` closes it when the finger lifts.
        if !strokeIsOpen {
            recordEdit(snapshot)
            strokeIsOpen = true
        }
        userHasEdited = true
        draftFrame[led] = on
        if let mirrored { draftFrame[mirrored] = on }
        fromParts = false
        pushLiveIfNeeded(connection: connection)
        return true
    }

    /// §18.4: all editable LEDs off.
    func clear(connection: BoardConnection) {
        var cleared = draftFrame
        cleared.clearAll()
        if snapshot != EditorSnapshot(frame: cleared, fromParts: false, call: selectedCall) {
            recordCheckpoint(keepingEdits: true)
        }
        userHasEdited = true
        draftFrame = cleared
        fromParts = false
        pushLiveIfNeeded(connection: connection)
    }

    func invert(connection: BoardConnection) {
        recordEdit(snapshot)
        userHasEdited = true
        draftFrame.invert()
        fromParts = false
        pushLiveIfNeeded(connection: connection)
    }

    // MARK: Face-part composition (§19, §48)

    func selectPart(group: PartGroup, id: String, connection: BoardConnection) {
        guard let library else { return }
        var call = selectedCall
        call[group] = id
        if syncEyes, group == .leye || group == .reye,
           let mirrored = library.mirroredEyeId(id) {
            call[group == .leye ? .reye : .leye] = mirrored
        }
        applyCall(call, library: library, connection: connection)
    }

    func randomizeParts(connection: BoardConnection) {
        guard let library else { return }
        var generator = SystemRandomNumberGenerator()
        let call = syncEyes
            ? library.randomSymmetricCall(using: &generator)
            : library.randomCall(using: &generator)
        applyCall(call, library: library, connection: connection)
    }

    func resetPartsToDefault(connection: BoardConnection) {
        guard let library else { return }
        applyCall(.defaultCall, library: library, connection: connection)
    }

    /// Every part-level change lands here, so each one is an undo checkpoint.
    private func applyCall(_ call: PartsCall, library: PartsLibrary, connection: BoardConnection) {
        let frame = library.compose(call: call)
        if snapshot != EditorSnapshot(frame: frame, fromParts: true, call: call) {
            recordCheckpoint(keepingEdits: false)
        }
        userHasEdited = true
        selectedCall = call
        draftFrame = frame
        fromParts = true
        pushLiveIfNeeded(connection: connection)
    }

    /// The variant currently selected in a part row, as a display index.
    func selectedIndex(in group: PartGroup) -> Int {
        library?.displayIndex(of: selectedCall[group], in: group) ?? 0
    }

    // MARK: Sending (§18.1)

    func send(connection: BoardConnection) async {
        guard connection.connectionState == .connected else {
            errorMessage = NSLocalizedString("设备未连接", comment: "not connected")
            return
        }
        guard canSend else { return }
        claimDraft(for: connection)
        clearSendConfirmation()
        isSending = true
        defer { isSending = false }
        let frame = draftFrame
        let output = connection.arbiter.begin(.manual, by: .user, around: connection)
        // The boards keep the face, and the lease it was sent under.
        defer { output.detach() }
        do {
            try await output.send(frame, playback: .idle, reason: "custom_face_send")
            lastSentFrame = frame
            sentGeneration = connection.connectionGeneration
            errorMessage = nil
            // Only claim "已发送" for the frame that was actually sent — a
            // draft edit during the round trip already called
            // `clearSendConfirmation()`, and showing it here would resurrect
            // a stale confirmation alongside the still-unsent "未发送" state.
            if draftFrame == frame { showSendConfirmation() }
        } catch is CancellationError {
        } catch {
            errorMessage = String(format: NSLocalizedString("发送失败：%@", comment: "frame send failed"),
                                  error.rinaUserMessage)
        }
    }

    /// The caption only describes the send that just succeeded: any edit,
    /// a new send attempt or a connection change retires it at once.
    private func clearSendConfirmation() {
        sendConfirmationClearTask?.cancel()
        sendConfirmationClearTask = nil
        sendConfirmationMessage = nil
    }

    private func showSendConfirmation() {
        sendConfirmationMessage = NSLocalizedString("表情已发送", comment: "secondary caption shown once the board confirms a face send")
        sendConfirmationClearTask?.cancel()
        sendConfirmationClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.sendConfirmationMessage = nil
        }
    }

    /// An edit reaches the boards only under the grant 即时预览 holds. With
    /// the switch on and the boards showing plain faces, the edit itself is
    /// the person asking for them; over anything else the frame is dropped
    /// and only the draft changes.
    private func pushLiveIfNeeded(connection: BoardConnection) {
        guard livePreview, connection.arbiter.anyConnected(around: connection) else { return }
        // A blank face is never pushed: the last one stays, and the page's
        // line says why nothing is sent (D-c).
        guard draftFrame.litCount > 0 else { return }
        // A member that dropped and came back is not in the stream again by
        // itself: while some board of the scope is outside it and every
        // connected board shows a plain face, the stream is rebuilt over them.
        if liveOutput?.isWhole != true, BoardRuntimeStore.showsPlainFaces(around: connection) {
            beginLiveOutput(connection: connection)
        } else if liveOutput?.isCurrent != true {
            return
        }
        submitLive(connection: connection)
    }

    private func beginLiveOutput(connection: BoardConnection) {
        liveOutput?.detach()
        var started: OutputGroup?
        let output = connection.arbiter.begin(.manual, by: .user, around: connection,
                                              continuing: true) { [weak self] _ in
            guard let self, self.liveOutput === started else { return }
            self.releaseOutput()
        }
        started = output
        liveOutput = output
    }

    private func submitLive(connection: BoardConnection) {
        guard let output = liveOutput else { return }
        claimDraft(for: connection)
        liveSender?.submit(LiveFrameSubmission(frame: draftFrame, owner: draftBoardID, output: output,
                                               generation: connection.connectionGeneration,
                                               connection: connection))
    }

    /// Drains one coalesced live edit. Re-validates everything at send time —
    /// the boards' output grant and the draft's owner — because an in-flight
    /// send is never cancelled by a newer edit and time may have passed
    /// since `pushLiveIfNeeded` captured this value.
    private func sendLive(_ s: LiveFrameSubmission) async {
        let connection = s.connection
        guard s.output.isCurrent, draftBoardID == s.owner else { return }
        let signpostState = RinaPerf.signposter.beginInterval("ControlLiveSend")
        defer { RinaPerf.signposter.endInterval("ControlLiveSend", signpostState) }
        do {
            try await s.output.send(s.frame, playback: .idle, reason: "custom_live_send")
            guard draftBoardID == s.owner, connection.connectionGeneration == s.generation else { return }
            lastSentFrame = s.frame
            sentGeneration = connection.connectionGeneration
            errorMessage = nil
        } catch is CancellationError {
        } catch RatePumpError.dropped {
            // Evicted from the frame pump by other traffic; `hasUnsentChanges`
            // stays true, and the next edit or Send resends the draft.
        } catch {
            errorMessage = String(
                format: NSLocalizedString("实时同步失败：%@", comment: "live face sync failed"),
                error.rinaUserMessage
            )
        }
    }

    // MARK: Apple Pencil hover

    /// The LED to hover with `led` while drawing is mirrored — the one an
    /// edit there would also change.
    func pencilHoverMirror(of led: Int) -> Int? {
        drawingMirror(of: led)
    }

    /// The LED an Apple Pencil hovers over on the editor, or `nil` once it
    /// hovers over none. The preview already draws it at half brightness; with
    /// 即时预览 on, the board shows the same LED at half brightness too (and
    /// its mirror, while the drawing 镜像 is on), and loses it the
    /// moment the pencil leaves.
    func pencilHover(led: Int?, connection: BoardConnection) {
        hoveredLED = led
        syncBoardHint(connection: connection)
    }

    /// Re-decides what the board should show for the current hover. Called on
    /// every hover change, and by the editor whenever 即时预览, the board's
    /// output owner or the active board changes, so a pencil held still never
    /// leaves a stale hint behind.
    func syncBoardHint(connection: BoardConnection) {
        var target = hoveredLED.map { HintTarget(led: $0, mirror: pencilHoverMirror(of: $0)) }
        if target != nil, !(isLivePreviewOn(connection: connection)
                            // Not over another feature's output (a scroll, a
                            // performance) that the board is showing instead.
                            && (connection.output.source ?? .manual) == .manual) {
            target = nil
        }
        let boards = ([connection] + connection.arbiter.peers(of: connection))
            .filter { $0.connectionState == .connected }

        // A board the hint is on that left the scope: put it out explicitly,
        // since nothing sends to it any more. A board on a new link starts
        // clear: the board drops a hint with its client.
        for (key, hint) in boardHints where !boards.contains(where: {
            ObjectIdentifier($0) == key && $0.connectionGeneration == hint.generation
        }) {
            hint.sender.cancel()
            boardHints[key] = nil
            if let previous = hint.connection, hint.shown != nil || hint.uncertain,
               previous.connectionState == .connected, previous.connectionGeneration == hint.generation,
               !hintUnsupportedGenerations.contains(hint.generation) {
                Task { _ = try? await previous.command(.setHintLED(led: nil)) }
            }
        }

        for board in boards where !hintUnsupportedGenerations.contains(board.connectionGeneration) {
            let key = ObjectIdentifier(board)
            let hint = boardHints[key] ?? BoardHint(
                connection: board,
                sender: LatestValueSender(minInterval: 0) { [weak self] in await self?.sendHint($0) })
            boardHints[key] = hint
            guard target != hint.shown || hint.uncertain else { continue }
            hint.shown = target
            hint.uncertain = false
            hint.sender.submit(HintSubmission(target: target, generation: hint.generation, connection: board))
        }
    }

    private func sendHint(_ s: HintSubmission) async {
        let connection = s.connection
        guard connection.connectionState == .connected,
              connection.connectionGeneration == s.generation,
              !hintUnsupportedGenerations.contains(s.generation) else { return }
        let record = { [weak self] in
            self?.boardHints[ObjectIdentifier(connection)].flatMap { $0.generation == s.generation ? $0 : nil }
        }
        do {
            _ = try await connection.command(.setHintLED(led: s.target?.led, mirror: s.target?.mirror))
        } catch let error as RinaLinkError where error.code == 400 && error.error.hasPrefix("unknown command") {
            // Firmware without the hint LED: it lit nothing, and the hover is
            // a courtesy never worth an alert. Stop asking this link.
            hintUnsupportedGenerations.insert(s.generation)
            record()?.shown = nil
        } catch {
            // Timed out or lost on the way: the board may or may not show it.
            // Leave the record alone and make the next change go out anyway.
            record()?.uncertain = true
        }
    }

    // MARK: Saves hand-off (§11)

    /// Saves the draft itself; does not send a frame first and does not alter
    /// `lastSentFrame`. Saving a library entry is not displaying that entry.
    ///
    /// `asNew` allocates a durable new UUID while retaining the editor's
    /// previous overwrite target until a matching board readback succeeds.
    @discardableResult
    func saveEditedFace(name: String, asNew: Bool, to location: FaceLibraryLocation,
                        library: FaceLibraryModel, connection: BoardConnection,
                        expectedBoard: BoardFaceSaveSource? = nil) async -> Bool {
        do {
            if try await MultiBoardFaceSaveCoordinator.hasRetainedOperation(in: draftStorage) {
                library.errorMessage = NSLocalizedString("请先查看上次多面板保存的结果并完成核对", comment: "retained multi-board result blocks new single operation")
                return false
            }
        } catch {
            library.errorMessage = error.rinaUserMessage
            return false
        }
        guard location == .board, connection.connectionState == .connected else {
            library.errorMessage = NSLocalizedString("请连接面板后保存；未提交草稿会保留在本机", comment: "saved library requires connected board")
            return false
        }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.utf8.count <= 64 else {
            library.errorMessage = NSLocalizedString("名称不能为空，且不能超过 64 个 UTF-8 字节", comment: "face name validation")
            return false
        }
        if location == .board, let expectedBoard {
            guard FaceLibraryModel.sameBoard(sourceBoardID: expectedBoard.boardID,
                                              sourceGeneration: expectedBoard.generation,
                                              currentBoardID: connection.boardKey,
                                              currentGeneration: connection.connectionGeneration) else {
                library.errorMessage = NSLocalizedString("面板已更换，请重新选择表情", comment: "saved face belongs to another board")
                return false
            }
        }
        if connection.supportsConditionalFaceWrites && connection.currentFacesGeneration == nil {
            guard await library.reload(connection: connection) else { return false }
        }
        let beforeFrame = draftFrame
        let beforeParts = fromParts
        let beforeCall = selectedCall
        let beforeID = editingFaceId
        let beforeLocation = editingLocation
        let beforeBoardID = editingBoardID
        let beforeDraftBoardID = draftBoardID
        let beforeGeneration = editingBoardGeneration
        let replacingID = !asNew && editingFaceCanOverwrite && editingLocation == location
            ? editingFaceId : nil
        if let replacingID, let baseline = editingBaseline,
           let renamed = library.confirmedRenameBaseline(id: replacingID, from: baseline) {
            editingBaseline = renamed
            editingExpectedBootId = library.boardBootId
            editingExpectedGen = library.boardFacesGen
        }
        let pureParts = draftIsPureParts
        var payload = FaceUpsertPayload(
            id: replacingID ?? ("user_" + UUID().uuidString.lowercased()),
            name: clean,
            type: (pureParts ? SavedFace.Kind.parts : .custom).rawValue,
            frameHex: draftFrame.hex94,
            call: pureParts ? SavedFace.CallIds(leye: selectedCall.leye, reye: selectedCall.reye,
                                               mouth: selectedCall.mouth, cheek: selectedCall.cheek) : nil,
            expect: replacingID != nil ? editingBaseline : nil
        )
        let destination = BoardFaceSaveSource(boardID: connection.boardKey,
                                              generation: connection.connectionGeneration,
                                              expectedBootId: connection.bootId,
                                              expectedGen: connection.currentFacesGeneration)
        let result: FaceLibraryModel.SaveOutcome
        let wasReconciling = pendingBoardSave != nil
        if var pending = pendingBoardSave {
            guard FaceLibraryModel.sameBoard(sourceBoardID: pending.source.boardID,
                                              sourceGeneration: pending.source.generation,
                                              currentBoardID: connection.boardKey,
                                              currentGeneration: connection.connectionGeneration) else {
                library.errorMessage = NSLocalizedString("结果待确认：请连接原面板核对", comment: "pending face save belongs to another board")
                return false
            }
            guard await library.reload(connection: connection) else { return false }
            if library.matchesSavedPayload(pending.payload, expectedOrder: pending.expectedOrder) {
                result = .saved(id: pending.payload.id)
            } else if library.face(id: pending.payload.id ?? "", in: .board) != nil {
                pendingBoardSave = nil
                await persistDraft()
                library.errorMessage = NSLocalizedString("此表情已在别处被修改：请重新载入后再保存", comment: "pending save conflicts")
                return false
            } else if pending.createOnly && connection.supportsConditionalFaceWrites {
                // Absence was just confirmed. The firmware atomically checks both
                // this version and createOnly before reusing the original UUID.
                guard connection.connectionState == .connected,
                      FaceLibraryModel.sameBoard(sourceBoardID: pending.source.boardID,
                                                  sourceGeneration: pending.source.generation,
                                                  currentBoardID: connection.boardKey,
                                                  currentGeneration: connection.connectionGeneration) else { return false }
                pending.source = BoardFaceSaveSource(boardID: connection.boardKey,
                                                       generation: connection.connectionGeneration,
                                                       expectedBootId: connection.bootId,
                                                       expectedGen: connection.currentFacesGeneration)
                pending.expectedOrder = (library.faceDocument.faces.map(\.order).max() ?? 0) + 1
                pendingBoardSave = pending
                guard await persistDraft() else { return false }
                result = await library.save(pending.payload, source: pending.source,
                                            createOnly: true, connection: connection)
            } else {
                library.errorMessage = NSLocalizedString("结果待确认：此固件无法安全重试，请刷新或升级固件", comment: "pending face needs conditional firmware")
                return false
            }
            payload = pending.payload
        } else {
            let source = replacingID != nil ? (boardFaceSaveSource ?? destination) : destination
            let expectedOrder = library.face(id: payload.id ?? "", in: .board)?.order
                ?? (library.boardGeneration == connection.connectionGeneration
                    ? (library.faceDocument.faces.map(\.order).max() ?? 0) + 1 : nil)
            pendingBoardSave = PendingBoardSave(payload: payload, source: source,
                                                createOnly: replacingID == nil, expectedOrder: expectedOrder)
            draftSaveTask?.cancel()
            // A durable identity must precede the first byte sent to the board.
            guard await persistDraft() else {
                pendingBoardSave = nil
                library.errorMessage = draftStorageError
                return false
            }
            result = await library.save(payload, source: source,
                                        createOnly: replacingID == nil, connection: connection)
        }
        guard case .saved(let savedID) = result else {
            if case .failed = result { pendingBoardSave = nil; await persistDraft() }
            return false
        }
        pendingBoardSave = nil
        if wasReconciling && (payload.name != clean || payload.frameHex != beforeFrame.hex94) {
            await persistDraft()
            library.errorMessage = NSLocalizedString("上次保存已核对；当前编辑尚未保存，请再次保存", comment: "old save confirmed current edits unsaved")
            return false
        }

        // Saving may finish after an explicit board switch or a new edit in
        // another view. The file was saved, but must not relabel that new draft.
        guard draftFrame.hex94 == payload.frameHex,
              draftFrame == beforeFrame, fromParts == beforeParts,
              selectedCall == beforeCall, editingFaceId == beforeID,
              editingLocation == beforeLocation, editingBoardID == beforeBoardID,
              draftBoardID == beforeDraftBoardID, editingBoardGeneration == beforeGeneration else {
            await persistDraft()
            return true
        }
        // `.saved(id: nil)` keeps the old `didSave` semantics: the editor's
        // target (id/location/board/overwrite) is left exactly as it was,
        // only `saveName` follows the save.
        if let savedID {
            editingFaceId = savedID
            editingLocation = location
            editingBoardID = location == .board ? destination.boardID : nil
            editingBoardGeneration = location == .board ? destination.generation : nil
            editingFaceCanOverwrite = true
        }
        editingBaseline = FaceExpectation(name: payload.name, frameHex: payload.frameHex)
        editingExpectedBootId = connection.bootId
        editingExpectedGen = connection.currentFacesGeneration
        saveName = payload.name
        draftSaveTask?.cancel()
        await persistDraft()
        return true
    }

    /// The canvas is exactly the selected parts, with no hand-drawn pixels.
    /// The board still decides how the face is stored (`canonicalizeSavedFaces`).
    private var draftIsPureParts: Bool {
        fromParts && library?.compose(call: selectedCall) == draftFrame
    }

    func multiBoardSaveSnapshot(asNew: Bool, originBoardID: String?, using faceLibrary: FaceLibraryModel? = nil) -> MultiBoardFaceSaveSnapshot {
        let pure = draftIsPureParts
        let overwrite = !asNew && editingFaceCanOverwrite && editingLocation == .board ? editingFaceId : nil
        var baseline = editingBaseline
        var source = overwrite != nil ? boardFaceSaveSource : nil
        if let overwrite, let original = baseline,
           let renamed = faceLibrary?.confirmedRenameBaseline(id: overwrite, from: original) {
            baseline = renamed
            source?.expectedBootId = faceLibrary?.boardBootId
            source?.expectedGen = faceLibrary?.boardFacesGen
        }
        return MultiBoardFaceSaveSnapshot(frameHex: draftFrame.hex94, type: pure ? "parts" : "custom",
                                           call: pure ? .init(leye: selectedCall.leye, reye: selectedCall.reye,
                                                              mouth: selectedCall.mouth, cheek: selectedCall.cheek) : nil,
                                           originBoardID: originBoardID, editingFaceID: editingFaceId,
                                           overwriteID: overwrite, overwriteSource: source,
                                           expectation: overwrite != nil ? baseline : nil)
    }

    /// Only the origin board's editor can adopt its own confirmed result.
    /// Remote-only saves never change its overwrite target or conflict baseline.
    @discardableResult
    func adoptMultiBoardSave(_ operation: MultiBoardFaceSaveCoordinator.Operation,
                             connection: BoardConnection) async -> Bool {
        let pure = draftIsPureParts
        let currentCall: SavedFace.CallIds? = pure ? .init(leye: selectedCall.leye, reye: selectedCall.reye,
                                                           mouth: selectedCall.mouth, cheek: selectedCall.cheek) : nil
        guard operation.snapshot.originBoardID == connection.boardKey,
              saveName == operation.name,
              (pure ? "parts" : "custom") == operation.snapshot.type,
              currentCall == operation.snapshot.call,
              draftFrame.hex94 == operation.snapshot.frameHex,
              editingFaceId == operation.snapshot.editingFaceID,
              let confirmed = operation.targets.first(where: { $0.id == connection.boardKey && $0.status == .confirmed }),
              confirmed.generation == connection.connectionGeneration,
              confirmed.carrier == connection.carrierGeneration else { return false }
        saveName = operation.name
        didSave(as: confirmed.payload.id, on: BoardFaceSaveSource(boardID: confirmed.id,
                                                                  generation: confirmed.generation,
                                                                  expectedBootId: connection.bootId,
                                                                  expectedGen: connection.currentFacesGeneration))
        draftSaveTask?.cancel()
        await persistDraft()
        return true
    }

    func upsertPayload(using library: FaceLibraryModel) -> FaceUpsertPayload {
        // A newly-created face belongs to the board that is current now. An
        // existing face keeps its original source so `save` can reject a
        // different board instead of overwriting a coincidentally equal id.
        if editingFaceId == nil {
            editingBoardID = draftBoardID
            editingBoardGeneration = currentBoardGeneration
        }
        // This always builds a *board* upsert payload, so an id loaded from
        // the local library (whose `editingFaceCanOverwrite` now correctly
        // describes overwriting it in its own local origin, per C.1) must
        // never be forwarded as a board face id to overwrite — only an id
        // whose origin is actually the board is safe to reuse here.
        let canOverwrite = editingFaceCanOverwrite && editingLocation == .board
        return library.boardUpsertPayload(editingFaceId: editingFaceId,
                                          canOverwrite: canOverwrite,
                                          name: saveName, frame: draftFrame,
                                          fromParts: fromParts, call: selectedCall,
                                          expect: canOverwrite && editingFaceId != nil ? editingBaseline : nil)
    }

    /// Pulls a saved face into the editor (Control Center → Control tab).
    func loadForEditing(_ face: SavedFace) {
        guard let frame = face.packedFrame else {
            errorMessage = NSLocalizedString("此表情的帧数据无效", comment: "saved face has invalid frame data")
            return
        }
        draftFrame = frame
        sentGeneration = nil
        userHasEdited = true
        editingFaceId = face.id
        editingExpectedBootId = nil
        editingExpectedGen = nil
        editingBaseline = FaceExpectation(name: face.name, frameHex: frame.hex94)
        editingLocation = .board
        editingBoardID = draftBoardID
        editingBoardGeneration = currentBoardGeneration
        editingFaceCanOverwrite = face.type != .default
            && face.locked != true
            && face.editable != false
        saveName = face.name
        if face.type == .parts, let call = face.call {
            selectedCall = PartsCall(
                leye: call.leye ?? PartsCall.defaultCall.leye,
                reye: call.reye ?? PartsCall.defaultCall.reye,
                mouth: call.mouth ?? PartsCall.defaultCall.mouth,
                cheek: call.cheek ?? PartsCall.defaultCall.cheek
            )
            fromParts = true
        } else {
            fromParts = false
        }
        resetUndoHistory()
    }

    func startNewFace() {
        editingExpectedBootId = nil
        editingExpectedGen = nil
        editingFaceId = nil
        editingBaseline = nil
        editingBoardID = nil
        editingBoardGeneration = nil
        editingFaceCanOverwrite = false
        saveName = "parts_face"
    }

    /// After a successful library save, keep tracking whatever id the board
    /// assigned. The undo history survives: saving is not an edit.
    ///
    /// Deliberately does **not** touch `lastSentFrame`: saving a face to the
    /// board's library is a different operation from transmitting the frame to
    /// the board's display, so a save must never clear the "unsent" badge on a
    /// frame that was never sent (§37).
    func didSave(as id: String?, on destination: BoardFaceSaveSource) {
        if let id {
            editingFaceId = id
            editingLocation = .board
            editingBoardID = destination.boardID
            editingBoardGeneration = destination.generation
            editingFaceCanOverwrite = true
        }
        editingBaseline = FaceExpectation(name: saveName, frameHex: draftFrame.hex94)
        editingExpectedBootId = destination.expectedBootId
        editingExpectedGen = destination.expectedGen
    }

    // MARK: Board display synchronization

    /// A local edit or output handoff during the read makes that response
    /// obsolete — see the guards below and `adoptBoardFrameIfUntouched`.
    ///
    /// This preview only mirrors a board in Control mode. Text, lip-sync,
    /// performance and video frames belong to their own tabs' previews.
    ///
    /// Runs inline in the caller's own task — never wrapped in a detached
    /// `Task {}` — so cancelling that caller (e.g. `.task(id:)` tearing down
    /// when the app backgrounds) cancels the wire request the normal way,
    /// and the post-fetch guard below still runs: a reply that lands after
    /// teardown is ignored rather than clobbering the draft.
    ///
    /// Deliberately *not* single-flighted across callers: the event-driven
    /// loop, the legacy poll, and `BoardSyncCoordinator`'s direct call each
    /// call this independently, with no coordination between them. The loop
    /// serialises its own fetches (one `AsyncStream` consumer that awaits
    /// each fetch before pulling the next trigger, coalescing a burst via
    /// `.bufferingNewest(1)` — see `runEventDrivenDisplayRefreshLoop`) and
    /// the legacy poll runs in that same task before the loop ever starts
    /// (see `runDisplayRefreshLoop`), so neither can race itself or the
    /// other. A loop fetch racing `BoardSyncCoordinator`'s direct call is the
    /// same harmless overlap the pre-PR-12 200 ms poll always allowed: a
    /// redundant or stale `getFrame()` lands as a no-op rather than a
    /// correctness risk (see the stale-adopt window note on
    /// `runEventDrivenDisplayRefreshLoop`).
    func refreshBoardDisplay(connection: BoardConnection) async {
        guard connection.connectionState == .connected, !hasUnsentChanges, !isSending,
              boardIsInControlMode(connection) else { return }
        let before = snapshot
        do {
            let frame = try await connection.getFrame()
            guard !Task.isCancelled, snapshot == before, !hasUnsentChanges, !isSending,
                  boardIsInControlMode(connection) else { return }
            adoptBoardFrameIfUntouched(frame)
        } catch {
            // A missed preview sample is retried by the next polling tick.
        }
    }

    private func boardIsInControlMode(_ connection: BoardConnection) -> Bool {
        guard modeSynchronizedGeneration == connection.connectionGeneration,
              let status = connection.status else { return false }
        return BoardResumeMode.resolve(status: status, preview: connection.preview) == .control
    }

    // MARK: Event-driven refresh (perf PR-12)
    //
    // Firmware broadcasts EV_STATUS with a bumped `v`/`version` to every
    // connected client (including the sender) whenever the board's display
    // changes in Control mode, so a status-version change is treated as "the
    // frame is stale, fetch it" instead of polling on a fixed clock. A 1 Hz
    // reconciliation tick is kept as a fallback for anything that changes the
    // board without a version bump reaching us, and older firmware that never
    // reports a version keeps the previous 200 ms poll verbatim.

    /// Injectable timings so tests can shrink the reconciliation interval
    /// instead of waiting on real wall-clock seconds. Production code never
    /// overrides this.
    struct RefreshTiming {
        var reconciliationInterval: Duration = .seconds(1)
        var legacyPollInterval: Duration = .milliseconds(200)
    }

    // `refreshTiming` is an internal mutable seam whose only consumer is the
    // test suite; it is not mutated in production, so it is not writable (or
    // visible to `@testable` mutation) outside DEBUG builds.
    #if DEBUG
    @ObservationIgnored var refreshTiming = RefreshTiming()
    #else
    @ObservationIgnored private let refreshTiming = RefreshTiming()
    #endif
    /// Set while the event-driven loop below is running, so an out-of-band
    /// mode flip (`boardModeSynchronized`) can wake it immediately instead of
    /// waiting for the next version bump or reconciliation tick. Guarded by
    /// `displayRefreshRunToken` so a loop that is cancelled and unwinding
    /// (e.g. `.task(id:)` restarting) can never clear a newer loop's trigger.
    @ObservationIgnored private var displayRefreshTrigger: AsyncStream<Void>.Continuation?
    @ObservationIgnored private var displayRefreshRunToken: UUID?

    private static func statusVersion(_ connection: BoardConnection) -> Int? {
        connection.status?.v ?? connection.status?.version
    }

    /// Drives `refreshBoardDisplay(connection:)` for as long as the caller
    /// keeps awaiting it (§lifetime unchanged: `ControlView` only awaits this
    /// while connected and the scene is active, and cancels it otherwise).
    ///
    /// A board whose status has no version yet (the setup GET_STATUS read
    /// timed out, or genuinely old firmware) polls every `legacyPollInterval`
    /// until either a version appears — at which point this switches to the
    /// event-driven loop below without ever running both at once — or the
    /// caller cancels.
    func runDisplayRefreshLoop(connection: BoardConnection) async {
        if Self.statusVersion(connection) == nil {
            guard await legacyPollUntilVersionAppears(connection: connection) else { return }
        }
        await runEventDrivenDisplayRefreshLoop(connection: connection)
    }

    /// Polls at `legacyPollInterval` while the board's status carries no
    /// version. Returns `true` the moment a version appears (so the caller
    /// can switch to the event-driven loop), or `false` if cancelled first.
    private func legacyPollUntilVersionAppears(connection: BoardConnection) async -> Bool {
        while !Task.isCancelled {
            if Self.statusVersion(connection) != nil { return true }
            await refreshBoardDisplay(connection: connection)
            do { try await Task.sleep(for: refreshTiming.legacyPollInterval) }
            catch { return false }
        }
        return false
    }

    /// Replaces the fixed 200 ms poll with an event-driven refresh: a status
    /// version change or a control-mode transition triggers an immediate
    /// fetch, backed by a 1 Hz reconciliation fallback and one fetch right on
    /// entry. This loop serialises itself — the consumer below awaits each
    /// `refreshBoardDisplay` before pulling the next trigger — and the
    /// trigger channel's `.bufferingNewest(1)` policy coalesces a burst that
    /// arrives while a fetch is in flight into exactly one more fetch
    /// afterward. It does not coordinate with other callers of
    /// `refreshBoardDisplay` (e.g. `BoardSyncCoordinator`'s direct call); see
    /// that function's doc comment for why.
    ///
    /// That lack of coordination widens (but does not introduce) a stale-adopt
    /// window: draft mirrors `F0`; this loop issues a fetch that will read
    /// `F1`; the board flips back to `F0`; `BoardSyncCoordinator`'s fetch
    /// reads that `F0` and lands first as a same-frame no-op, so `snapshot ==
    /// before` still holds when this loop's fetch lands with the now-stale
    /// `F1`, and it gets adopted. Pre-PR-12, the 200 ms poll made the same
    /// race self-heal within ≤200 ms; the 1 Hz reconciliation tick now heals
    /// it within ≤1 s instead — still comfortably inside INV-4's 3 s
    /// convergence budget (`docs/STRESS_TEST_DUAL_BOARD_PLAN_ZH.md`). It can
    /// never touch undo history or `editingFaceId`, because every path that
    /// would (a real edit, a save, loading a face) sets `userHasEdited` first,
    /// and `adoptBoardFrameIfUntouched` refuses once that's set. This is
    /// accepted, expected behavior — not a bug to rediscover.
    private func runEventDrivenDisplayRefreshLoop(connection: BoardConnection) async {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let token = UUID()
        displayRefreshRunToken = token
        displayRefreshTrigger = continuation
        defer {
            // Only retract this run's own trigger: a `.task(id:)` restart can
            // start a newer run before this one finishes unwinding.
            if displayRefreshRunToken == token {
                displayRefreshRunToken = nil
                displayRefreshTrigger = nil
            }
            continuation.finish()
        }
        continuation.yield() // immediate refresh on entry (page appear / connect / active / mode sync)

        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor [weak self] in
                guard let self else { return }
                var lastVersion = Self.statusVersion(connection)
                var wasInControlMode = self.boardIsInControlMode(connection)
                for await event in connection.events() {
                    if Task.isCancelled { return }
                    guard case .status = event else { continue }
                    let currentVersion = Self.statusVersion(connection)
                    let isInControlMode = self.boardIsInControlMode(connection)
                    if currentVersion != lastVersion || (isInControlMode && !wasInControlMode) {
                        continuation.yield()
                    }
                    lastVersion = currentVersion
                    wasInControlMode = isInControlMode
                }
            }
            group.addTask { @MainActor [weak self] in
                guard let self else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: self.refreshTiming.reconciliationInterval) }
                    catch { return }
                    continuation.yield()
                }
            }
            group.addTask { @MainActor [weak self] in
                guard let self else { return }
                for await _ in stream {
                    if Task.isCancelled { return }
                    await self.refreshBoardDisplay(connection: connection)
                }
            }
        }
    }

    /// Populate only a never-edited editor from the board. A sent draft, or a
    /// restored one the user had edited, remains user-owned even when it has
    /// no unsent changes: the board may be showing text, automatic faces, or
    /// another producer's frame.
    func adoptBoardFrameIfUntouched(_ frame: PackedFrame) {
        guard !userHasEdited, !hasUnsentChanges else { return }
        let changed = draftFrame != frame
        if changed {
            draftFrame = frame
            lastSentFrame = frame
            editingFaceId = nil
            editingBaseline = nil
            editingBoardID = nil
            editingBoardGeneration = nil
            editingFaceCanOverwrite = false
            resetUndoHistory()
        }
        // The draft is the board's own picture, read on this connection: it
        // is labelled "来自面板", not counted as sent (D-i).
        adoptedGeneration = currentBoardGeneration
        if !fromParts || library?.compose(call: selectedCall) != frame {
            if let call = library?.matchingCall(for: frame) {
                selectedCall = call
                fromParts = true
            } else {
                fromParts = false
            }
        }
    }
}
