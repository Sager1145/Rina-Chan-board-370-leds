import Foundation
import UIKit
import RinaCore

// MARK: - JSON helpers

enum DebugJSON {
    static func prettyString(from object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let string = String(data: data, encoding: .utf8) else { return "{}" }
        return string
    }

    static func prettyString(from data: Data) -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else {
            return String(data: data, encoding: .utf8) ?? ""
        }
        return prettyString(from: obj)
    }

    /// Flattens an arbitrary JSON document into dot-path key/value rows, used
    /// for the Debug device-overview grid (C2) so every field the firmware
    /// returns is visible, not just the ones `DeviceStatus` declares.
    static func flatten(_ data: Data) -> [(key: String, value: String)] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var rows: [(String, String)] = []
        flattenValue(obj, prefix: "", into: &rows)
        return rows
    }

    private static func flattenValue(_ value: Any, prefix: String, into rows: inout [(String, String)]) {
        if let dict = value as? [String: Any] {
            for key in dict.keys.sorted() {
                let newPrefix = prefix.isEmpty ? key : "\(prefix).\(key)"
                flattenValue(dict[key] ?? NSNull(), prefix: newPrefix, into: &rows)
            }
        } else if let arr = value as? [Any] {
            let hasContainer = arr.contains { $0 is [String: Any] || $0 is [Any] }
            if hasContainer {
                for (i, v) in arr.enumerated() {
                    flattenValue(v, prefix: "\(prefix)[\(i)]", into: &rows)
                }
            } else {
                rows.append((prefix, arr.map { "\($0)" }.joined(separator: ", ")))
            }
        } else if value is NSNull {
            rows.append((prefix, "—"))
        } else {
            rows.append((prefix, "\(value)"))
        }
    }
}

// MARK: - Test pattern generation (C7/C8)

enum DebugPattern: String, CaseIterable, Identifiable {
    case off, checker, border, saved, allOn

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return NSLocalizedString("全部熄灭", comment: "debug test pattern")
        case .checker: return NSLocalizedString("棋盘", comment: "debug test pattern")
        case .border: return NSLocalizedString("边框", comment: "debug test pattern")
        case .saved: return NSLocalizedString("当前保存表情", comment: "debug test pattern")
        case .allOn: return NSLocalizedString("全部点亮", comment: "debug test pattern")
        }
    }

    var sendReason: String {
        switch self {
        case .off: return "debug_off"
        case .allOn: return "debug_on"
        case .checker: return "debug_checker"
        case .border: return "debug_border"
        case .saved: return "debug_saved"
        }
    }

    func frame(savedFrame: PackedFrame) -> PackedFrame {
        var f = PackedFrame()
        switch self {
        case .off:
            break
        case .allOn:
            f.fill()
        case .checker:
            for y in 0..<MatrixGeometry.rows {
                guard let xr = MatrixGeometry.validXRange(row: y) else { continue }
                for x in xr where (x + y) % 2 == 0 {
                    if let idx = MatrixGeometry.ledIndex(x: x, y: y) { f.set(idx) }
                }
            }
        case .border:
            for y in 0..<MatrixGeometry.rows {
                guard let xr = MatrixGeometry.validXRange(row: y) else { continue }
                for x in xr {
                    let onEdge = x == xr.lowerBound || x == xr.upperBound || y == 0 || y == MatrixGeometry.rows - 1
                    if onEdge, let idx = MatrixGeometry.ledIndex(x: x, y: y) { f.set(idx) }
                }
            }
        case .saved:
            f = savedFrame
        }
        return f
    }
}

// MARK: - Packed frame lab parsing (C9)

enum DebugPackedParse {
    static func parse(_ text: String) -> PackedFrame? {
        try? PackedFrame.parse(text: text)
    }
}

struct DebugRawField: Identifiable {
    let source: String
    let key: String
    let value: String
    var id: String { "\(source).\(key)" }
}

// MARK: - View model

@Observable
@MainActor
final class DebugViewModel {
    // C1 preview
    var debugFrame = PackedFrame()
    private(set) var isLocalPatternActive = false

