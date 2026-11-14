import Foundation
import RinaCore
import WatchConnectivity

/// The phone end of the Apple Watch companion.
///
/// The watch never pairs with a board: it sends `WatchCommand`s here over
/// WatchConnectivity, this service runs them against the boards the phone is
/// connected to, and pushes a `WatchBoardSnapshot` back whenever anything the
/// watch shows changes.
///
/// Targeting rules (user requirement 2026-09-22):
/// - The watch has its own target — the phone's current choice by default,
///   or any connected board / any board group. Picking one on the watch never
///   changes the phone's active session or its "控制对象", so the phone keeps
///   doing whatever it was doing.
/// - A watch command aimed at the phone's own active board goes through the
///   same `BoardControlCenterModel` path the phone's Control Center uses, so
///   the phone's drafts and its group's boards stay consistent. Any other board is
///   driven directly through its own `BoardConnection`, bypassing the
///   phone's drafts entirely.
/// - Only an interrupting action (prev/next, auto on/off, lip sync) takes over
///   a board's output — exactly as the phone's own Control Center would.
///   Brightness, colour, interval and scroll speed retune whatever is
///   already running.
@MainActor
final class WatchLinkService {
    struct Dependencies {
        let sessions: BoardSessionStore
        let controlCenter: BoardControlCenterModel
        let lipSync: LipSyncModel
        let text: TextViewModel
        let groupStore: BoardGroupStore
        let groupAutoCycle: SyncedAutoCycle
        /// Retunes a live group-timed scroll; the phone's Text tab never
        /// touches one board's own scroll timing while a group plays.
        let groupCoordinator: BoardGroupCoordinator
        /// The phone's "控制对象", with a deleted group read as `.single`
        /// (`BoardSelectionStore.resolvedTarget`).
        let controlTarget: () -> ControlTarget
        /// The stitches the app is starting or playing; their boards are named with them.
        var engagedGroups: () -> [BoardGroup] = { [] }
    }

    private let deps: Dependencies
    private let relay = WatchLinkSessionRelay()
    private var session: WCSession?
    private var publishTask: Task<Void, Never>?
    private var lastPublished: WatchBoardSnapshot?

    /// The watch's own target. `nil`/`phone` follows the phone.
    private(set) var selectedTargetID: String = WatchTargetChoice.phoneID
    /// A failure from the last watch command. Sent to the watch exactly once
    /// (cleared as soon as a snapshot carrying it goes out), so dismissing
    /// the alert there is final.
    private var lastCommandError: String?

    /// What a watch command has just set on a directly-driven board. A
    /// command's reply does not update `BoardConnection.status` — only the
    /// status event that follows does — so for the same two seconds the
    /// phone's own Control Center overrides use, these stand in for it.
    private struct DirectOverride {
        var mode: String?
        var colorHex: String?
        var faceIndex: Int?
        var until: Date = .distantPast
    }
    private var directOverrides: [ObjectIdentifier: DirectOverride] = [:]

    /// The units of a directly-driven mirror group as a run of crown turns
    /// began (F1): every board moves by the same step from where it was, so
    /// the differences between them stay. It lapses two seconds after the
    /// last turn, like the phone slider's.
    private struct DirectBrightnessGesture {
        let boards: [ObjectIdentifier]
        let masterStart: Int
        let starts: [ObjectIdentifier: RelativeBrightness.Start]
        var usedAt: Date
    }
    private var directBrightnessGesture: DirectBrightnessGesture?
    private var directOverrideExpiry: Task<Void, Never>?

    init(deps: Dependencies) {
        self.deps = deps
    }

    // MARK: Lifecycle

