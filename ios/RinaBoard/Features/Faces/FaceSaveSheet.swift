import SwiftUI
import RinaCore

// One compact sheet for 表情 > 保存: the name, the board choice (only with
// several connected boards), one 保存 button and the per-board results all
// live in the same presentation, so nothing dismisses and presents again.

/// Everything the sheet needs, frozen when it opens: a reconnect, a board
/// switch or a board that connects later can never redirect an open save.
@MainActor
struct FaceSavePresentation: Identifiable {
    let id = UUID()
    let title: String
    let initialName: String
    let frame: PackedFrame
    let faceID: String?
    let boardSource: BoardFaceSaveSource?
    let connection: BoardConnection
    let destinations: [FrozenFaceSaveDestination]
    let originID: String?
    /// The edited face can be replaced on its own board (or saved as a copy).
    let offersOverwrite: Bool
    /// Finishing a single-board save a previous run left unconfirmed.
    let isReconciling: Bool
    let snapshotNew: MultiBoardFaceSaveSnapshot?
    let snapshotOverwrite: MultiBoardFaceSaveSnapshot?
    /// The multi-board coordinator carries the save (journal, per-board
    /// results); otherwise the active board saves directly.
    let usesCoordinator: Bool
    /// A retained multi-board result is shown instead of a new save.
    let opensInResults: Bool
    /// A single-board form is closed by a reconnect; the coordinator form and
    /// the retained results survive it.
    var closesOnReconnect: Bool { !usesCoordinator && !opensInResults }

    static func make(model: ControlViewModel, faceLibrary: FaceLibraryModel,
                     multiSave: MultiBoardFaceSaveCoordinator, sessions: BoardSessionStore,
                     connection: BoardConnection, pendingName: String? = nil) -> FaceSavePresentation {
        let inventory = FrozenFaceSaveDestination.connected(in: sessions)
        let isConnected = connection.connectionState == .connected
        let reconciling = pendingName != nil
        let retained = multiSave.hasRetainedResult
        let offers = !reconciling && !retained && model.offersOverwrite(on: connection)
            && !(model.editingLocation == .board && !isConnected)
        let coordinator = !reconciling && !retained
            && FaceSaveDestinationSelection.requiresPicker(inventory, activeConnection: connection)
        let originID = connection.boardKey ?? model.draftBoardID
        let title: String
        if coordinator, inventory.count > 1 {
            title = NSLocalizedString("保存表情", comment: "save sheet title")
        } else {
            title = String(format: NSLocalizedString("保存到%@", comment: "save alert title naming its destination"),
                           coordinator ? (inventory.first?.name ?? "") : FaceLibraryLocation.board.title)
        }
        return FaceSavePresentation(
            title: title, initialName: pendingName ?? model.saveName, frame: model.draftFrame,
            faceID: model.editingFaceId,
            boardSource: BoardFaceSaveSource(boardID: connection.boardKey, generation: connection.connectionGeneration),
            connection: connection, destinations: inventory, originID: originID,
            offersOverwrite: offers, isReconciling: reconciling,
            snapshotNew: coordinator ? model.multiBoardSaveSnapshot(asNew: true, originBoardID: originID, using: faceLibrary) : nil,
            snapshotOverwrite: coordinator && offers
                ? model.multiBoardSaveSnapshot(asNew: false, originBoardID: originID, using: faceLibrary) : nil,
            usesCoordinator: coordinator, opensInResults: retained)
    }
}

/// The editable part of the sheet, kept free of SwiftUI so its rules are
/// testable.
@MainActor
struct FaceSaveForm {
    var name: String
    var asNew: Bool
    private(set) var selection: FaceSaveDestinationSelection
    let destinations: [FrozenFaceSaveDestination]
    let offersOverwrite: Bool
    let originID: String?
    let needsBoard: Bool

    init(presentation p: FaceSavePresentation) {
        name = p.initialName
        // Replacing the original is a deliberate choice; a copy is the default.
        asNew = !p.isReconciling
        destinations = p.destinations
        offersOverwrite = p.offersOverwrite
        originID = p.originID
        needsBoard = p.usesCoordinator
        selection = FaceSaveDestinationSelection(destinations: p.destinations, currentID: p.originID)
        // A lone board needs no choice, so it is always the destination.
        if p.destinations.count == 1 { selection.setAll(true) }
    }

    var showsBoardList: Bool { needsBoard && destinations.count > 1 }
    var selectedIDs: Set<String> { selection.selectedIDs }
    var selectedDestinations: [FrozenFaceSaveDestination] { destinations.filter { selection.selectedIDs.contains($0.id) } }
    mutating func set(_ id: String, selected: Bool) { selection.set(id, selected: selected) }