    // C2 device overview
    var statusRows: [(key: String, value: String)] = []
    var powerRows: [(key: String, value: String)] = []
    var statusRawText = ""
    var powerRawText = ""
    var statusSnapshot: DeviceStatus?
    var powerSnapshot: PowerStatus?
    var deviceInfo: DeviceInfo?
    var estimatedWatts: Double?
    var statusUpdatedAt: Date?
    var powerUpdatedAt: Date?
    var deviceInfoUpdatedAt: Date?
    var isRefreshingOverview = false
    var rawFieldSearch = ""

    // C3 firmware health
    var pingMs: Double?
    var commandAttempts = 0
    var commandRejected = 0
    var commandFailures = 0
    var frameAttempts = 0
    var frameFailures = 0
    var lastLocalError: String?

    // C4 power panel local ADC simulation (display only)
    var simAdcRaw: Double = 2048
    var simAdcRef: Double = 3.3
    var simADCVoltage: Double { (simAdcRaw / 4095.0) * simAdcRef }

    // C9 packed-frame lab
    var packedLabText: String = ""
    var packedLabValid: PackedFrame?
    var packedLabError: String?

    // C10 log
    /// The app's log. Lines from this page are written to it under the board
    /// the page is about.
    let logStore: DebugLogStore
    /// The config board, while it has a session.
    @ObservationIgnored var logBoard: DebugLogBoard?

    init(log: DebugLogStore) {
        logStore = log
    }

    /// With a log of its own, for use outside Settings.
    convenience init() {
        self.init(log: DebugLogStore())
    }

    var selectedPattern: DebugPattern?

    var monitorInput = "get_info" {
        // A confirmation covers the text it was given for, nothing later.
        didSet { if monitorInput != oldValue { monitorDestructiveConfirmed = false } }
    }
    var monitorDestructiveConfirmed = false
    var isMonitorSending = false
    private var monitorRing = RingBuffer<DebugLogEntry>(capacity: 500)
    @ObservationIgnored private var nextMonitorID = 0
    /// O(1): checks the ring buffer directly instead of materializing
    /// `monitorEntries` (which is O(n)) just to test emptiness.
    var isMonitorEntriesEmpty: Bool { monitorRing.isEmpty }
    /// Materializes the ring buffer's contents. O(n) — call once per view
    /// body pass and reuse the result rather than reading this repeatedly.
    var monitorEntries: [DebugLogEntry] {
        monitorRing.elements
    }

    func clearMonitor() {
        monitorRing.removeAll()
    }

    var filteredRawRows: [DebugRawField] {
        let query = rawFieldSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = statusRows.map { DebugRawField(source: "STATUS", key: $0.key, value: $0.value) }
            + powerRows.map { DebugRawField(source: "POWER", key: $0.key, value: $0.value) }
        guard !query.isEmpty else { return rows }
        return rows.filter {
            $0.source.localizedCaseInsensitiveContains(query)
                || $0.key.localizedCaseInsensitiveContains(query)
                || $0.value.localizedCaseInsensitiveContains(query)
        }
    }

    // MARK: Logging

    func log(_ level: DebugLogLevel, _ message: String) {
        logStore.log(level, message, board: logBoard)
    }

    /// `log` with the board the page is about now. An operation that waits
    /// for a board takes this before it first waits, so its later lines go
    /// under the board it began with, not whichever the page shows then.
    private func boundLog() -> (DebugLogLevel, String) -> Void {
        let board = logBoard
        return { [logStore] level, message in logStore.log(level, message, board: board) }
    }

    /// A connection state worth a log line: the same board's link changed. A
    /// switch of the board the page shows is not one.
    static func isStateChange(from old: (board: ObjectIdentifier, state: BoardConnectionState),
                              to new: (board: ObjectIdentifier, state: BoardConnectionState)) -> Bool {
        old.board == new.board && old.state != new.state
    }

    @ObservationIgnored private var lastSessionKey: String?
    @ObservationIgnored private weak var snapshotConnection: BoardConnection?
    @ObservationIgnored private var snapshotEpoch = UUID()
    @ObservationIgnored private var overviewRefreshID: UUID?