    /// Installs the WatchConnectivity delegate and starts mirroring state.
    /// No-op on devices without a paired-watch capability (iPad).
    func activate() {
        guard WCSession.isSupported(), session == nil else { return }
        let session = WCSession.default
        self.session = session
        relay.onPayload = { [weak self] data, targetID, reply in
            guard let command = try? WatchLinkCodec.decode(WatchCommand.self, from: data) else {
                reply?(Data())
                return
            }
            Task { @MainActor in
                guard let self else { reply?(Data()); return }
                if case .lipSyncStart = command {
                    // A start can block on the microphone permission prompt
                    // and outlive WatchConnectivity's reply timeout: answer
                    // now, and let the result reach the watch as a push.
                    reply?((try? WatchLinkCodec.encode(self.snapshot())) ?? Data())
                    await self.handle(command, shownTargetID: targetID)
                } else {
                    // Everything else replies with the state *after* the
                    // command, so the watch's optimistic toggle/value is
                    // confirmed rather than overwritten by a stale snapshot.
                    await self.handle(command, shownTargetID: targetID)
                    reply?((try? WatchLinkCodec.encode(self.snapshot())) ?? Data())
                    self.lastCommandError = nil
                }
                self.publish(force: true)
            }
        }
        relay.onStateChange = { [weak self] in
            Task { @MainActor in self?.publish(force: true) }
        }
        session.delegate = relay
        session.activate()
        deps.controlCenter.loadDefaultsIfNeeded()
        observe()
    }

    // MARK: Target

    private enum Route {
        /// The phone's current board, driven through the shared Control Center
        /// model (which also covers the phone's group, whose boards are then
        /// all given the same output).
        case phoneActive(BoardConnection, groupSynced: Bool)
        /// One or more other boards, driven directly; nothing on the phone's
        /// screens changes except through the boards' own status echoes.
        case direct([BoardConnection], group: BoardGroup?)
    }

    private var phoneControlTarget: ControlTarget { deps.controlTarget() }

    /// The phone's Control Center routes prev/next/auto through the synced
    /// cycle only while a group is targeted *and* the phone's current board
    /// is one of its several members.
    private var phoneGroupSynced: Bool {
        if case .group = phoneControlTarget {
            return deps.groupAutoCycle.isSynced(around: deps.sessions.active.connection)
        }
        return false
    }

    private func members(of group: BoardGroup) -> [BoardSession] {
        group.members.compactMap { deps.sessions.session(matchingGroupMember: $0.physicalBoardID) }
    }

    private var targetedGroup: BoardGroup? {
        guard case .group(let id) = phoneControlTarget else { return nil }
        return deps.groupStore.groups.first { $0.id == id }
    }

    private func targetChoices() -> [WatchTargetChoice] {
        var choices: [WatchTargetChoice] = []
        let active = deps.sessions.active
        let phoneName: String
        if case .group(let id) = phoneControlTarget,
           let group = deps.groupStore.groups.first(where: { $0.id == id }), phoneGroupSynced {
            phoneName = group.name
        } else {
            phoneName = active.connection.deviceName ?? active.name
        }
        choices.append(WatchTargetChoice(id: WatchTargetChoice.phoneID, kind: .phone, name: phoneName,
                                         isConnected: active.connection.connectionState == .connected,
                                         connectedCount: 1, memberCount: 1))
        for session in deps.sessions.sessions where session.connection.connectionState == .connected {
            let boardName = session.connection.deviceName ?? session.name
            // F1: a board of the group the phone targets is named with it.
            let label = session.connection.boardIdentity.flatMap {
                BoardGroupLabel.membership(ofBoard: $0, target: targetedGroup, engaged: deps.engagedGroups())
            }
            choices.append(WatchTargetChoice(id: "board:\(session.id.uuidString)", kind: .board,
                                             name: label?.text(boardName: boardName) ?? boardName,
                                             isConnected: true, connectedCount: 1, memberCount: 1))
        }
        for group in deps.groupStore.groups {
            let connected = members(of: group).filter { $0.connection.connectionState == .connected }.count
            choices.append(WatchTargetChoice(id: "group:\(group.id.uuidString)", kind: .group, name: group.name,
                                             isConnected: connected > 0,
                                             connectedCount: connected, memberCount: group.members.count))
        }
        return choices
    }