    var cleanedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Why 保存 is unavailable, or nil. Shown inline under the fields.
    var blockingReason: String? {
        if cleanedName.isEmpty { return String(localized: "请输入名称") }
        if cleanedName.utf8.count > 64 { return String(localized: "名称超过 64 字节（约 21 个汉字）") }
        if needsBoard, selection.selectedIDs.isEmpty { return String(localized: "请至少选择一块面板") }
        return nil
    }

    /// Only the board whose face is replaced carries a note.
    func rowNote(for id: String) -> String? {
        offersOverwrite && !asNew && id == originID ? String(localized: "更新此表情") : nil
    }
}

/// A stable reference to the hosting view's adoption step.
@MainActor
final class FaceSaveBridge {
    var adopt: () async -> Void = {}
}

/// Runs the save from the sheet. The work lives in an unstructured task
/// owned here, so a view update or the sheet closing cannot cancel a board
/// write halfway.
@MainActor @Observable
final class FaceSaveController: Identifiable {
    enum Phase { case form, saving, results }

    private(set) var phase: Phase
    var errorMessage: String?
    var confirmingEnd = false
    private(set) var shouldDismiss = false

    let presentation: FaceSavePresentation
    nonisolated let id: UUID
    private let model: ControlViewModel
    private let faceLibrary: FaceLibraryModel
    let multiSave: MultiBoardFaceSaveCoordinator
    private let sessions: BoardSessionStore
    private let adopt: () async -> Void
    private var task: Task<Void, Never>?

    init(presentation: FaceSavePresentation, model: ControlViewModel, faceLibrary: FaceLibraryModel,
         multiSave: MultiBoardFaceSaveCoordinator, sessions: BoardSessionStore,
         adopt: @escaping () async -> Void) {
        self.presentation = presentation
        id = presentation.id
        self.model = model
        self.faceLibrary = faceLibrary
        self.multiSave = multiSave
        self.sessions = sessions
        self.adopt = adopt
        phase = presentation.opensInResults ? .results : .form
    }

    var isBusy: Bool { phase == .saving || multiSave.isRunning }

    func submit(_ form: FaceSaveForm) {
        guard form.blockingReason == nil, !isBusy else { return }
        let p = presentation
        guard model.draftFrame == p.frame, model.editingFaceId == p.faceID else {
            errorMessage = NSLocalizedString("编辑内容已改变，请关闭后重新保存", comment: "face changed while naming")
            return
        }
        errorMessage = nil
        phase = .saving
        let name = form.cleanedName
        if p.usesCoordinator {
            let snapshot = (form.asNew ? p.snapshotNew : p.snapshotOverwrite) ?? p.snapshotNew
            let destinations = form.selectedDestinations
            task = Task { await runMultiBoard(name: name, snapshot: snapshot, destinations: destinations) }
        } else {
            let asNew = form.asNew
            task = Task { await runSingleBoard(name: name, asNew: asNew) }
        }
    }

    private func fail(_ message: String?) {
        errorMessage = message ?? NSLocalizedString("保存失败，请重试", comment: "save face failed")
        phase = .form
    }

    private func runSingleBoard(name: String, asNew: Bool) async {
        let p = presentation
        let success = await model.saveEditedFace(name: name, asNew: asNew, to: .board, library: faceLibrary,
                                                 connection: p.connection, expectedBoard: p.boardSource)
        guard !success else { shouldDismiss = true; return }
        // The sheet states the failure itself: taken from the library, so
        // the strip on the preview behind does not say it a second time.
        let message = faceLibrary.errorMessage
        faceLibrary.errorMessage = nil
        fail(message)
    }

    private func runMultiBoard(name: String, snapshot: MultiBoardFaceSaveSnapshot?,
                               destinations: [FrozenFaceSaveDestination]) async {
        guard let snapshot, !destinations.isEmpty else { return fail(nil) }
        guard !model.hasPendingBoardSave else {
            return fail(NSLocalizedString("请先连接原面板，核对上次单面板保存", comment: "single pending blocks multi save"))
        }
        model.saveName = name
        guard await model.persistDraft() else { return fail(model.draftStorageError) }
        guard await multiSave.prepare(name: name, snapshot: snapshot, destinations: destinations) else {
            return fail(multiSave.errorMessage)
        }
        phase = .results
        await multiSave.savePrepared()
        await settle()
    }

    /// Everything confirmed closes the sheet (the origin board's editor adopts
    /// its own result first); anything else stays for retry or ending.
    private func settle() async {
        phase = .results
        await adopt()
        if multiSave.allConfirmed { await finish() }
    }