    /// How old an overview may be before the page reloads it on appearing.
    static let overviewFreshness: TimeInterval = 10

    /// Called whenever the Debug page is built. A different session
    /// reloads; the same session only reloads a stale
    /// snapshot, so a resize that rebuilds the page sends nothing.
    func pageAppeared(sessionKey: String, connection: BoardConnection) async {
        if sessionKey != lastSessionKey {
            lastSessionKey = sessionKey
            snapshotConnection = connection
            snapshotEpoch = UUID()
            overviewRefreshID = nil
            isRefreshingOverview = false
            // The model outlives the page; never show one board's snapshot
            // as another's, which a disconnected board would otherwise do.
            clearSnapshots()
        } else if let updated = statusUpdatedAt,
                  Date().timeIntervalSince(updated) < Self.overviewFreshness {
            return
        }
        await refreshOverview(connection: connection)
    }

    /// The page is on screen without having been opened: its snapshots must
    /// not be those of the board it showed before. Cleared locally, nothing
    /// is asked of any board; opening the page loads this board's own.
    func pageShownPassively(sessionKey: String) {
        guard sessionKey != lastSessionKey else { return }
        lastSessionKey = sessionKey
        snapshotConnection = nil
        snapshotEpoch = UUID()
        overviewRefreshID = nil
        isRefreshingOverview = false
        clearSnapshots()
    }

    private func clearSnapshots() {
        statusRows = []
        powerRows = []
        statusRawText = ""
        powerRawText = ""
        statusSnapshot = nil
        powerSnapshot = nil
        deviceInfo = nil
        statusUpdatedAt = nil
        powerUpdatedAt = nil
        deviceInfoUpdatedAt = nil
        estimatedWatts = nil
    }

    func handleConnectionStateChange(_ state: BoardConnectionState) {
        log(.info, String(format: NSLocalizedString("连接状态：%@", comment: "debug connection state log"), Self.connectionStateLabel(state)))
    }

    private static func connectionStateLabel(_ state: BoardConnectionState) -> String {
        switch state {
        case .disconnected:
            return NSLocalizedString("未连接", comment: "debug connection state")
        case .connecting:
            return NSLocalizedString("连接中", comment: "debug connection state")
        case .connected:
            return NSLocalizedString("已连接", comment: "debug connection state")
        case .reconnecting(let attempt):
            return String(format: NSLocalizedString("重连中 · 第 %lld 次", comment: "debug reconnecting state"), Int64(attempt))
        case .failed(let message):
            return String(format: NSLocalizedString("连接失败：%@", comment: "debug failed connection state"), message)
        }
    }

    // MARK: C2/C3 refresh

    /// Every read retains its board and session provenance across awaits.
    /// A page switch releases the old overview gate immediately; its delayed
    /// replies cannot publish into the newly selected board's snapshots.
    private func snapshotScope(for connection: BoardConnection) -> UUID? {
        if snapshotConnection == nil { snapshotConnection = connection }
        guard snapshotConnection === connection else { return nil }
        return snapshotEpoch
    }

    private func ownsSnapshot(_ epoch: UUID, connection: BoardConnection, generation: UUID) -> Bool {
        snapshotEpoch == epoch && snapshotConnection === connection
            && connection.connectionGeneration == generation && !Task.isCancelled
    }

    func refreshOverview(connection: BoardConnection) async {
        guard connection.connectionState == .connected,
              let epoch = snapshotScope(for: connection), overviewRefreshID == nil else { return }
        let refreshID = UUID()
        let generation = connection.connectionGeneration
        overviewRefreshID = refreshID
        isRefreshingOverview = true
        defer {
            if overviewRefreshID == refreshID {
                overviewRefreshID = nil
                isRefreshingOverview = false
            }
        }
        await refreshStatus(connection: connection)
        guard ownsSnapshot(epoch, connection: connection, generation: generation) else { return }
        await refreshPower(connection: connection)
        guard ownsSnapshot(epoch, connection: connection, generation: generation) else { return }
        await refreshDeviceInfo(connection: connection)
    }