    /// Resolves the watch's selection. A board that has since gone away (or
    /// a deleted group) resets the selection to following the phone and
    /// reports `resolved == false`: the snapshot then shows the phone's
    /// board, but a command that was aimed at the vanished target is
    /// dropped rather than executed on a board the user never chose.
    private func route() -> (route: Route, choice: WatchTargetChoice, resolved: Bool) {
        let choices = targetChoices()
        let phone = choices[0]
        let phoneRoute = Route.phoneActive(deps.sessions.active.connection, groupSynced: phoneGroupSynced)
        guard selectedTargetID != WatchTargetChoice.phoneID else { return (phoneRoute, phone, true) }
        guard let choice = choices.first(where: { $0.id == selectedTargetID }) else {
            selectedTargetID = WatchTargetChoice.phoneID
            return (phoneRoute, phone, false)
        }
        switch choice.kind {
        case .phone:
            return (phoneRoute, phone, true)
        case .board:
            let raw = String(choice.id.dropFirst("board:".count))
            guard let session = deps.sessions.sessions.first(where: { $0.id.uuidString == raw }) else {
                selectedTargetID = WatchTargetChoice.phoneID
                return (phoneRoute, phone, false)
            }
            if session === deps.sessions.active {
                // The watch picked the phone's own board explicitly: same
                // path as following the phone, minus the group routing —
                // the user asked for *this board*, not the phone's group.
                return (.phoneActive(session.connection, groupSynced: false), choice, true)
            }
            return (.direct([session.connection], group: nil), choice, true)
        case .group:
            let raw = String(choice.id.dropFirst("group:".count))
            guard let id = UUID(uuidString: raw),
                  let group = deps.groupStore.groups.first(where: { $0.id == id }) else {
                selectedTargetID = WatchTargetChoice.phoneID
                return (phoneRoute, phone, false)
            }
            // The phone's own synced group: reuse its cycle so every member
            // keeps receiving identical frames.
            if phoneControlTarget == .group(id), phoneGroupSynced {
                return (.phoneActive(deps.sessions.active.connection, groupSynced: true), choice, true)
            }
            let connections = members(of: group)
                .filter { $0.connection.connectionState == .connected }
                .map(\.connection)
            return (.direct(connections, group: group), choice, true)
        }
    }

    /// Where brightness, colour and auto interval go. The Control Center
    /// model gives them to the boards the phone has selected, so it is only
    /// the path while the watch is showing those: with a group selected on
    /// the phone and the watch on one board, that board is written itself.
    private func settingsRoute(_ route: Route) -> Route {
        guard case .phoneActive(let connection, groupSynced: false) = route,
              case .group = phoneControlTarget else { return route }
        return .direct([connection], group: nil)
    }

    /// The connected boards of a directly-driven mirror group, which have a
    /// brightness each. A stitch is one unit and a single board has one.
    private func independentBrightnessBoards(_ route: Route) -> [BoardConnection]? {
        guard case .direct(let connections, let group?) = route, group.mode == .mirror else { return nil }
        let connected = connections.filter { $0.connectionState == .connected }
        return connected.count > 1 ? connected : nil
    }

    private func brightnessStart(of connection: BoardConnection) -> RelativeBrightness.Start {
        let renderer = connection.status?.renderer
        let low = renderer?.brightnessMin ?? RinaLinkConstants.brightnessMin
        let high = renderer?.brightnessMax ?? RinaLinkConstants.brightnessMax
        return RelativeBrightness.Start(value: renderer?.brightness ?? RinaLinkConstants.brightnessDefault,
                                        range: low...max(low, high))
    }

