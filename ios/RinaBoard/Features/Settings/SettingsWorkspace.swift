import SwiftUI
import RinaCore

/// Everything the Settings tab must keep while its layout changes: the route,
/// the pages' models, unsent input and the dialogs that are up.
///
/// App-scoped, like the other draft models, because the Settings tab swaps
/// between a stack and a split view as its window is resized, a folding phone
/// changes screens or an iPad rotates — and each swap rebuilds the pages. Any
/// of this held in a page's `@State` would be reset by a resize: the page a
/// user was on, a half-typed hotspot password, the Debug terminal.
@Observable @MainActor
final class SettingsWorkspace {
    // MARK: Route

    /// The page on screen. `nil` means the category list in the single-column
    /// layout; the split layout then shows `lastVisited` without making it a
    /// new navigation.
    var selection: SettingsCategory? {
        didSet {
            if let selection { lastVisited = selection }
            // Only a page that opened the board page is returned to.
            if selection != .configBoard { boardPickerOrigin = nil }
            // Another category starts at its root; a layout change never
            // gets here, so it keeps the editor open.
            if selection != oldValue, selection != .groups { editingGroupID = nil }
        }
    }
    private(set) var lastVisited: SettingsCategory
    /// The page whose header opened the board page in the one-column
    /// layout; choosing a board goes back to it.
    var boardPickerOrigin: SettingsCategory?
    /// The group whose editor is pushed on the 多板组 page. Settings' one
    /// second-level page, kept here so crossing between the layouts, which
    /// rebuilds the stack, reopens it.
    var editingGroupID: UUID?
    /// The add-board sheet, an action of 连接 that the config board picker
    /// offers too. Kept here, and presented above the layout switch, so a
    /// resize leaves it and its Bluetooth filter up.
    var isAddingBoard = false
    var newGroupName = ""
    var isPresentingCreateGroup = false
    /// Duo uses the same in-place routes on both displays; a temporary
    /// compact frame must not let a native stack clear the retained route.
    var usesDuoMenuRouting = false
    /// Decided by `SettingsLayoutPolicy` from the width Settings gets.
    var layoutMode: SettingsLayoutMode?

    // MARK: Page models

    /// Browses Bonjour only while the Connection page is on screen — see
    /// `connectionPageAppeared()`.
    let connection = ConnectionViewModel(startBonjourBrowsing: false)
    /// The app's log, on its own page (日志). App-scoped so it collects
    /// while Settings is showing another page or another tab is.
    let log: DebugLogStore
    let debug: DebugViewModel

    // MARK: Connection drafts

    var bluetoothFilter = ""
    var apSSID = ""
    var apPassword = ""
    var apIP = "" {
        didSet { apIPStatus = nil }
    }
    var apIPStatus: String?
    /// Identifies the board-scoped save so an old reply cannot update a new board's editor.
    var apIPSaveID: UUID?
    var networkForPassword: WifiNetwork?
    /// In memory only; never persisted.
    var passwordInput = ""

    // MARK: Debug

    var debugWorkspace = 0
    var confirmDebugResetMin = false
    var confirmDebugResetMax = false
    var confirmDebugAllOn = false
    /// The terminal holds a command that restarts or erases; sending it is
    /// confirmed like every other such action.
    var confirmDebugMonitorSend = false
    var confirmForgetNetwork = false

    // MARK: Board

    var confirmBoardReboot = false
    var confirmBoardClearFaces = false
    /// A settings action waiting for the user to accept that it stops what
    /// the config board is doing.
    private(set) var pendingTakeover: PendingTakeover?
    /// A disconnect, a change of link or a Wi-Fi change waiting for the user
    /// to accept that the config board leaves the stitch it plays in.
    private(set) var pendingStitchBreak: PendingStitchBreak?
    var confirmBoardRestoreName = false
    /// A maintenance action that failed. The page has no log, so every
    /// failure is an alert.
    var boardMaintenanceError: String?
    /// How the last clear ended, or that one is running; shown under 维护.
    var boardMaintenanceStatus: String?
    private(set) var isClearingBoardFaces = false

    /// The board a destructive confirmation was opened for. The dialogs are
    /// dropped when the config board changes — see `boardChanged(to:)` —
    /// so confirming can never act on a board the user did not choose.
    @ObservationIgnored private var boardKey: ObjectIdentifier?
    @ObservationIgnored private var connectionPageVisits = 0

    init(route: SettingsRoute? = SettingsRoute(
        launchArgument: UserDefaults.standard.string(forKey: "initialTab"))
    ) {
        let log = DebugLogStore()
        self.log = log
        debug = DebugViewModel(log: log)
        selection = route?.category
        lastVisited = route?.category ?? .connection
        isAddingBoard = route?.addsBoard ?? false
    }