    func refreshStatus(connection: BoardConnection) async {
        let log = boundLog()
        guard let epoch = snapshotScope(for: connection) else { return }
        let generation = connection.connectionGeneration
        do {
            let data = try await connection.getStatusRaw()
            guard ownsSnapshot(epoch, connection: connection, generation: generation) else { return }
            statusRows = DebugJSON.flatten(data)
            statusRawText = DebugJSON.prettyString(from: data)
            statusSnapshot = try JSONDecoder().decode(DeviceStatus.self, from: data)
            statusUpdatedAt = Date()
            if let power = statusSnapshot?.power {
                powerSnapshot = power
                powerUpdatedAt = statusUpdatedAt
            }
            recomputePower()
            lastLocalError = nil
            log(.info, NSLocalizedString("刷新状态成功", comment: "debug status refresh succeeded"))
        } catch {
            guard ownsSnapshot(epoch, connection: connection, generation: generation) else { return }
            lastLocalError = RinaErrorText.message(for: error)
            log(.error, String(format: NSLocalizedString("刷新状态失败：%@", comment: "debug status refresh failed"), RinaErrorText.message(for: error)))
        }
    }

    func refreshPower(connection: BoardConnection) async {
        let log = boundLog()
        guard let epoch = snapshotScope(for: connection) else { return }
        let generation = connection.connectionGeneration
        do {
            let data = try await connection.getPowerRaw()
            guard ownsSnapshot(epoch, connection: connection, generation: generation) else { return }
            powerRows = DebugJSON.flatten(data)
            powerRawText = DebugJSON.prettyString(from: data)
            powerSnapshot = try JSONDecoder().decode(PowerStatus.self, from: data)
            powerUpdatedAt = Date()
            lastLocalError = nil
            log(.info, NSLocalizedString("刷新电源成功", comment: "debug power refresh succeeded"))
        } catch {
            guard ownsSnapshot(epoch, connection: connection, generation: generation) else { return }
            lastLocalError = RinaErrorText.message(for: error)
            log(.error, String(format: NSLocalizedString("刷新电源失败：%@", comment: "debug power refresh failed"), RinaErrorText.message(for: error)))
        }
    }

    func refreshDeviceInfo(connection: BoardConnection) async {
        let log = boundLog()
        guard let epoch = snapshotScope(for: connection) else { return }
        let generation = connection.connectionGeneration
        do {
            let info = try await connection.getDeviceInfo()
            guard ownsSnapshot(epoch, connection: connection, generation: generation) else { return }
            deviceInfo = info
            deviceInfoUpdatedAt = Date()
            lastLocalError = nil
            log(.info, NSLocalizedString("获取设备信息成功", comment: "debug device info refresh succeeded"))
        } catch {
            guard ownsSnapshot(epoch, connection: connection, generation: generation) else { return }
            lastLocalError = RinaErrorText.message(for: error)
            log(.error, String(format: NSLocalizedString("获取设备信息失败：%@", comment: "debug device info refresh failed"), RinaErrorText.message(for: error)))
        }
    }

    private func recomputePower() {
        guard let renderer = statusSnapshot?.renderer,
              let lit = renderer.lit,
              let brightness = renderer.brightness,
              let color = renderer.color else {
            estimatedWatts = nil
            return
        }
        estimatedWatts = RGBHex.estimatedWatts(litCount: lit, brightness: brightness, hex: color)
    }

    func freshnessText(for date: Date?, connected: Bool) -> String {
        guard let date else { return NSLocalizedString("未采样", comment: "debug sample freshness") }
        let stamp = date.formatted(date: .omitted, time: .standard)
        if !connected {
            return String(format: NSLocalizedString("断线前 · %@", comment: "debug sample freshness while disconnected"), stamp)
        }
        if Date().timeIntervalSince(date) > 30 {
            return String(format: NSLocalizedString("可能陈旧 · %@", comment: "debug stale sample freshness"), stamp)
        }
        return String(format: NSLocalizedString("更新于 %@", comment: "debug fresh sample timestamp"), stamp)
    }