    /// What each board gets when the master stands at `master`.
    private func relativeBrightness(master: Int, boards: [BoardConnection]) -> [ObjectIdentifier: Int] {
        let keys = boards.map(ObjectIdentifier.init)
        if let gesture = directBrightnessGesture,
           gesture.boards == keys, Date().timeIntervalSince(gesture.usedAt) <= 2 {
            directBrightnessGesture?.usedAt = Date()
        } else {
            let starts = Dictionary(uniqueKeysWithValues: boards.map { (ObjectIdentifier($0), brightnessStart(of: $0)) })
            let mean = RelativeBrightness.mean(starts.values.map(\.value)) ?? master
            directBrightnessGesture = DirectBrightnessGesture(boards: keys, masterStart: mean, starts: starts, usedAt: Date())
        }
        guard let gesture = directBrightnessGesture else { return [:] }
        let delta = master - gesture.masterStart
        return gesture.starts.mapValues { RelativeBrightness.moved([$0], by: delta)[0] }
    }

    /// The phone's synced group, when that is what the route drives.
    private var phoneSyncedGroup: BoardGroup? {
        guard phoneGroupSynced, case .group(let id) = phoneControlTarget else { return nil }
        return deps.groupStore.groups.first { $0.id == id }
    }

    /// True while the group coordinator is driving (or holding paused) a
    /// group-timed scroll for `group` — the only scroll a synced group has.
    private func groupScrollActive(_ group: BoardGroup) -> Bool {
        deps.groupCoordinator.activeGroupID == group.id
            && (deps.groupCoordinator.isPlaying || deps.groupCoordinator.isPaused)
    }

    // MARK: Snapshot