    convenience init(initialSelection: SettingsCategory?) {
        self.init(route: initialSelection.map { SettingsRoute(category: $0) })
    }

    /// The categories the list shows, in order. The Control Center entry only
    /// exists where it has no other home, but stays while it is open so a
    /// resize cannot remove the page under the user.
    func categories(controlCenterInSettings: Bool) -> [SettingsCategory] {
        SettingsCategory.allCases.filter {
            $0 != .controlCenter || controlCenterInSettings || selection == .controlCenter
        }
    }

    // MARK: Connection page lifetime

    /// Counted rather than flagged: when the layout changes, the new page can
    /// appear before the old one disappears.
    func connectionPageAppeared() {
        connectionPageVisits += 1
        if connectionPageVisits == 1 { connection.bonjour.start() }
    }

    func connectionPageDisappeared() {
        connectionPageVisits = max(0, connectionPageVisits - 1)
        if connectionPageVisits == 0 { connection.bonjour.stop() }
    }

    // MARK: Connection errors

    /// Where the action that last went through `connection` was started.
    enum ConnectionErrorSource: Equatable {
        case page(SettingsCategory)
        case addBoard
    }

    /// The pages and the add-board sheet share `connection`'s
    /// `lastErrorMessage`; only the one that acted alerts it, so an error
    /// from a connect that outlives its page does not pop up on whichever
    /// page opens next. Errors from nowhere belong to 连接.
    private(set) var connectionErrorSource: ConnectionErrorSource?

    func markConnectionAction(from page: SettingsCategory) {
        connectionErrorSource = .page(page)
    }

    func markAddBoardAction() {
        connectionErrorSource = .addBoard
    }

    /// Runs a page's `connection` action with its errors attributed to it.
    func run(from page: SettingsCategory, _ action: @escaping @MainActor () async -> Void) {
        markConnectionAction(from: page)
        Task { await action() }
    }

    /// Redials a board's own connection. A refusal at the five-board limit is
    /// shown as an alert, since the row itself only repeats its status.
    func retry(_ session: BoardSession, from page: SettingsCategory) {
        let target = session.connection
        run(from: page) { [connection] in
            if await !target.retryNow(), target.lastError == BoardSessionStore.tooManyBoardsMessage(name: session.name) {
                connection.lastErrorMessage = target.lastError
            }
        }
    }

    /// Runs one of the add-board sheet's `connection` actions.
    func runFromAddBoard(_ action: @escaping @MainActor () async -> Void) {
        markAddBoardAction()
        Task { await action() }
    }

    /// Dials a saved board from a Settings page. Settings manages links: the
    /// board connects on its own session and the board the other pages
    /// control stays where it is.
    func connect(_ board: KnownBoard, from page: SettingsCategory,
                 sessions: BoardSessionStore, boardStore: BoardStore) {
        run(from: page) { [connection] in
            await connection.connectSavedBoard(board, sessions: sessions, boardStore: boardStore, selects: false)
        }
    }

    func connectionError(for page: SettingsCategory) -> Binding<String?> {
        connectionError { [self] in
            !isAddingBoard && (connectionErrorSource ?? .page(.connection)) == .page(page)
        }
    }

    /// The add-board sheet covers every page, and a page under a sheet
    /// cannot alert: while the sheet is up it shows every connection error.
    var addBoardConnectionError: Binding<String?> {
        connectionError { [self] in isAddingBoard }
    }

    /// A dial started in the add-board sheet can fail after 完成. The sheet
    /// opens over any page, so no page owns that error: Settings alerts it
    /// itself, when it happens and whichever page is showing.
    var closedAddBoardConnectionError: Binding<String?> {
        connectionError { [self] in !isAddingBoard && connectionErrorSource == .addBoard }
    }

    private func connectionError(when shows: @escaping @MainActor () -> Bool) -> Binding<String?> {
        Binding(
            get: { [self] in shows() ? connection.lastErrorMessage : nil },
            set: { [self] in if $0 == nil { connection.lastErrorMessage = nil } }
        )
    }

    // MARK: Board changes

    /// Drops what belonged to the board Settings was configuring: its Wi-Fi
    /// scan, the hotspot fields typed for it and every destructive
    /// confirmation opened against it. Layout changes never come through
    /// here; only the config board's connection object changing does.
    func boardChanged(to connection: BoardConnection) {
        let key = ObjectIdentifier(connection)
        defer { boardKey = key }
        guard let boardKey, boardKey != key else { return }
        self.connection.boardScopeChanged()
        boardMaintenanceError = nil
        boardMaintenanceStatus = nil
        apSSID = ""
        apPassword = ""
        apIP = ""
        apIPStatus = nil
        apIPSaveID = nil
        networkForPassword = nil
        passwordInput = ""
        confirmBoardReboot = false
        confirmBoardClearFaces = false
        confirmBoardRestoreName = false
        confirmForgetNetwork = false
        confirmDebugResetMin = false
        confirmDebugResetMax = false
        confirmDebugAllOn = false
        confirmDebugMonitorSend = false
        pendingTakeover = nil
        pendingStitchBreak = nil
    }