    static func triState(_ value: Bool?) -> String {
        guard let value else { return NSLocalizedString("未知", comment: "unknown optional boolean") }
        return value
            ? NSLocalizedString("是", comment: "optional boolean yes")
            : NSLocalizedString("否", comment: "optional boolean no")
    }

    func pingBoard(connection: BoardConnection) async {
        let log = boundLog()
        do {
            let (uptime, rtt) = try await connection.pingRoundTrip()
            pingMs = rtt
            log(.info, String(format: NSLocalizedString("PING 往返 %.1f ms，运行时间 %lld ms", comment: "debug ping result"), rtt, Int64(uptime)))
        } catch {
            log(.error, String(format: NSLocalizedString("PING 失败：%@", comment: "debug ping failed"), RinaErrorText.message(for: error)))
        }
    }

    func copyDiagnostics(connection: BoardConnection) {
        var obj: [String: Any] = [:]
        if let data = try? JSONSerialization.jsonObject(with: (try? JSONEncoder().encode(statusSnapshot)) ?? Data()) {
            obj["status"] = data
        }
        if let data = try? JSONSerialization.jsonObject(with: (try? JSONEncoder().encode(powerSnapshot)) ?? Data()) {
            obj["power"] = data
        }
        if let data = try? JSONSerialization.jsonObject(with: (try? JSONEncoder().encode(connection.wifi)) ?? Data()) {
            obj["wifi"] = data
        }
        if let data = try? JSONSerialization.jsonObject(with: (try? JSONEncoder().encode(connection.preview)) ?? Data()) {
            obj["preview"] = data
        }
        obj["debugSessionCounters"] = [
            "commandAttempts": commandAttempts,
            "commandRejected": commandRejected,
            "commandFailures": commandFailures,
            "frameAttempts": frameAttempts,
            "frameFailures": frameFailures
        ]
        obj["sampledAt"] = [
            "status": statusUpdatedAt?.ISO8601Format() ?? "unknown",
            "power": powerUpdatedAt?.ISO8601Format() ?? "unknown",
            "deviceInfo": deviceInfoUpdatedAt?.ISO8601Format() ?? "unknown"
        ]
        UIPasteboard.general.string = DebugJSON.prettyString(from: obj)
        log(.info, NSLocalizedString("已复制诊断 JSON", comment: "debug diagnostics copied"))
    }

    func copyRawSnapshots() {
        let combined = "GET_STATUS\n\(statusRawText)\n\nGET_POWER\n\(powerRawText)"
        UIPasteboard.general.string = DebugLogExporter.redact(combined)
        log(.info, NSLocalizedString("已复制脱敏原始快照", comment: "debug redacted snapshots copied"))
    }

    // MARK: Command/frame wrappers (also drive the client-side counters)

    private static func isSettingCommand(_ cmd: RinaCommand) -> Bool {
        switch cmd {
        case .batteryOverlay: return true
        case .button(let code): return DebugCommandCatalog.settingButtons.contains(code.uppercased())
        default: return false
        }
    }

    @discardableResult
    func runCommand(_ cmd: RinaCommand, connection: BoardConnection, note: String? = nil) async -> Bool {
        let log = boundLog()
        commandAttempts += 1
        // The settings buttons are plain commands: no lease, nothing ended.
        let outputSession = Self.isSettingCommand(cmd) ? nil
            : connection.arbiter.request(.debug, on: connection, by: .user).token
        do {
            let reply: CommandReply
            if let outputSession {
                reply = try await connection.withOutput(outputSession) { try await connection.command(cmd) }
            } else {
                reply = try await BoardOutputContext.$session.withValue(nil) { try await connection.command(cmd) }
            }
            guard reply.ok else {
                commandRejected += 1
                log(.warn, String(format: NSLocalizedString("%@ 被设备拒绝：%@", comment: "debug command rejected"),
                                  cmd.name,
                                  reply.error.map { RinaErrorText.boardMessage($0, code: reply.code) }
                                      ?? NSLocalizedString("未知原因", comment: "unknown device rejection reason")))
                return false
            }
            log(.info, note ?? String(format: NSLocalizedString("%@ -> 成功", comment: "debug command succeeded"), cmd.name))
            return reply.ok
        } catch is CancellationError {
            log(.debug, String(format: NSLocalizedString("%@ 已被新的输出操作替代", comment: "debug command superseded"), cmd.name))
            return false
        } catch {
            if Self.isDeviceRejection(error) {
                commandRejected += 1
                log(.warn, String(format: NSLocalizedString("%@ 被设备拒绝：%@", comment: "debug command rejected"), cmd.name, RinaErrorText.message(for: error)))
            } else {
                commandFailures += 1
                log(.error, String(format: NSLocalizedString("%@ 失败：%@", comment: "debug command failed"), cmd.name, RinaErrorText.message(for: error)))
            }
            return false
        }
    }