    /// The phone's current view of the watch's target. Every property read
    /// here is observable, so `observe()` re-publishes on any change.
    func snapshot() -> WatchBoardSnapshot {
        let (route, choice, _) = route()
        let connection: BoardConnection?
        let groupSynced: Bool
        switch route {
        case .phoneActive(let c, let synced):
            connection = c
            groupSynced = synced
        case .direct(let connections, _):
            connection = connections.first
            groupSynced = false
        }
        let status = connection?.status
        let renderer = status?.renderer
        let isConnected = connection?.connectionState == .connected
        let model = deps.controlCenter

        let board = WatchBoardSnapshot.Board(
            name: choice.name,
            isConnected: choice.kind == .group ? choice.isConnected : isConnected,
            batteryPercent: {
                if case .level(let percent)? = connection?.batteryReading { return percent }
                return nil
            }(),
            isCharging: connection?.isBatteryCharging ?? false,
            connectedCount: choice.connectedCount,
            memberCount: choice.memberCount
        )

        // The phone's own board reads through the Control Center drafts, so
        // the watch shows the same value the phone's slider does mid-drag.
        let usesPhoneDrafts: Bool
        if case .phoneActive = route { usesPhoneDrafts = true } else { usesPhoneDrafts = false }
        let brightness: Int
        if usesPhoneDrafts {
            brightness = model.draftBrightness
        } else if let boards = independentBrightnessBoards(route) {
            // The master stands at the mean while the boards differ.
            brightness = RelativeBrightness.mean(boards.map { brightnessStart(of: $0).value })
                ?? RinaLinkConstants.brightnessDefault
        } else {
            brightness = renderer?.brightness ?? RinaLinkConstants.brightnessDefault
        }
        let intervalSeconds = usesPhoneDrafts ? model.autoIntervalDraft
            : Double(renderer?.autoIntervalMs ?? RinaLinkConstants.autoIntervalDefaultMs) / 1000
        let pending = usesPhoneDrafts ? nil : directOverride(for: connection)
        let colorHex = usesPhoneDrafts ? model.colorHexDraft
            : (pending?.colorHex ?? renderer?.color ?? model.colorHexDraft)
        let isAuto: Bool
        // Following the phone reads its scope; a board picked directly reads
        // its own membership of the cycle.
        let cycling = connection.map { usesPhoneDrafts ? deps.groupAutoCycle.isCycling(around: $0)
                                                      : deps.groupAutoCycle.isCycling($0) } ?? false
        if cycling {
            isAuto = true
        } else if groupSynced {
            isAuto = false
        } else if usesPhoneDrafts {
            isAuto = model.isAutoMode(status: status)
        } else {
            isAuto = (pending?.mode ?? renderer?.mode) == "auto"
        }
        let faceIndex = usesPhoneDrafts ? model.effectiveFaceIndex(status: status)
            : (pending?.faceIndex ?? renderer?.autoFaceIndex)

        let controls = WatchBoardSnapshot.Controls(
            brightnessRaw: brightness,
            brightnessMin: RinaLinkConstants.brightnessMin,
            brightnessMax: RinaLinkConstants.brightnessMax,
            isAutoMode: isAuto,
            autoIntervalSeconds: intervalSeconds,
            autoIntervalMinSeconds: Double(RinaLinkConstants.autoIntervalMinMs) / 1000,
            autoIntervalMaxSeconds: Double(RinaLinkConstants.autoIntervalMaxMs) / 1000,
            colorHex: colorHex,
            faceIndex: faceIndex,
            faceCount: renderer?.autoFaceCount,
            presets: (model.colorPresets?.parents ?? []).map {
                .init(name: ColorPresets.displayName($0.name), hex: $0.color)
            },
            isScrollActive: groupSynced
                ? phoneSyncedGroup.map(groupScrollActive) == true
                : isConnected && renderer?.firmwareScrollActive == true,
            scrollFps: TextViewModel.boardFps(intervalMs: renderer?.scrollIntervalMs, uiFps: renderer?.uiFps)
                ?? renderer?.scrollFps,
            scrollFpsMin: RinaLinkConstants.scrollFpsMin,
            scrollFpsMax: RinaLinkConstants.scrollFpsMax
        )

        let lip = deps.lipSync
        let permission: WatchBoardSnapshot.LipSync.Permission
        switch lip.permission {
        case .undetermined: permission = .undetermined
        case .granted: permission = .granted
        case .denied: permission = .denied
        }
        let lipSyncAvailable: Bool
        switch route {
        case .phoneActive: lipSyncAvailable = true
        case .direct(let connections, _): lipSyncAvailable = connections.count == 1
        }
        let lipSync = WatchBoardSnapshot.LipSync(
            isRunning: lip.isRunning,
            isStarting: lip.isStarting,
            canEditOptions: lip.canEditOptions,
            sensitivityDb: Double(lip.sensitivityDb),
            sensitivityMinDb: Self.sensitivityRange.lowerBound,
            sensitivityMaxDb: Self.sensitivityRange.upperBound,
            permission: permission,
            isAvailable: lipSyncAvailable
        )

        return WatchBoardSnapshot(
            targets: targetChoices(),
            selectedTargetID: selectedTargetID,
            board: board,
            controls: controls,
            lipSync: lipSync,
            errorMessage: lastCommandError
        )
    }

    /// The same span as the Lip Sync tab's 麦克风灵敏度 slider.
    static let sensitivityRange: ClosedRange<Double> = -70...(-10)

    // MARK: Commands