    // MARK: Board name

    /// Sends the name in the field to `session`'s board; an empty field
    /// restores the default. The session is the caller's capture: the config
    /// board can change before the rename runs, and the name belongs to the
    /// board it was typed for.
    func renameBoard(_ session: BoardSession, boardStore: BoardStore, groupStore: BoardGroupStore) {
        run(from: .board) { [connection] in
            await connection.renameBoard(connection: session.connection, boardStore: boardStore,
                                         groupStore: groupStore, ble: session.bleTransport)
        }
    }

    // MARK: Board maintenance

    /// What a settings action would stop on the config board.
    struct PendingTakeover {
        let boardName: String
        let activity: String
        /// The board plays in a stitch: its slot leaves the picture.
        let leavesStitch: Bool
        fileprivate let run: @MainActor () -> Void
    }

    /// Runs `run`, which takes the config board's output, after the user
    /// accepts what it stops. The config board is picked apart from the
    /// scope, so it may be playing a stitched scroll that these maintenance
    /// and debug actions would break; an idle board is taken without asking.
    func takeOutput(boardName: String, mode: OutputArbitration.BoardMode,
                    then run: @escaping @MainActor () -> Void) {
        if Self.stopsActivity(mode) {
            pendingTakeover = PendingTakeover(boardName: boardName, activity: ModeSwitchText.activity(mode),
                                              leavesStitch: Self.isPlayingStitchMember(mode), run: run)
        } else {
            run()
        }
    }

    /// The board is a member of a stitch that is playing or held paused:
    /// restarting it takes its slot out of the picture, so the dialog may not
    /// say the other boards are unaffected.
    static func isPlayingStitchMember(_ mode: OutputArbitration.BoardMode) -> Bool {
        if case .stitched(_, let phase) = mode { return phase.locksOutput }
        return false
    }

    // MARK: Actions that take a board out of a playing stitch

    /// What a Settings action would do to a board that plays in a stitch.
    enum StitchBreakingAction: Equatable {
        /// Row 15: the user drops the member's link.
        case disconnect
        /// Row 16: switching how it connects, or changing its Wi-Fi.
        case switchLink
        case changeWiFi
    }

    /// The playing or paused stitch a board is a slot of.
    struct StitchedMembership: Equatable {
        /// `nil` when the group is not known by name.
        let groupName: String?
    }

    /// The stitch `mode` says the board plays in, named from the group the
    /// coordinator is playing or starting. Same reads as Forget: the
    /// coordinator's group and the board's reported mode.
    static func stitchedMembership(mode: OutputArbitration.BoardMode, playingGroupID: UUID?,
                                   groups: [BoardGroup]) -> StitchedMembership? {
        guard isPlayingStitchMember(mode) else { return nil }
        return StitchedMembership(groupName: groups.first { $0.id == playingGroupID }?.name)
    }

    func stitchedMembership(of connection: BoardConnection, runtimes: BoardRuntimeStore,
                            coordinator: BoardGroupPlayback, groupStore: BoardGroupStore) -> StitchedMembership? {
        Self.stitchedMembership(mode: runtimes.runtime(on: connection).mode,
                                playingGroupID: coordinator.engagedGroupID(holding: connection)
                                    ?? coordinator.activeGroupIDs.first ?? coordinator.startingGroupIDs.first,
                                groups: groupStore.groups)
    }

    /// Which view raises the question: a dialog attached under a sheet cannot
    /// be shown while that sheet is being dismissed, so a question that starts
    /// in a sheet is asked inside it.
    enum StitchBreakPresenter: Equatable {
        case page
        case sheet
    }

    /// An action waiting for the user to accept that the board leaves the
    /// stitch it plays in.
    struct PendingStitchBreak {
        let boardName: String
        let groupName: String?
        let action: StitchBreakingAction
        let presenter: StitchBreakPresenter
        fileprivate let run: @MainActor () -> Void
    }

