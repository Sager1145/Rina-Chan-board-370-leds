import Foundation
import RinaCore
import SwiftUI

/// Board-wide state behind the global Control Center (design guide §5, §63):
/// brightness, previous/next face, auto mode, and colour. These used to live
/// on the Control screen; they are board-global, so every tab reads them from
/// this one model and a change here is immediately visible everywhere.
///
/// `BoardConnection` stays the canonical source of hardware state — this model
/// only holds the short-lived *draft* values a control needs to stay
/// responsive while a command is in flight, and reconciles back to the board
/// as soon as the firmware echoes (§37).
@Observable
@MainActor
final class BoardControlCenterModel {
    // MARK: Brightness (raw firmware units, 10…200)

    var brightnessDraft: Double = Double(RinaLinkConstants.brightnessDefault)
    private var brightnessTouchUntil: Date = .distantPast

    // MARK: Mode / face

    var modeOverride: String?
    private var modeOverrideUntil: Date = .distantPast
    var faceIndexOverride: Int?
    private var faceIndexOverrideUntil: Date = .distantPast

    // MARK: Auto interval (seconds)

    var autoIntervalDraft: Double = Double(RinaLinkConstants.autoIntervalDefaultMs) / 1000
    private var autoIntervalTouchUntil: Date = .distantPast

    // MARK: Colour

    /// The confirmed/being-applied colour, always normalised `#rrggbb`.
    var colorHexDraft: String = "#ec3fc7"
    private var colorTouchUntil: Date = .distantPast
    var selectedParentId: String?
    var colorPresets: ColorPresets?

    /// Free-form hex field contents. Kept separate from `colorHexDraft` so a
    /// partially typed value never corrupts board state (§10): editing stays
    /// possible, the field reports validity, and nothing is transmitted until
    /// the value parses.
    var hexFieldText: String = "#ec3fc7"
    var hexFieldIsValid = true
    /// True while the hex field has keyboard focus. Board status keeps
    /// arriving then (auto mode, battery, other clients) and must not replace
    /// what is being typed.
    private(set) var hexFieldIsEditing = false

    /// The board-global colour the physical board is currently set to, with
    /// the app's fallback when the draft hex cannot be parsed.
    var draftColor: Color { Color(hex: colorHexDraft) ?? .rinaPink }

    /// The raw firmware brightness (10…200) matching the draft.
    var draftBrightness: Int { Int(brightnessDraft) }

    var errorMessage: String?

    /// A brief secondary line shown near the connection-state row: once, the
    /// first time a control connection actually answers this app run, and
    /// again on a genuine reconnect after a drop. Set by `BoardSyncCoordinator`
    /// only once the board has confirmed the connection (a status reply came
    /// back), never on the transport merely reporting `.connected`. Cleared a
    /// few seconds later so it never lingers as stale chrome.
    var connectionGreeting: String?
    @ObservationIgnored private var connectionGreetingClearTask: Task<Void, Never>?

    /// Gives brightness, colour and auto interval to every selected board.
    /// Without one (a model built on its own for one connection) they go to
    /// the connection each call names.
    var peerSettings: PeerSettingsDispatcher? {
        didSet {
            peerSettings?.onFailure = { [weak self] in self?.errorMessage = $0 }
        }
    }

    private var didLoadDefaults = false
    private weak var activeConnection: BoardConnection?
    /// Changes whenever the active board changes, so a late completion from
    /// the previous board cannot surface an error or alter reconciliation.
    private var connectionEpoch = UUID()

    @ObservationIgnored private let brightnessSender: LatestValueSender<Int>
    @ObservationIgnored private let autoIntervalSender: LatestValueSender<Double>
    @ObservationIgnored private let colorSender: LatestValueSender<String>

