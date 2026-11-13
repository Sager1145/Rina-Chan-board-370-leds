import Foundation
import RinaCore

/// One connected board the log can take firmware lines from.
@MainActor
struct DebugLogLink {
    let board: DebugLogBoard
    let connection: BoardConnection

    /// Changes when the board reconnects: a subscription belongs to one link.
    var key: String { "\(ObjectIdentifier(connection).hashValue)-\(connection.connectionGeneration)" }
}

/// The app's one log: lines the app writes about itself or about a board,
/// and the firmware log of every connected board, each line carrying the
/// board it came from.
///
/// App-scoped. It keeps collecting while its page is closed, so a problem
/// that shows up on another tab is in the log when the user comes back.
@Observable @MainActor
final class DebugLogStore {
    static let capacity = 2_000
    /// How long a burst of lines is gathered before the page is told.
    static let flushInterval: Duration = .milliseconds(75)

    // MARK: Buffer

    /// Ground truth. Not observed: a line is appended here at once, and the
    /// published arrays below follow on a coalesced schedule, so a burst of
    /// firmware lines is one SwiftUI update instead of one per line.
    @ObservationIgnored private var ring = RingBuffer<DebugLogEntry>(capacity: DebugLogStore.capacity)
    @ObservationIgnored private var nextID = 0
    /// Appended since the last flush, for `visible` to take without going
    /// over the whole buffer again.
    @ObservationIgnored private var pending: [DebugLogEntry] = []
    @ObservationIgnored private var knownTags: Set<String> = []
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private var appendedWhilePaused = 0

    /// Every buffered line, oldest first, as of the last flush.
    private(set) var entries: [DebugLogEntry] = []
    /// The lines the page shows, oldest first. Stored and rewritten when an
    /// input changes, not computed on read: a flush that adds matching lines
    /// has to invalidate the page.
    private(set) var visible: [DebugLogEntry] = []
    /// The firmware tags seen so far, sorted, for the tag filter.
    private(set) var tags: [String] = []
    /// The boards the log can be narrowed to: every connected board and every
    /// board a buffered line names.
    private(set) var boards: [DebugLogBoard] = []

    var filter = DebugLogFilter() {
        didSet { if filter != oldValue { recomputeVisible() } }
    }