    func sendPattern(_ pattern: DebugPattern, connection: BoardConnection) async {
        let log = boundLog()
        let frame = pattern.frame(savedFrame: connection.currentFrame)
        frameAttempts += 1
        let outputSession = connection.arbiter.request(.debug, on: connection, by: .user).token
        do {
            let reply = try await connection.withOutput(outputSession) {
                try await connection.setFrame(frame,
                                              playback: .idle,
                                              reason: pattern.sendReason,
                                              outputSession: outputSession)
            }
            guard reply.ok else {
                commandRejected += 1
                log(.warn, String(format: NSLocalizedString("发送图案被设备拒绝：%@", comment: "debug pattern rejected"),
                                  reply.error.map { RinaErrorText.boardMessage($0, code: reply.code) }
                                      ?? NSLocalizedString("未知原因", comment: "unknown device rejection reason")))
                return
            }
            debugFrame = frame
            isLocalPatternActive = true
            log(.info, String(format: NSLocalizedString("已发送图案：%@", comment: "debug pattern sent"), pattern.label))
        } catch is CancellationError {
            log(.debug, NSLocalizedString("发送图案已被新的输出操作替代", comment: "debug pattern superseded"))
        } catch {
            if Self.isDeviceRejection(error) {
                commandRejected += 1
                log(.warn, String(format: NSLocalizedString("发送图案被设备拒绝：%@", comment: "debug pattern rejected"), RinaErrorText.message(for: error)))
            } else {
                frameFailures += 1
                log(.error, String(format: NSLocalizedString("发送图案失败（%@）：%@", comment: "debug pattern send failed"), pattern.label, RinaErrorText.message(for: error)))
            }
        }
    }

    func previewPattern(_ pattern: DebugPattern, connection: BoardConnection) {
        debugFrame = pattern.frame(savedFrame: connection.currentFrame)
        isLocalPatternActive = true
        log(.debug, String(format: NSLocalizedString("本地预览：%@", comment: "debug local pattern preview"), pattern.label))
    }

    /// Keeps the C1 preview mirroring the board's live frame until the user
    /// opts into a local test pattern / packed-frame-lab preview.
    func syncDebugFrameWithLiveFrame(_ frame: PackedFrame) {
        guard !isLocalPatternActive else { return }
        debugFrame = frame
    }

    // MARK: C9 packed-frame lab

    func parsePackedLab() {
        packedLabError = nil
        if let frame = DebugPackedParse.parse(packedLabText) {
            packedLabValid = frame
        } else {
            packedLabValid = nil
            packedLabError = NSLocalizedString("无法解析：需要 94 个十六进制字符 / 47 项整数 JSON 数组 / Base64", comment: "debug packed frame parse error")
        }
    }

    func applyPackedLabToPreview() {
        guard let frame = packedLabValid else { return }
        debugFrame = frame
        isLocalPatternActive = true
        log(.debug, NSLocalizedString("已解析为本地预览", comment: "debug packed frame preview parsed"))
    }