    /// Adopt the origin board's confirmed result, then release the gate.
    func finish() async {
        await adopt()
        await multiSave.finishIfConfirmed()
        shouldDismiss = true
    }

    func retry() {
        guard !isBusy else { return }
        phase = .saving
        task = Task {
            await multiSave.retry(using: FrozenFaceSaveDestination.connected(in: sessions))
            await settle()
        }
    }

    func endOperation() {
        guard !isBusy else { return }
        confirmingEnd = false
        task = Task {
            if await multiSave.endOperation(beforeEnding: adopt) { shouldDismiss = true }
        }
    }

    func resultsChanged() { Task { await adopt() } }
}

/// One row per board. Equatable on its data, so typing in the name field
/// never redraws the list.
struct FaceSaveBoardRow: Equatable, Identifiable {
    let id: String
    let name: String
    let note: String?
    let isSelected: Bool
    let status: MultiBoardFaceSaveCoordinator.Status?
    let message: String?
    /// The board's existing face was replaced rather than a copy created.
    var replaced = false

    /// A confirmed result says whether the face was replaced or newly saved.
    var resultTitle: String? {
        guard let status else { return nil }
        if status == .confirmed, replaced { return String(localized: "已替换并核对") }
        return status.title
    }
}

private struct FaceSaveBoardList: View, Equatable {
    let rows: [FaceSaveBoardRow]
    let isInteractive: Bool
    let toggle: (String) -> Void

    nonisolated static func == (l: Self, r: Self) -> Bool { l.rows == r.rows && l.isInteractive == r.isInteractive }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rows) { row in
                Button { toggle(row.id) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        if row.status == nil {
                            Image(systemName: row.isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(row.isSelected ? Color.accentColor : Color.secondary)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name)
                            if let note = row.note {
                                Text(note).font(.caption).foregroundStyle(.secondary)
                            }
                            if let message = row.message {
                                Text(message).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 8)
                        if let status = row.status {
                            Text(row.resultTitle ?? status.title)
                                .font(.callout)
                                .foregroundStyle(status == .confirmed ? Color.green
                                    : (status == .ready || status == .saving) ? Color.secondary : Color.red)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!isInteractive)
                .accessibilityAddTraits(row.isSelected && row.status == nil ? .isSelected : [])
                .accessibilityIdentifier("faces.save.board.\(row.id)")
            }
        }
    }
}

/// The sheet's only input is its controller, created once when the sheet
/// opens, so a parent redraw hands it an identical value and SwiftUI skips
/// its body: typing is never interrupted by the board's status refresh.
struct FaceSaveSheet: View {
    @Environment(\.dismiss) private var dismiss
    let controller: FaceSaveController
    @State private var form: FaceSaveForm
    @State private var contentHeight: CGFloat = 0
    @FocusState private var nameFocused: Bool

    init(controller: FaceSaveController) {
        self.controller = controller
        _form = State(initialValue: FaceSaveForm(presentation: controller.presentation))
    }

    private var presentation: FaceSavePresentation { controller.presentation }

    private var multiSave: MultiBoardFaceSaveCoordinator { controller.multiSave }
    private var showsResults: Bool { controller.phase != .form && (presentation.usesCoordinator || presentation.opensInResults) }