    init() {
        // The senders' closures escape, so they can't capture `self` before
        // every stored property is initialised; route the capture through a
        // box populated immediately afterwards.
        let box = WeakBox<BoardControlCenterModel>()
        brightnessSender = LatestValueSender<Int>(minInterval: 0.12) { raw in
            if let peers = box.value?.peerSettings { return peers.setBrightness(masterValue: raw) }
            guard let self = box.value, let connection = self.activeConnection else { return }
            let epoch = self.connectionEpoch
            await self.run(connection, expectedConnectionEpoch: epoch,
                           reconcile: { $0.brightnessTouchUntil = .distantPast }) {
                _ = try await $0.command(.setBrightness(raw: raw))
            }
        }
        autoIntervalSender = LatestValueSender<Double>(minInterval: 0.12) { seconds in
            let ms = Int((seconds * 1000).rounded())
            if let peers = box.value?.peerSettings { return peers.set(.autoInterval(ms: ms)) }
            guard let self = box.value, let connection = self.activeConnection else { return }
            let epoch = self.connectionEpoch
            await self.run(connection, expectedConnectionEpoch: epoch,
                           reconcile: { $0.autoIntervalTouchUntil = .distantPast }) {
                _ = try await $0.command(.setAutoInterval(ms: ms))
            }
        }
        // The colour picker's binding is continuous, so a drag would
        // otherwise spawn a command per frame and saturate the shared command
        // pump — starving brightness/step/mode sends and leaving the final
        // colour up to enqueue order. Coalesced like the sliders above.
        colorSender = LatestValueSender<String>(minInterval: 0.12) { hex in
            if let peers = box.value?.peerSettings { return peers.set(.color(hex)) }
            guard let self = box.value, let connection = self.activeConnection else { return }
            let epoch = self.connectionEpoch
            await self.run(connection, expectedConnectionEpoch: epoch,
                           reconcile: { $0.colorTouchUntil = .distantPast }) {
                _ = try await $0.command(.setColor(hex: hex))
            }
        }
        box.value = self
    }

    // MARK: Bootstrap

    func loadDefaultsIfNeeded() {
        guard !didLoadDefaults else { return }
        didLoadDefaults = true
        colorPresets = try? RinaResources.colorPresets(bundle: .main)
        hexFieldText = colorHexDraft
    }

    /// Invalidates transient control state when the active board changes.
    ///
    /// Drafts normally ignore firmware echoes for two seconds after a user
    /// action. Those echoes belong to one board only: retaining the windows,
    /// overrides, or queued sends across a reconnect can make the next
    /// board's reported mode and preview settings look stale. The caller
    /// should follow this with `sync(from:)` when the new board's status is
    /// available.
    func connectionChanged() {
        connectionEpoch = UUID()
        brightnessTouchUntil = .distantPast
        autoIntervalTouchUntil = .distantPast
        colorTouchUntil = .distantPast
        modeOverride = nil
        modeOverrideUntil = .distantPast
        faceIndexOverride = nil
        faceIndexOverrideUntil = .distantPast
        activeConnection = nil
        brightnessSender.cancel()
        autoIntervalSender.cancel()
        colorSender.cancel()
        errorMessage = nil
    }