    /// Freezes the page; lines keep being collected.
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            // Either way the page starts from everything logged so far.
            flush()
            appendedWhilePaused = 0
            newWhilePaused = 0
            frozen = isPaused ? entries : nil
            recomputeVisible()
        }
    }
    /// How many lines arrived since the page was paused.
    private(set) var newWhilePaused = 0
    /// What the page was showing from when it was paused.
    @ObservationIgnored private var frozen: [DebugLogEntry]?

    /// How many lines that left the buffer the page keeps for a reader who
    /// has scrolled up.
    static let heldLineLimit = capacity
    /// Set by the page while its reader has scrolled up from the newest line.
    /// Lines are then only added below: taking away the rows that left the
    /// buffer would slide the text out from under the reader. They go once
    /// the reader is back at the newest line, or past `heldLineLimit`.
    @ObservationIgnored var isHoldingPosition = false {
        didSet { if oldValue, !isHoldingPosition { flush() } }
    }

    // MARK: Writing

    func log(_ level: DebugLogLevel, _ message: String, source: DebugLogSource = .app,
             board: DebugLogBoard? = nil, tag: String? = nil) {
        let tag = tag.flatMap { $0.isEmpty ? nil : $0 }
        // A connected board goes by the name its link has now. The writer's
        // copy can be older (a firmware stream outlives a rename) or come
        // from another source, and would put two names for one board in the
        // lines and flip the board filter between them.
        let board = board.map { board in links.first { $0.board.id == board.id }?.board ?? board }
        let entry = DebugLogEntry(id: nextID, source: source, level: level, board: board, tag: tag, message: message)
        nextID += 1
        ring.append(entry)
        if isPaused {
            appendedWhilePaused += 1
        } else {
            pending.append(entry)
        }
        if let tag { knownTags.insert(tag) }
        if let board { remember(board) }
        scheduleFlush()
    }

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: Self.flushInterval)
            // A cancelled sleep returns at once; `flush()` cancelled it
            // because it has already published.
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Publishes what was logged since the last flush. Runs on its own
    /// schedule, and directly wherever the page must be exact (pause, tests).
    func flush() {
        flushTask?.cancel()
        flushTask = nil
        entries = ring.elements
        if tags.count != knownTags.count { tags = knownTags.sorted() }
        if isPaused {
            // The frozen page cannot change; only the count beside 继续 does.
            newWhilePaused = min(appendedWhilePaused, Self.capacity)
            return
        }
        // Only the new lines are filtered: with the buffer full and a search
        // typed, going over every line on each flush is the page's main cost.
        // A burst longer than the buffer has already lost its first lines.
        let oldest = entries.first?.id ?? nextID
        let added = pending.filter { $0.id >= oldest && filter.matches($0) }
        pending.removeAll(keepingCapacity: true)
        let dropped = isHoldingPosition
            ? max(0, visible.count + added.count - Self.capacity - Self.heldLineLimit)
            : visible.prefix { $0.id < oldest }.count
        guard dropped > 0 || !added.isEmpty else { return }
        visible.removeFirst(dropped)
        visible.append(contentsOf: added)
    }

    private func recomputeVisible() {
        pending.removeAll(keepingCapacity: true)
        // Not `entries`: it is as old as the last flush, and the lines logged
        // since are no longer pending, so nothing else would bring them in.
        if frozen == nil { entries = ring.elements }
        visible = (frozen ?? entries).filter(filter.matches)
    }

    func clear() {
        ring.removeAll()
        pending.removeAll()
        knownTags.removeAll()
        appendedWhilePaused = 0
        newWhilePaused = 0
        entries = []
        tags = []
        if frozen != nil { frozen = [] }
        // Only the connected boards are left to choose from.
        boards = links.map(\.board)
        var filter = filter
        filter.tag = nil
        if let id = filter.boardID, !boards.contains(where: { $0.id == id }) { filter.boardID = nil }
        self.filter = filter
        recomputeVisible()
    }

    private func remember(_ board: DebugLogBoard) {
        if let index = boards.firstIndex(where: { $0.id == board.id }) {
            if boards[index].name != board.name { boards[index].name = board.name }
        } else {
            boards.append(board)
        }
    }

    // MARK: Export

    /// The whole buffer with passwords and tokens hidden, built off the main
    /// actor.
    func redactedText() async -> String {
        let snapshot = ring.elements
        return await Task.detached(priority: .userInitiated) {
            DebugLogExporter.redactedText(snapshot)
        }.value
    }

    // MARK: Firmware log

    enum FirmwareLogState: Equatable {
        case subscribing
        case on
        case failed(String)
    }

    /// The user's switch. On, every connected board's firmware log is taken,
    /// including boards that connect later, whichever page is on screen.
    private(set) var isFirmwareLogEnabled = false
    /// Per board, while the switch is on.
    private(set) var firmwareStates: [UUID: FirmwareLogState] = [:]

    @ObservationIgnored private var links: [DebugLogLink] = []
    @ObservationIgnored private var firmwareTasks: [UUID: FirmwareTask] = [:]

    private struct FirmwareTask {
        let key: String
        let link: DebugLogLink
        let task: Task<Void, Never>
    }

    func setFirmwareLogEnabled(_ enabled: Bool) {
        guard enabled != isFirmwareLogEnabled else { return }
        isFirmwareLogEnabled = enabled
        if enabled {
            syncFirmwareLog()
        } else {
            for running in firmwareTasks.values {
                running.task.cancel()
                unsubscribe(running.link)
            }
            firmwareTasks = [:]
            firmwareStates = [:]
        }
    }

    /// The boards that are connected now. Called whenever that set, or one of
    /// its links, changes.
    func updateLinks(_ links: [DebugLogLink]) {
        self.links = links
        links.forEach { remember($0.board) }
        if isFirmwareLogEnabled { syncFirmwareLog() }
    }

    /// The first failure, named by its board, for the page's status line.
    var firmwareLogFailure: (board: DebugLogBoard, message: String)? {
        for link in links {
            if case .failed(let message) = firmwareStates[link.board.id] { return (link.board, message) }
        }
        return nil
    }

    var firmwareLogBoardCount: Int { firmwareStates.values.count { $0 == .on } }

    private func syncFirmwareLog() {
        let wanted = Dictionary(links.map { ($0.board.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, running) in firmwareTasks where wanted[id]?.key != running.key {
            // No unsubscribe: the link is gone, or it is a new link of the
            // same board, where a late "off" would undo the new "on".
            running.task.cancel()
            firmwareTasks[id] = nil
            firmwareStates[id] = nil
        }
        for (id, link) in wanted where firmwareTasks[id] == nil {
            subscribe(link)
        }
    }

    private func subscribe(_ link: DebugLogLink) {
        let board = link.board
        let connection = link.connection
        firmwareStates[board.id] = .subscribing
        let task = Task { [weak self] in
            // Listening before asking: the board may log as soon as it
            // accepts the subscription.
            let events = connection.events()
            do {
                let reply = try await connection.command(.logSubscribe(on: true))
                guard !Task.isCancelled else { return }
                guard reply.ok else {
                    self?.firmwareStates[board.id] = .failed(
                        reply.error.map { RinaErrorText.boardMessage($0, code: reply.code) }
                            ?? NSLocalizedString("固件拒绝订阅", comment: "debug firmware log subscription rejected"))
                    return
                }
                self?.firmwareStates[board.id] = .on
                // `self` is resolved per event: this task is held by the
                // store, so holding the store across the stream's awaits
                // would keep both alive.
                for await event in events {
                    guard !Task.isCancelled, let self else { return }
                    if case .log(let line) = event {
                        self.log(DebugLogLevel(firmwareLevel: line.level), line.msg ?? "",
                                 source: .firmware, board: board, tag: line.tag)
                    }
                }
                guard !Task.isCancelled else { return }
                self?.firmwareStates[board.id] = .failed(
                    NSLocalizedString("固件日志流已停止", comment: "debug firmware log stream ended"))
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                self?.firmwareStates[board.id] = .failed(RinaErrorText.message(for: error))
            }
        }
        firmwareTasks[board.id] = FirmwareTask(key: link.key, link: link, task: task)
    }

    private func unsubscribe(_ link: DebugLogLink) {
        guard link.connection.connectionState == .connected else { return }
        Task { [weak self] in
            do {
                _ = try await link.connection.command(.logSubscribe(on: false))
            } catch is CancellationError {
            } catch {
                self?.log(.warn, String(format: NSLocalizedString("关闭固件日志订阅失败：%@", comment: "debug firmware log unsubscribe failed"), RinaErrorText.message(for: error)),
                          board: link.board)
            }
        }
    }
}