    func sendPackedLab(connection: BoardConnection) async {
        let log = boundLog()
        guard let frame = packedLabValid else { return }
        frameAttempts += 1
        let outputSession = connection.arbiter.request(.debug, on: connection, by: .user).token
        do {
            let reply = try await connection.withOutput(outputSession) {
                try await connection.setFrame(frame,
                                              playback: .idle,
                                              reason: "debug_packed_lab",
                                              outputSession: outputSession)
            }
            guard reply.ok else {
                commandRejected += 1
                log(.warn, String(format: NSLocalizedString("发送解析帧被设备拒绝：%@", comment: "debug packed frame rejected"),
                                  reply.error.map { RinaErrorText.boardMessage($0, code: reply.code) }
                                      ?? NSLocalizedString("未知原因", comment: "unknown device rejection reason")))
                return
            }
            debugFrame = frame
            isLocalPatternActive = true
            log(.info, NSLocalizedString("已发送解析帧", comment: "debug packed frame sent"))
        } catch is CancellationError {
            log(.debug, NSLocalizedString("发送解析帧已被新的输出操作替代", comment: "debug packed frame superseded"))
        } catch {
            if Self.isDeviceRejection(error) {
                commandRejected += 1
                log(.warn, String(format: NSLocalizedString("发送解析帧被设备拒绝：%@", comment: "debug packed frame rejected"), RinaErrorText.message(for: error)))
            } else {
                frameFailures += 1
                log(.error, String(format: NSLocalizedString("发送解析帧失败：%@", comment: "debug packed frame failed"), RinaErrorText.message(for: error)))
            }
        }
    }

    func copyPreviewFrame() {
        UIPasteboard.general.string = debugFrame.hex94
        log(.debug, NSLocalizedString("已复制预览帧 (hex94)", comment: "debug preview frame copied"))
    }

    // MARK: Serial monitor

    private func appendMonitor(_ level: DebugLogLevel, _ message: String) {
        monitorRing.append(DebugLogEntry(id: nextMonitorID, level: level, message: DebugLogExporter.redact(message)))
        nextMonitorID += 1
    }

    func copyMonitor() {
        UIPasteboard.general.string = monitorEntries.map { "[\($0.timeString)] \($0.message)" }.joined(separator: "\n")
    }

    func sendMonitorCommand(connection: BoardConnection) async {
        guard !isMonitorSending, connection.connectionState == .connected else { return }
        let input = monitorInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let request: DebugMonitorRequest
        do {
            request = try DebugMonitorRequest.parse(input)
        } catch {
            appendMonitor(.error, RinaErrorText.message(for: error))
            return
        }
        guard !request.isDestructive || monitorDestructiveConfirmed else { return }
        isMonitorSending = true
        defer {
            isMonitorSending = false
            monitorDestructiveConfirmed = false
        }
        commandAttempts += 1
        appendMonitor(.info, "TX → \(input)")
        do {
            let reply: RinaLinkFrame
            if request.type == .cmd,
               request.commandName.map({ DebugCommandCatalog.takesOutputOwnership(commandName: $0, payload: request.payload) }) == true {
                let session = connection.arbiter.request(.debug, on: connection, by: .user).token
                reply = try await connection.withOutput(session) {
                    try await connection.send(type: request.type, payload: request.payload)
                }
            } else {
                reply = try await connection.send(type: request.type, payload: request.payload)
            }
            let object = (try? JSONSerialization.jsonObject(with: reply.payload)) as? [String: Any]
            let rejected = object?["ok"] as? Bool == false
            if rejected { commandRejected += 1 }
            appendMonitor(rejected ? .warn : .info, "RX ← \(DebugJSON.prettyString(from: reply.payload))")
        } catch is CancellationError {
            appendMonitor(.warn, NSLocalizedString("原始指令已被新的输出操作替代", comment: "debug command superseded"))
        } catch {
            if Self.isDeviceRejection(error) { commandRejected += 1 } else { commandFailures += 1 }
            appendMonitor(.error, "RX ← \(RinaErrorText.message(for: error))")
        }
    }

    private static func isDeviceRejection(_ error: Error) -> Bool {
        if error is RinaLinkError { return true }
        if case RinaTransportError.underlying(let message) = error {
            return message.contains("面板拒绝")
        }
        return false
    }
}