    /// Shows `connectionGreeting` for a few seconds, then clears it.
    func showConnectionGreeting(_ text: String) {
        connectionGreeting = text
        connectionGreetingClearTask?.cancel()
        connectionGreetingClearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.connectionGreeting = nil
        }
    }

    // MARK: Sync from firmware (echo suppression)

    /// Pulls confirmed board state back into the drafts, except for controls
    /// the user touched in the last two seconds — otherwise a slow status echo
    /// would yank a slider back under the user's finger.
    func sync(from status: DeviceStatus?) {
        let now = Date()
        // With peers the drafts follow what the selected boards agree on; a
        // setting they differ on keeps its draft until it is touched.
        if let peerSettings { syncSettings(peerSettings.sharedValues, now: now) }
        guard let renderer = status?.renderer else { return }
        if peerSettings == nil { syncSettings(PeerSettings.Values(reported: renderer), now: now) }
        if now >= modeOverrideUntil { modeOverride = nil }
        if now >= faceIndexOverrideUntil { faceIndexOverride = nil }
    }

    private func syncSettings(_ values: PeerSettings.Values, now: Date) {
        // The master slider stands at the mean of the units' values, also
        // while they differ.
        if now >= brightnessTouchUntil, let brightness = peerSettings?.brightnessMean ?? values.brightness {
            brightnessDraft = Double(brightness)
        }
        if now >= autoIntervalTouchUntil, let ms = values.autoIntervalMs {
            autoIntervalDraft = Double(ms) / 1000
        }
        if now >= colorTouchUntil, let hex = values.colorHex {
            colorHexDraft = hex
            if !hexFieldIsEditing {
                hexFieldText = hex
                hexFieldIsValid = true
            }
            selectedParentId = colorPresets?.parent(containing: hex).map { String($0.id) }
        }
    }

    func effectiveMode(status: DeviceStatus?) -> String {
        modeOverride ?? status?.renderer?.mode ?? "manual"
    }

    var isAutoMode: Bool { modeOverride == "auto" }

    func isAutoMode(status: DeviceStatus?) -> Bool {
        effectiveMode(status: status) == "auto"
    }

    func effectiveFaceIndex(status: DeviceStatus?) -> Int? {
        faceIndexOverride ?? status?.renderer?.autoFaceIndex
    }

    // MARK: Brightness

    /// Percentage view of the raw value, for the label. The raw 10…200 stays
    /// authoritative and is surfaced in Settings › Debug (§8).
    static func percent(forRaw raw: Int) -> Int {
        let clamped = clampedRaw(raw)
        let span = Double(RinaLinkConstants.brightnessMax - RinaLinkConstants.brightnessMin)
        return Int(((Double(clamped - RinaLinkConstants.brightnessMin) / span) * 100).rounded())
    }

    /// Raw brightness pinned to the firmware's accepted range.
    private static func clampedRaw(_ raw: Int) -> Int {
        min(RinaLinkConstants.brightnessMax, max(RinaLinkConstants.brightnessMin, raw))
    }

    /// A drag of the brightness slider begins. With several units the drag
    /// moves each of them from where it began. Letting go ends nothing: the
    /// last value is still on its way (see `beginBrightnessGesture`).
    func brightnessDragBegan() {
        peerSettings?.beginBrightnessGesture()
    }

    func setBrightness(_ raw: Int, connection: BoardConnection) {
        let clamped = Self.clampedRaw(raw)
        brightnessDraft = Double(clamped)
        brightnessTouchUntil = Date().addingTimeInterval(2)
        activeConnection = connection
        brightnessSender.submit(clamped)
    }

    // MARK: Mode / face

    func toggleAutoMode(connection: BoardConnection) async {
        let epoch = connectionEpoch
        let current = effectiveMode(status: connection.status)
        let targetMode = current == "auto" ? "manual" : "auto"
        modeOverride = targetMode
        modeOverrideUntil = Date().addingTimeInterval(2)
        let token = connection.arbiter.request(modeOverride == "auto" ? .automatic : .manual,
                                               on: connection, by: .user).token
        await run(connection, expectedConnectionEpoch: epoch,
                  reconcile: { $0.modeOverrideUntil = .distantPast }) { conn in
            try await conn.withOutput(token) { _ = try await conn.command(.setMode(mode: targetMode)) }
        }
    }

    /// Previous/next face. If a scroll is running, stop it first (without
    /// clearing the frame or restoring the pre-scroll mode — that's the
    /// firmware's job on the next explicit stop) so face stepping doesn't
    /// fight the scroll renderer.
    func step(face direction: Int, connection: BoardConnection) async {
        let epoch = connectionEpoch
        let token = connection.arbiter.request(.manual, on: connection, by: .user).token
        let button = direction > 0 ? "B1" : "B2"
        if connection.status?.renderer?.firmwareScrollActive == true {
            await run(connection, expectedConnectionEpoch: epoch) { conn in try await conn.withOutput(token) { _ = try await conn.command(.stopScroll(restoreAuto: false, clear: false)) } }
        }
        guard epoch == connectionEpoch else { return }
        if let count = connection.status?.renderer?.autoFaceCount, count > 0 {
            let current = effectiveFaceIndex(status: connection.status) ?? 0
            faceIndexOverride = ((current + direction) % count + count) % count
            faceIndexOverrideUntil = Date().addingTimeInterval(2)
        }
        await run(connection, expectedConnectionEpoch: epoch,
                  reconcile: { $0.faceIndexOverrideUntil = .distantPast }) { conn in
            try await conn.withOutput(token) { _ = try await conn.command(.button(button: button)) }
        }
    }

    /// The mode toggle of the pages. Turning auto off never asks: it only
    /// ends the cycle and touches no other board (table 3.4 row 30). Turning
    /// it on is an output action and asks about boards in another mode.
    func requestAutoToggle(isOn: Bool, connection: BoardConnection, groupSynced: Bool, cycler: SyncedAutoCycle,
                           confirmations: ConfirmationPresenter?) {
        let toggle = { [self] in
            Task { await toggleAutoMode(connection: connection, groupSynced: groupSynced, cycler: cycler) }
            return ()
        }
        if isOn { toggle() } else { confirmations.perform(.auto, on: .control) { toggle() } }
    }

    /// With several boards in scope the controls go through `cycler`, which
    /// shows them all the same face; one board uses its own firmware.
    /// Callers that toggle re-read the live mode here rather than passing a
    /// mode captured before the await.
    func toggleAutoMode(connection: BoardConnection, groupSynced: Bool, cycler: SyncedAutoCycle) async {
        if cycler.isCycling(around: connection) {
            cycler.stop(around: connection)
        } else if groupSynced {
            startCycle(around: connection, by: .user, cycler: cycler)
        } else {
            await toggleAutoMode(connection: connection)
        }
    }

    /// Starts the synced cycle, or says why it was left alone: a cycle on
    /// boards beyond this scope is not ended by a start that is not about them.
    private func startCycle(around connection: BoardConnection, by initiator: OutputArbitration.Initiator,
                            cycler: SyncedAutoCycle) {
        let beyond = cycler.cyclingBeyond(around: connection)
        guard beyond.isEmpty else {
            errorMessage = String(localized: "其他面板上的自动轮播仍在运行。请先在那些面板上关闭自动，再在这里开启。")
            return
        }
        cycler.start(by: initiator, around: connection)
    }

    func step(face direction: Int, connection: BoardConnection, groupSynced: Bool, cycler: SyncedAutoCycle) async {
        if groupSynced {
            await cycler.step(direction: direction, around: connection)
        } else {
            await step(face: direction, connection: connection)
        }
    }

    /// Absolute auto on/off. Boards the cycle runs on leave it (it goes on for others); several boards
    /// start it; a single board toggles only when its effective mode differs.
    func applyAutoMode(_ enabled: Bool, connection: BoardConnection, groupSynced: Bool, cycler: SyncedAutoCycle) async {
        if cycler.isCycling(around: connection) {
            if !enabled { cycler.stop(around: connection) }
        } else if groupSynced {
            if enabled { startCycle(around: connection, by: .user, cycler: cycler) }
        } else if isAutoMode(status: connection.status) != enabled {
            await toggleAutoMode(connection: connection)
        }
    }

    // MARK: Auto interval

    func setAutoInterval(_ seconds: Double, connection: BoardConnection) {
        let minSeconds = Double(RinaLinkConstants.autoIntervalMinMs) / 1000
        let maxSeconds = Double(RinaLinkConstants.autoIntervalMaxMs) / 1000
        let clamped = min(maxSeconds, max(minSeconds, seconds))
        autoIntervalDraft = clamped
        autoIntervalTouchUntil = Date().addingTimeInterval(2)
        activeConnection = connection
        autoIntervalSender.submit(clamped)
    }

    // MARK: Colour

    /// Re-validates the hex field on every keystroke without transmitting.
    func hexFieldChanged(_ text: String) {
        hexFieldText = text
        hexFieldIsValid = text.isEmpty || RGBHex.parseHex(text) != nil
    }

    /// The hex field gained or lost keyboard focus. Text left uncommitted is
    /// kept until the next board status replaces it, as before.
    func hexFieldEditingChanged(_ editing: Bool) {
        hexFieldIsEditing = editing
    }

    /// Commits the hex field, if and only if it currently parses.
    func commitHexField(connection: BoardConnection) async {
        guard RGBHex.parseHex(hexFieldText) != nil else {
            hexFieldIsValid = false
            return
        }
        await setColor(hex: hexFieldText, connection: connection)
    }

    func setColor(hex: String, connection: BoardConnection) async {
        guard let (r, g, b) = RGBHex.parseHex(hex) else {
            hexFieldIsValid = false
            return
        }
        let normalized = RGBHex.formatHex(r: r, g: g, b: b)
        colorHexDraft = normalized
        hexFieldText = normalized
        hexFieldIsValid = true
        selectedParentId = colorPresets?.parent(containing: normalized).map { String($0.id) }
        colorTouchUntil = Date().addingTimeInterval(2)
        activeConnection = connection
        guard peerSettings?.isAvailable ?? (connection.connectionState == .connected) else { return }
        colorSender.submit(normalized)
    }

    // MARK: Command plumbing

    /// Runs a board command, and on failure surfaces the error *and* drops the
    /// echo-suppression window so the next firmware status snaps the UI back
    /// to the value the board actually has — the UI must never be left showing
    /// a value the board rejected (§38).
    private func run(
        _ connection: BoardConnection,
        expectedConnectionEpoch: UUID? = nil,
        reconcile: ((BoardControlCenterModel) -> Void)? = nil,
        _ body: @escaping (BoardConnection) async throws -> Void
    ) async {
        do {
            try await body(connection)
        } catch is CancellationError {
            // Superseded by a newer coalesced send; not a user-facing error.
        } catch RatePumpError.dropped {
            // Evicted by a later command with the same key; latest value wins.
        } catch {
            guard expectedConnectionEpoch == nil || expectedConnectionEpoch == connectionEpoch else { return }
            errorMessage = error.rinaUserMessage
            reconcile?(self)
        }
    }
}

/// Post-init weak capture cell, so escaping closures built during `init` don't
/// capture `self` before every stored property is initialised.
@MainActor
final class WeakBox<T: AnyObject> {
    weak var value: T?
    init() {}
}