    var body: some View {
        #if DEBUG
        let _ = FaceSaveBodyProbe.sheet += 1
        #endif
        VStack(alignment: .leading, spacing: 14) {
            // The layout depends only on how the sheet opened, so a retry from
            // retained results never brings the title or name field back.
            if presentation.opensInResults {
                resultsHeader
            } else {
                Text(presentation.title).font(.headline)
            }
            if !presentation.opensInResults {
                SaveNameField(name: $form.name, focused: $nameFocused,
                              isEnabled: controller.phase == .form) { controller.submit(form) }
            }
            if form.offersOverwrite, controller.phase == .form {
                Picker("保存表情", selection: $form.asNew) {
                    Text("覆盖原表情").tag(false)
                    Text("另存为新表情").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            if showsResults ? !rows.isEmpty : form.showsBoardList {
                FaceSaveBoardList(rows: rows, isInteractive: controller.phase == .form) { id in
                    form.set(id, selected: !form.selectedIDs.contains(id))
                }
                .equatable()
            }
            feedback
            buttons
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { proxy in
            Color.clear.onChange(of: proxy.size.height, initial: true) { _, h in contentHeight = h }
        })
        .modifier(FaceSaveSheetSizing(height: contentHeight))
        .interactiveDismissDisabled(controller.isBusy)
        .onAppear { nameFocused = true }
        .onChange(of: controller.shouldDismiss) { _, done in if done { dismiss() } }
        .onChange(of: multiSave.resultsRevision) { _, _ in controller.resultsChanged() }
        .task { if presentation.opensInResults { controller.resultsChanged() } }
    }

    private var rows: [FaceSaveBoardRow] {
        // Results come from the operation's own record. With none (an
        // unreadable journal, or the save not yet recorded) the connected boards
        // are not shown as a checklist they never went through.
        if showsResults {
            return (multiSave.operation?.targets ?? []).map {
                FaceSaveBoardRow(id: $0.id, name: $0.name, note: nil, isSelected: true,
                                 status: $0.status, message: $0.message, replaced: !$0.createOnly)
            }
        }
        return form.destinations.map {
            FaceSaveBoardRow(id: $0.id, name: $0.name, note: form.rowNote(for: $0.id),
                             isSelected: form.selectedIDs.contains($0.id), status: nil, message: nil)
        }
    }

    @ViewBuilder private var resultsHeader: some View {
        if multiSave.hasUnreadableJournal {
            Label("上次多面板保存记录无法读取", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        } else if multiSave.allConfirmed {
            Label("所选面板均已保存并核对", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
            Label("保存尚未全部完成", systemImage: "clock").foregroundStyle(.orange)
        }
        if let name = multiSave.operation?.name { Text(name).foregroundStyle(.secondary) }
    }

    @ViewBuilder private var feedback: some View {
        if let message = controller.errorMessage ?? (controller.phase == .form ? nil : multiSave.errorMessage) {
            Text(message).font(.footnote).foregroundStyle(.red)
        } else if controller.phase == .form {
            // Always one line, blank when there is no reason: a reason coming
            // and going while the name is typed must not resize the sheet.
            Text(form.blockingReason ?? " ").font(.footnote).foregroundStyle(.secondary)
        }
        if controller.confirmingEnd {
            Text("已确认的面板会保留新表情。未完成的面板不会再重试，也不会撤回；其中可能已写入，请稍后在该面板的表情列表中检查。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var buttons: some View {
        HStack(spacing: 12) {
            if controller.phase == .form {
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存") { controller.submit(form) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(form.blockingReason != nil)
                    .accessibilityIdentifier("faces.save.confirm")
            } else if controller.isBusy {
                ProgressView()
                Text("正在保存并核对").foregroundStyle(.secondary)
                Spacer()
            } else if controller.phase == .results {
                Button("关闭窗口", role: .cancel) { dismiss() }
                Spacer()
                if multiSave.allConfirmed {
                    Button("完成") { Task { await controller.finish() } }
                        .buttonStyle(.borderedProminent)
                } else {
                    if multiSave.hasUnconfirmed {
                        Button("仅重试未完成的面板") { controller.retry() }
                    }
                    if multiSave.hasUnconfirmed || multiSave.hasUnreadableJournal {
                        if controller.confirmingEnd {
                            Button("确认结束", role: .destructive) { controller.endOperation() }
                        } else {
                            Button("结束本次保存", role: .destructive) { controller.confirmingEnd = true }
                        }
                    }
                }
            }
        }
    }
}

/// The name field: focused when the sheet opens with its text selected, so
/// typing replaces the prefilled name. Selection needs the iOS 18 API; older
/// systems only focus it.
private struct SaveNameField: View {
    @Binding var name: String
    var focused: FocusState<Bool>.Binding
    let isEnabled: Bool
    let submit: () -> Void
    @State private var selection: Any?

    var body: some View {
        if #available(iOS 18.0, *) {
            field(TextField("名称", text: $name, selection: selectionBinding))
                .task {
                    selection = TextSelection(range: name.startIndex..<name.endIndex)
                }
        } else {
            field(TextField("名称", text: $name))
        }
    }

    @available(iOS 18.0, *)
    private var selectionBinding: Binding<TextSelection?> {
        Binding(get: { selection as? TextSelection }, set: { selection = $0 })
    }

    private func field(_ field: some View) -> some View {
        field
            .textFieldStyle(.roundedBorder)
            .focused(focused)
            .disabled(!isEnabled)
            .submitLabel(.done)
            .onSubmit(submit)
    }
}

/// Fits the sheet to its content: a measured detent on iPhone, a fitted
/// window on iPad and Mac.
private struct FaceSaveSheetSizing: ViewModifier {
    let height: CGFloat

    func body(content: Content) -> some View {
        let detent = PresentationDetent.height(max(height, 180))
        if #available(iOS 18.0, *) {
            content.presentationDetents([detent]).presentationSizing(.fitted)
                .frame(minWidth: 360)
        } else {
            content.presentationDetents([detent])
        }
    }
}

#if DEBUG
/// Body-evaluation counters for the invalidation test.
@MainActor
enum FaceSaveBodyProbe {
    static var sheet = 0
}
#endif