    /// `shownTargetID` is the target the watch had on screen when it sent
    /// the command (`nil` from a watch build that does not say).
    func handle(_ command: WatchCommand, shownTargetID: String? = nil) async {
        lastCommandError = nil
        if case .selectTarget(let id) = command {
            selectedTargetID = id
            _ = route() // validates, falling back to the phone if unknown
            return
        }
        let (route, _, resolved) = route()
        // The target the watch was showing is gone (board dropped, group
        // deleted): the selection has just been reset, and this command was
        // never meant for the board it would now land on.
        guard resolved else { return }
        // Usually that reset has already been consumed by `snapshot()` (the
        // observation runs as soon as the board drops), so `resolved` alone
        // cannot tell: until the new snapshot reaches the watch, its commands
        // still name the old target.
        if let shownTargetID, shownTargetID != selectedTargetID { return }
        switch command {
        case .requestState, .selectTarget:
            return
        case .setBrightness(let raw):
            if let boards = independentBrightnessBoards(settingsRoute(route)) {
                let values = relativeBrightness(master: raw, boards: boards)
                await forEach(settingsRoute(route), phone: { _, _, _ in },
                              direct: { c in
                                  let value = values[ObjectIdentifier(c)] ?? raw
                                  _ = try await c.command(.setBrightness(raw: Self.clamp(
                                      value, RinaLinkConstants.brightnessMin, RinaLinkConstants.brightnessMax)))
                              })
                return
            }
            await forEach(settingsRoute(route),
                          phone: { model, c, _ in model.setBrightness(raw, connection: c) },
                          direct: { c in _ = try await c.command(.setBrightness(raw: Self.clamp(raw, RinaLinkConstants.brightnessMin, RinaLinkConstants.brightnessMax))) })
        case .stepFace(let direction):
            if case .direct(_, .some(_)) = route {
                lastCommandError = String(localized: "多板组未同步时无法从手表切换表情")
                return
            }
            await forEach(route,
                          phone: { model, c, synced in
                              await model.step(face: direction, connection: c, groupSynced: synced, cycler: self.deps.groupAutoCycle)
                          },
                          direct: { c in try await self.step(direction: direction, on: c) })
        case .setAutoMode(let enabled):
            if enabled, case .direct(_, .some(_)) = route {
                lastCommandError = String(localized: "多板组未同步时无法从手表开启自动播放")
                return
            }
            await forEach(route,
                          phone: { model, c, synced in
                              await model.applyAutoMode(enabled, connection: c, groupSynced: synced, cycler: self.deps.groupAutoCycle)
                          },
                          direct: { c in try await self.setAutoMode(enabled, on: c) })
        case .setAutoInterval(let seconds):
            await forEach(settingsRoute(route),
                          phone: { model, c, _ in model.setAutoInterval(seconds, connection: c) },
                          direct: { c in
                              let ms = Self.clamp(Int((seconds * 1000).rounded()),
                                                  RinaLinkConstants.autoIntervalMinMs, RinaLinkConstants.autoIntervalMaxMs)
                              _ = try await c.command(.setAutoInterval(ms: ms))
                          })
        case .setColor(let hex):
            guard let (r, g, b) = RGBHex.parseHex(hex) else { return }
            let normalized = RGBHex.formatHex(r: r, g: g, b: b)
            await forEach(settingsRoute(route),
                          phone: { model, c, _ in await model.setColor(hex: normalized, connection: c) },
                          direct: { c in
                              try await self.overriding(c, { $0.colorHex = normalized }) {
                                  _ = try await c.command(.setColor(hex: normalized))
                              }
                          })
        case .setScrollFps(let fps):
            let clamped = Self.clamp(fps, RinaLinkConstants.scrollFpsMin, RinaLinkConstants.scrollFpsMax)
            if case .direct(_, let group?) = route, groupScrollActive(group) {
                deps.text.requestedFps = Double(clamped)
                await deps.groupCoordinator.updatePlayback(group: group, fps: clamped, loop: nil)
                return
            }
            await forEach(route,
                          phone: { _, c, synced in
                              if synced {
                                  // A stitched group scroll is re-anchored as
                                  // one unit; retuning one board alone
                                  // would tear the stitch apart.
                                  guard let group = self.phoneSyncedGroup, self.groupScrollActive(group) else { return }
                                  self.deps.text.requestedFps = Double(clamped)
                                  await self.deps.groupCoordinator.updatePlayback(group: group, fps: clamped, loop: nil)
                                  return
                              }
                              // The Text tab owns this board's scroll: retune
                              // through it so its speed slider follows.
                              if self.deps.text.boundTimelineId != nil {
                                  self.deps.text.setRequestedFps(Double(clamped), connection: c)
                              } else if c.status?.renderer?.firmwareScrollActive == true {
                                  try await Self.setScrollFps(clamped, on: c)
                              }
                          },
                          direct: { c in
                              guard c.status?.renderer?.firmwareScrollActive == true else { return }
                              try await Self.setScrollFps(clamped, on: c)
                          })
        case .lipSyncStart:
            guard let connection = lipSyncConnection(for: route) else {
                lastCommandError = String(localized: "多板组未同步时无法从手表开始口型同步")
                return
            }
            // `LipSyncModel` closes the mouth on the board it was started
            // on, whoever started it and wherever the watch points now.
            if deps.lipSync.isRunning { deps.lipSync.stop() }
            await deps.lipSync.start(connection: connection)
        case .lipSyncStop:
            deps.lipSync.stop()
        case .setLipSyncSensitivity(let db):
            guard deps.lipSync.canEditOptions else { return }
            deps.lipSync.sensitivityDb = Float(min(Self.sensitivityRange.upperBound,
                                                   max(Self.sensitivityRange.lowerBound, db)))
        }
    }