    /// Runs `run`, which breaks the board's place in a playing stitch, after
    /// the user accepts it; a board that is not playing in a stitch is acted
    /// on at once.
    func breakingStitch(_ action: StitchBreakingAction, boardName: String,
                        membership: StitchedMembership?, shownBy presenter: StitchBreakPresenter = .page,
                        then run: @escaping @MainActor () -> Void) {
        guard let membership else { return run() }
        pendingStitchBreak = PendingStitchBreak(boardName: boardName, groupName: membership.groupName,
                                                action: action, presenter: presenter, run: run)
    }

    /// The pending question, for the view that raises it.
    func pendingStitchBreak(shownBy presenter: StitchBreakPresenter) -> PendingStitchBreak? {
        pendingStitchBreak.flatMap { $0.presenter == presenter ? $0 : nil }
    }

    /// The password sheet's 连接: joining another network drops the board's
    /// link, so a stitch member is asked first, inside the sheet. The sheet
    /// and the password stay until the user accepts; cancelling the question
    /// loses nothing.
    func joinNetwork(_ network: WifiNetwork, boardName: String, membership: StitchedMembership?,
                     join: @escaping @MainActor (_ ssid: String, _ password: String) -> Void) {
        let ssid = network.ssid
        let password = passwordInput
        breakingStitch(.changeWiFi, boardName: boardName, membership: membership, shownBy: .sheet) { [self] in
            passwordInput = ""
            networkForPassword = nil
            join(ssid, password)
        }
    }

    func confirmStitchBreak() {
        let pending = pendingStitchBreak
        pendingStitchBreak = nil
        pending?.run()
    }

    func cancelStitchBreak() {
        pendingStitchBreak = nil
    }

    /// Whether taking a board's output in `mode` ends something the user
    /// started there. A board showing a face, or already in the debug
    /// output, loses nothing; one whose mode is not known is not asked about.
    static func stopsActivity(_ mode: OutputArbitration.BoardMode) -> Bool {
        switch mode {
        case .idle, .manualFace, .debug, .unknown, .offline: return false
        default: return true
        }
    }

    /// `takeOutput` for the config board as it is now: `run` gets the
    /// connection captured at this call, because the config board can change
    /// while the dialog is up.
    func takeOutput(of settingsBoard: SettingsBoardStore, runtimes: BoardRuntimeStore,
                    then run: @escaping @MainActor (BoardConnection) -> Void) {
        let connection = settingsBoard.connection
        takeOutput(boardName: settingsBoard.current?.name ?? String(localized: "此璃奈板"),
                   mode: runtimes.runtime(on: connection).mode) { run(connection) }
    }

    func confirmTakeover() {
        let pending = pendingTakeover
        pendingTakeover = nil
        pending?.run()
    }

    func cancelTakeover() {
        pendingTakeover = nil
    }

    /// Clears `connection`'s user faces: deleting faces changes what the
    /// board shows, so it takes the output the way the face library's own
    /// edits do. `connection` is the caller's capture of the config board.
    func clearBoardUserFaces(connection: BoardConnection, boardName: String) async {
        await clearBoardUserFaces(boardName: boardName) {
            let session = connection.arbiter.request(.manual, on: connection, by: .user).token
            return try await connection.withOutput(session) {
                try await connection.facesClearUser()
            }
        }
    }

    /// Runs the confirmed clear and reports how it ended. `boardName` and
    /// `send` are captured when the user confirms: the config board can
    /// change while the command is out, and the outcome names the board it
    /// was sent to.
    func clearBoardUserFaces(boardName: String, send: @MainActor () async throws -> FaceOpReply) async {
        guard !isClearingBoardFaces else { return }
        isClearingBoardFaces = true
        boardMaintenanceStatus = String(localized: "正在清空用户表情…")
        defer { isClearingBoardFaces = false }
        do {
            let reply = try await send()
            guard reply.ok != false else {
                clearFailed(String(format: NSLocalizedString("「%@」拒绝了清空用户表情。",
                                                             comment: "clear user faces rejected, board name"),
                                   boardName))
                return
            }
            boardMaintenanceStatus = String(
                format: NSLocalizedString("已清空「%@」的用户表情，保留 %lld 个默认表情。",
                                          comment: "clear user faces succeeded: board name, default faces kept"),
                boardName, Int64(reply.count ?? 0))
        } catch is CancellationError {
            clearFailed(String(format: NSLocalizedString("「%@」的清空被新的输出操作打断，用户表情可能尚未清空。",
                                                         comment: "clear user faces superseded, board name"),
                               boardName))
        } catch {
            clearFailed(String(format: NSLocalizedString("「%@」清空用户表情失败：%@",
                                                         comment: "clear user faces failed: board name, reason"),
                               boardName, RinaErrorText.message(for: error)))
        }
    }

    private func clearFailed(_ message: String) {
        boardMaintenanceStatus = nil
        boardMaintenanceError = message
    }
}