    private func lipSyncConnection(for route: Route) -> BoardConnection? {
        switch route {
        case .phoneActive(let c, _): return c
        case .direct(let connections, _): return connections.count == 1 ? connections.first : nil
        }
    }

    /// Runs a command down whichever route the target resolves to. Direct
    /// boards run concurrently and independently: one member failing must not
    /// stop the others.
    private func forEach(
        _ route: Route,
        phone: @MainActor (BoardControlCenterModel, BoardConnection, _ groupSynced: Bool) async throws -> Void,
        direct: @escaping @MainActor @Sendable (BoardConnection) async throws -> Void
    ) async {
        switch route {
        case .phoneActive(let connection, let synced):
            guard connection.connectionState == .connected else { return }
            do {
                try await phone(deps.controlCenter, connection, synced)
            } catch is CancellationError {
            } catch RatePumpError.dropped {
            } catch {
                lastCommandError = RinaErrorText.message(for: error)
            }
        case .direct(let connections, _):
            // One task per member, all awaited: members run concurrently and
            // independently, so one failing (or stalling) never stops the rest.
            let tasks = connections
                .filter { $0.connectionState == .connected }
                .map { connection in
                    Task { @MainActor () -> String? in
                        do {
                            try await direct(connection)
                            return nil
                        } catch is CancellationError {
                            return nil
                        } catch RatePumpError.dropped {
                            return nil
                        } catch {
                            return RinaErrorText.message(for: error)
                        }
                    }
                }
            var firstError: String?
            for task in tasks {
                if let message = await task.value, firstError == nil { firstError = message }
            }
            lastCommandError = firstError
        }
    }

    // MARK: Direct board operations (mirror `BoardControlCenterModel`)

    private static func clamp(_ value: Int, _ low: Int, _ high: Int) -> Int {
        min(high, max(low, value))
    }

    private func directOverride(for connection: BoardConnection?) -> DirectOverride? {
        guard let connection, let entry = directOverrides[ObjectIdentifier(connection)],
              Date() < entry.until else { return nil }
        return entry
    }

    /// Runs a direct command with its outcome already showing: set before
    /// the send, so a second command arriving mid-flight sees what the first
    /// one asked for, and dropped again if the board refuses.
    private func overriding(_ connection: BoardConnection, _ change: (inout DirectOverride) -> Void,
                            operation: @MainActor () async throws -> Void) async throws {
        let key = ObjectIdentifier(connection)
        let now = Date()
        directOverrides = directOverrides.filter { now < $0.value.until }
        var entry = directOverrides[key] ?? DirectOverride()
        change(&entry)
        entry.until = now.addingTimeInterval(2)
        directOverrides[key] = entry
        do {
            try await operation()
        } catch {
            directOverrides[key] = nil
            throw error
        }
        // Nothing observable changes when the window closes; publish once
        // more then, in case the board did not end up where it was told to.
        directOverrideExpiry?.cancel()
        directOverrideExpiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.publish()
        }
    }

    private func setAutoMode(_ enabled: Bool, on connection: BoardConnection) async throws {
        // A board in the synced cycle is not in firmware auto: turning auto
        // off takes it out of the cycle, which goes on for the others.
        if deps.groupAutoCycle.isCycling(connection) {
            if !enabled { deps.groupAutoCycle.stop(on: [OutputGroup.Member(connection)]) }
            return
        }
        let mode = enabled ? "auto" : "manual"
        let current = directOverride(for: connection)?.mode ?? connection.status?.renderer?.mode
        guard (current == "auto") != enabled else { return }
        let token = connection.arbiter.request(enabled ? .automatic : .manual, on: connection, by: .watch).token
        try await overriding(connection, { $0.mode = mode }) {
            try await connection.withOutput(token) { _ = try await connection.command(.setMode(mode: mode)) }
        }
    }

    private func step(direction: Int, on connection: BoardConnection) async throws {
        let token = connection.arbiter.request(.manual, on: connection, by: .watch).token
        if connection.status?.renderer?.firmwareScrollActive == true {
            try await connection.withOutput(token) {
                _ = try await connection.command(.stopScroll(restoreAuto: false, clear: false))
            }
        }
        let button = direction > 0 ? "B1" : "B2"
        let next: Int?
        if let count = connection.status?.renderer?.autoFaceCount, count > 0 {
            let current = directOverride(for: connection)?.faceIndex
                ?? connection.status?.renderer?.autoFaceIndex ?? 0
            next = ((current + direction) % count + count) % count
        } else {
            next = nil
        }
        try await overriding(connection, { if let next { $0.faceIndex = next } }) {
            try await connection.withOutput(token) { _ = try await connection.command(.button(button: button)) }
        }
    }

    /// Retunes a scroll already on the board without claiming its output —
    /// taking the lease would pause whatever feature is driving it.
    private static func setScrollFps(_ fps: Int, on connection: BoardConnection) async throws {
        let intervalMs = ScrollRasterizer.intervalMs(forFps: fps)
        _ = try await connection.command(.setScrollInterval(intervalMs: intervalMs, fps: fps))
    }

    // MARK: Publishing

    /// Re-reads the snapshot under observation tracking and schedules a
    /// publish on the first change, then re-arms.
    private func observe() {
        withObservationTracking {
            _ = snapshot()
        } onChange: { [weak self] in
            Task { @MainActor in self?.snapshotDidChange() }
        }
    }

    private var pendingSince: ContinuousClock.Instant?

    private func snapshotDidChange() {
        observe()
        // Coalesce bursts (a slider drag, a status echo train) into one
        // update, but never starve: a stream of changes faster than the
        // debounce still publishes at least twice a second.
        let now = ContinuousClock.now
        let since = pendingSince ?? now
        pendingSince = since
        if now - since >= .milliseconds(500) {
            publishTask?.cancel()
            publish()
            return
        }
        publishTask?.cancel()
        publishTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.publish()
        }
    }

    /// Pushes the snapshot: `applicationContext` so the watch app sees the
    /// latest state whenever it next opens, plus a live message while it is
    /// reachable. Skipped when nothing changed.
    func publish(force: Bool = false) {
        pendingSince = nil
        // Not gated on `isWatchAppInstalled`: the flag lags behind reality
        // (it only flips once the watch has spoken, and a simulator pair
        // never sets it), and both sends below already fail harmlessly when
        // there is no counterpart.
        guard let session, session.activationState == .activated, session.isPaired else { return }
        let snap = snapshot()
        guard force || snap != lastPublished else { return }
        lastPublished = snap
        // The error rode along once; the next snapshot must not re-raise it.
        lastCommandError = nil
        guard let data = try? WatchLinkCodec.encode(snap) else { return }
        let envelope = WatchLinkCodec.envelope(data)
        try? session.updateApplicationContext(envelope)
        if session.isReachable {
            session.sendMessage(envelope, replyHandler: nil, errorHandler: nil)
        }
    }
}
