import CoreTransferable
import Observation
import UniformTypeIdentifiers
import XCTest
import RinaCore
@testable import RinaBoard

/// The app's log (settings revamp step 5): the entry model, the buffer, the
/// page's filters and pause, export, and the per-board firmware log.
@MainActor
final class DebugLogStoreTests: XCTestCase {
    private let boardA = DebugLogBoard(id: UUID(), name: "面板 A")
    private let boardB = DebugLogBoard(id: UUID(), name: "面板 B")

    /// A store showing every level, so a test about something else does not
    /// also depend on the default level filter.
    private func makeStore() -> DebugLogStore {
        let store = DebugLogStore()
        store.filter.levels = Set(DebugLogLevel.allCases)
        return store
    }

    // MARK: Buffer

    func testBufferKeepsTheNewestLinesOldestFirst() {
        let store = makeStore()
        let extra = 100
        for i in 0..<(DebugLogStore.capacity + extra) {
            store.log(.info, "line \(i)")
        }
        store.flush()
        XCTAssertEqual(DebugLogStore.capacity, 2_000)
        XCTAssertEqual(store.entries.count, DebugLogStore.capacity)
        XCTAssertEqual(store.entries.first?.message, "line \(extra)")
        XCTAssertEqual(store.entries.last?.message, "line \(DebugLogStore.capacity + extra - 1)")
        XCTAssertEqual(store.visible, store.entries)
    }

    func testIDsCountUpAndSurviveEvictionAndClear() {
        let store = makeStore()
        for i in 0..<(DebugLogStore.capacity + 5) { store.log(.info, "line \(i)") }
        store.flush()
        // A row's id is its place in the whole history, not in the buffer:
        // dropping old lines renumbers nothing.
        XCTAssertEqual(store.entries.map(\.id), Array(5..<(DebugLogStore.capacity + 5)))

        store.clear()
        store.log(.info, "after clear")
        store.flush()
        XCTAssertEqual(store.entries.map(\.id), [DebugLogStore.capacity + 5])
    }

    func testFlushPublishesWithoutWaitingForTheSchedule() {
        let store = makeStore()
        store.log(.info, "immediate")
        XCTAssertTrue(store.entries.isEmpty, "a line is published on the coalesced schedule, not per call")
        store.flush()
        XCTAssertEqual(store.visible.last?.message, "immediate")
    }

    func testScheduledFlushPublishesABurstOnItsOwn() async {
        let store = makeStore()
        for i in 0..<50 { store.log(.info, "line \(i)") }
        await waitUntilTrue("the scheduled flush never ran") { store.visible.count == 50 }
    }

    func testVisibleChangeIsObservable() {
        // The page reads `visible` once and must be told when a flush adds
        // to it; a value computed on read from unobserved state would not.
        let store = makeStore()
        store.log(.info, "seed")
        store.flush()
        _ = store.visible

        let changed = expectation(description: "visible change observed")
        withObservationTracking {
            _ = store.visible
        } onChange: {
            changed.fulfill()
        }
        store.log(.info, "line two")
        store.flush()
        wait(for: [changed], timeout: 1)
        XCTAssertEqual(store.visible.map(\.message), ["seed", "line two"])
    }

    // MARK: Filters

    func testLevelChipsShowExactlyTheChosenLevels() {
        let store = DebugLogStore()
        XCTAssertEqual(store.filter.levels, [.error, .warn, .info], "详细 is off until asked for")
        store.log(.debug, "d")
        store.log(.info, "i")
        store.log(.warn, "w")
        store.log(.error, "e")
        store.flush()
        XCTAssertEqual(store.visible.map(\.message), ["i", "w", "e"])

        store.filter.levels = [.error, .debug]
        XCTAssertEqual(store.visible.map(\.message), ["d", "e"])

        store.filter.levels = []
        XCTAssertTrue(store.visible.isEmpty)
    }

    func testSourceFilter() {
        let store = makeStore()
        store.log(.info, "app line")
        store.log(.info, "firmware line", source: .firmware, board: boardA)
        store.flush()
        XCTAssertEqual(store.visible.count, 2)

        store.filter.source = .firmware
        XCTAssertEqual(store.visible.map(\.message), ["firmware line"])
        store.filter.source = .app
        XCTAssertEqual(store.visible.map(\.message), ["app line"])
        store.filter.source = nil
        XCTAssertEqual(store.visible.count, 2)
    }

    func testTagIsKeptApartFromTheMessageAndCanBeFiltered() {
        let store = makeStore()
        store.log(.info, "joined", source: .firmware, board: boardA, tag: "wifi")
        store.log(.info, "frame late", source: .firmware, board: boardA, tag: "render")
        store.log(.info, "no tag", source: .firmware, board: boardA, tag: "")
        store.flush()

        XCTAssertEqual(store.entries.map(\.tag), ["wifi", "render", nil])
        XCTAssertEqual(store.entries.first?.message, "joined", "the tag is not folded into the message")
        XCTAssertEqual(store.tags, ["render", "wifi"])

        store.filter.tag = "render"
        XCTAssertEqual(store.visible.map(\.message), ["frame late"])
    }

    func testLinesCarryTheirBoardAndCanBeNarrowedToOne() {
        let store = makeStore()
        store.log(.info, "app only")
        store.log(.warn, "a dropped a frame", source: .firmware, board: boardA)
        store.log(.error, "b lost wifi", source: .firmware, board: boardB)
        store.log(.info, "sent to b", board: boardB)
        store.flush()

        XCTAssertEqual(store.entries.map(\.boardID), [nil, boardA.id, boardB.id, boardB.id])
        XCTAssertEqual(store.entries.map(\.boardName), [nil, "面板 A", "面板 B", "面板 B"])
        XCTAssertEqual(store.boards, [boardA, boardB])
        XCTAssertNil(store.filter.boardID, "every board is shown until one is chosen")
        XCTAssertEqual(store.visible.count, 4)

        store.filter.boardID = boardB.id
        XCTAssertEqual(store.visible.map(\.message), ["b lost wifi", "sent to b"])
    }

    func testSearchMatchesMessageTagAndBoardName() {
        let store = makeStore()
        store.log(.info, "Heap low", source: .firmware, board: boardA, tag: "mem")
        store.log(.info, "joined", source: .firmware, board: boardB, tag: "wifi")
        store.log(.info, "copied")
        store.flush()

        store.filter.search = "  heap "
        XCTAssertEqual(store.visible.map(\.message), ["Heap low"])
        store.filter.search = "WIFI"
        XCTAssertEqual(store.visible.map(\.message), ["joined"])
        store.filter.search = "面板 b"
        XCTAssertEqual(store.visible.map(\.message), ["joined"])
        store.filter.search = ""
        XCTAssertEqual(store.visible.count, 3)
    }

    func testNewLinesAreFilteredAsTheyArrive() {
        let store = makeStore()
        store.filter.levels = [.error]
        store.filter.search = "boom"
        store.log(.error, "boom 1")
        store.log(.error, "quiet")
        store.log(.info, "boom info")
        store.flush()
        store.log(.error, "boom 2")
        store.flush()
        XCTAssertEqual(store.visible.map(\.message), ["boom 1", "boom 2"])
    }

    func testAFilterChangeKeepsTheLinesLoggedSinceTheLastFlush() {
        let store = makeStore()
        store.log(.info, "published")
        store.flush()
        // Logged, not yet flushed: in the buffer but on no published list.
        store.log(.error, "arrived just before the tap")

        store.filter.levels = [.error]
        XCTAssertEqual(store.visible.map(\.message), ["arrived just before the tap"])
        store.flush()
        XCTAssertEqual(store.visible.map(\.message), ["arrived just before the tap"], "and it is not added twice")

        store.log(.error, "typed over")
        store.filter.search = "typed"
        XCTAssertEqual(store.visible.map(\.message), ["typed over"])
        XCTAssertEqual(store.entries.count, 3)
    }

    // MARK: Reader who scrolled up

    func testAFullBufferRemovesNoRowsAboveAReaderWhoScrolledUp() {
        let store = makeStore()
        for i in 0..<DebugLogStore.capacity { store.log(.info, "line \(i)") }
        store.flush()

        store.isHoldingPosition = true
        for i in 0..<10 { store.log(.info, "later \(i)") }
        store.flush()
        XCTAssertEqual(store.visible.first?.id, 0, "the rows above the reader stay")
        XCTAssertEqual(store.visible.count, DebugLogStore.capacity + 10, "new lines are still added below")
        XCTAssertEqual(store.entries.count, DebugLogStore.capacity, "the buffer itself is not enlarged")

        // Back at the newest line the page is the buffer again.
        store.isHoldingPosition = false
        XCTAssertEqual(store.visible, store.entries)
        XCTAssertEqual(store.visible.first?.id, 10)
    }

    func testLinesHeldForAReaderAreBounded() {
        let store = makeStore()
        for i in 0..<DebugLogStore.capacity { store.log(.info, "line \(i)") }
        store.flush()
        store.isHoldingPosition = true
        let limit = DebugLogStore.capacity + DebugLogStore.heldLineLimit
        for i in 0..<(DebugLogStore.heldLineLimit + 50) {
            store.log(.info, "later \(i)")
            if i % 100 == 0 { store.flush() }
        }
        store.flush()
        XCTAssertEqual(store.visible.count, limit)
        XCTAssertEqual(store.visible.last?.id, limit + 49)
        XCTAssertEqual(store.visible.map(\.id), Array(50..<(limit + 50)), "in order, with no gap")
    }

    func testIncrementalFlushesMatchAFullFilterWhileTheBufferTurnsOver() {
        // A flush only filters the lines added since the last one and drops
        // the ones that left the buffer; the result must be what filtering
        // the whole buffer gives.
        let store = makeStore()
        store.filter.search = "7"
        for i in 0..<(DebugLogStore.capacity * 2 + 333) {
            store.log(i.isMultiple(of: 3) ? .warn : .info, "line \(i)")
            if i.isMultiple(of: 97) {
                store.flush()
                XCTAssertEqual(store.visible, store.entries.filter(store.filter.matches))
            }
        }
        store.flush()
        XCTAssertEqual(store.visible, store.entries.filter(store.filter.matches))
        XCTAssertEqual(store.entries.count, DebugLogStore.capacity)
    }

    func testFlushingAFullBufferWithASearchStaysCheap() {
        let store = makeStore()
        for i in 0..<DebugLogStore.capacity { store.log(.info, "warm up line \(i) status=ok") }
        store.filter.search = "status"
        store.flush()

        // A busy board: 200 flushes of 10 lines is about 15 s of streaming.
        // Each must cost far less than the 75 ms between flushes.
        let start = Date()
        for flush in 0..<200 {
            for i in 0..<10 { store.log(.info, "stream \(flush)-\(i) status=ok", source: .firmware, board: boardA, tag: "render") }
            store.flush()
        }
        let perFlush = Date().timeIntervalSince(start) / 200
        XCTAssertLessThan(perFlush, 0.015, "a flush of a full buffer took \(perFlush * 1000) ms")
        XCTAssertEqual(store.visible.count, DebugLogStore.capacity)
    }

    // MARK: Pause

    func testPauseFreezesThePageAndCountsWhatArrives() {
        let store = makeStore()
        store.log(.info, "before pause")
        store.isPaused = true
        XCTAssertEqual(store.visible.map(\.message), ["before pause"])
        XCTAssertEqual(store.newWhilePaused, 0)

        store.log(.info, "during 1")
        store.log(.info, "during 2")
        store.flush()
        XCTAssertEqual(store.visible.map(\.message), ["before pause"], "a paused page does not move")
        XCTAssertEqual(store.newWhilePaused, 2)
        XCTAssertEqual(store.entries.count, 3, "lines are still collected, and exported")

        // A filter still applies to the frozen page.
        store.filter.search = "during"
        XCTAssertTrue(store.visible.isEmpty)
        store.filter.search = ""

        store.isPaused = false
        XCTAssertEqual(store.visible.map(\.message), ["before pause", "during 1", "during 2"])
        XCTAssertEqual(store.newWhilePaused, 0)
    }

    func testClearWhilePausedEmptiesThePageAndStaysEmptyOnResume() {
        let store = makeStore()
        store.log(.info, "before pause")
        store.isPaused = true
        store.log(.info, "during")
        store.flush()

        store.clear()
        XCTAssertTrue(store.visible.isEmpty)
        XCTAssertEqual(store.newWhilePaused, 0)

        store.isPaused = false
        XCTAssertTrue(store.visible.isEmpty)
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testClearDropsTheTagsAndAFilterThatNoLongerHasAnOption() {
        let store = makeStore()
        store.log(.info, "joined", source: .firmware, board: boardA, tag: "wifi")
        store.flush()
        store.filter.tag = "wifi"
        store.filter.boardID = boardA.id

        store.clear()
        XCTAssertTrue(store.tags.isEmpty)
        XCTAssertTrue(store.boards.isEmpty, "no board is connected and no line names one")
        XCTAssertNil(store.filter.tag)
        XCTAssertNil(store.filter.boardID)

        store.log(.info, "fresh")
        store.flush()
        XCTAssertEqual(store.visible.map(\.message), ["fresh"])
    }

    // MARK: Lines and export

    func testLineIsTimeLevelBoardTagMessage() throws {
        let date = try XCTUnwrap(Calendar(identifier: .gregorian).date(
            from: DateComponents(timeZone: .current, year: 2026, month: 11, day: 12,
                                 hour: 9, minute: 5, second: 7, nanosecond: 42_000_000)))
        let firmware = DebugLogEntry(id: 0, date: date, source: .firmware, level: .warn,
                                     board: boardA, tag: "render", message: "frame late")
        XCTAssertEqual(firmware.line, "09:05:07.042  W  面板 A  render  frame late")

        // The app's own line has its source where the board's name would be.
        let app = DebugLogEntry(id: 1, date: date, level: .error, message: "boom")
        XCTAssertEqual(app.line, "09:05:07.042  E  \(DebugLogSource.app.label)  boom")
        XCTAssertEqual(DebugLogLevel.allCases.map(\.letter), ["D", "I", "W", "E"])
    }

    func testFirmwareLevelsMapToLogLevels() {
        XCTAssertEqual(DebugLogLevel(firmwareLevel: "E"), .error)
        XCTAssertEqual(DebugLogLevel(firmwareLevel: "warn"), .warn)
        XCTAssertEqual(DebugLogLevel(firmwareLevel: "I"), .info)
        XCTAssertEqual(DebugLogLevel(firmwareLevel: "D"), .debug)
        XCTAssertEqual(DebugLogLevel(firmwareLevel: "V"), .debug)
        XCTAssertEqual(DebugLogLevel(firmwareLevel: nil), .info)
    }

    func testExportIsTheWholeBufferRedactedWhateverThePageShows() async {
        let store = makeStore()
        store.log(.info, #"{"password":"EXPORT_FAKE_PASSWORD","operation":"connect"}"#, board: boardA)
        store.log(.debug, "token=EXPORT_FAKE_TOKEN", source: .firmware, board: boardB, tag: "auth")
        store.isPaused = true
        store.log(.warn, "after pause")
        store.filter.levels = [.error]

        // Not flushed and not shown: the export reads the buffer itself.
        let text = await store.redactedText()
        let lines = text.split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertFalse(text.contains("EXPORT_FAKE_PASSWORD"))
        XCTAssertFalse(text.contains("EXPORT_FAKE_TOKEN"))
        XCTAssertTrue(lines[0].contains("面板 A") && lines[0].contains("connect"))
        XCTAssertTrue(lines[1].contains("面板 B") && lines[1].contains("auth"))
        XCTAssertTrue(lines[2].hasSuffix("after pause"))
    }

    func testTheLogFileIsALogDocument() throws {
        guard #available(iOS 18.2, *) else { throw XCTSkip("Content types are only readable from iOS 18.2") }
        // What the share sheet offers is a file of type .log, not text.
        XCTAssertNotNil(RedactedLogFile(entries: []).exportedContentTypes().first { $0 == .log })
    }

    // MARK: Firmware log

    private func connectedLink(_ board: DebugLogBoard) async -> (link: DebugLogLink, wire: FakeRinaTransport) {
        let wire = FakeRinaTransport()
        let connection = BoardConnection()
        let connected = await connection.connect(using: wire)
        XCTAssertTrue(connected)
        return (DebugLogLink(board: board, connection: connection), wire)
    }

    /// The `on` values of the `log_subscribe` commands a board was sent.
    private func subscriptions(_ wire: FakeRinaTransport) -> [Bool] {
        wire.sentFrames(type: .cmd).compactMap { frame in
            guard let object = try? JSONSerialization.jsonObject(with: frame.payload) as? [String: Any],
                  object["cmd"] as? String == "log_subscribe" else { return nil }
            return object["on"] as? Bool
        }
    }

    func testEveryConnectedBoardIsSubscribedAndItsLinesNameIt() async {
        let store = makeStore()
        let a = await connectedLink(boardA)
        let b = await connectedLink(boardB)
        store.updateLinks([a.link, b.link])
        XCTAssertEqual(store.boards, [boardA, boardB], "connected boards can be chosen before they log anything")
        XCTAssertTrue(subscriptions(a.wire).isEmpty, "nothing is asked of a board until the user turns the log on")

        store.setFirmwareLogEnabled(true)
        await waitUntilTrue("both boards never subscribed") { store.firmwareLogBoardCount == 2 }
        XCTAssertEqual(subscriptions(a.wire), [true])
        XCTAssertEqual(subscriptions(b.wire), [true])

        a.wire.emitEvent(type: .evLog, json: ["level": "W", "tag": "render", "msg": "frame late"])
        b.wire.emitEvent(type: .evLog, json: ["level": "E", "tag": "wifi", "msg": "lost ap"])
        await waitUntilTrue("the firmware lines never arrived") { store.flush(); return store.entries.count == 2 }

        let fromA = store.entries.first { $0.boardID == boardA.id }
        XCTAssertEqual(fromA?.source, .firmware)
        XCTAssertEqual(fromA?.level, .warn)
        XCTAssertEqual(fromA?.tag, "render")
        XCTAssertEqual(fromA?.message, "frame late")
        let fromB = store.entries.first { $0.boardID == boardB.id }
        XCTAssertEqual(fromB?.level, .error)
        XCTAssertEqual(fromB?.boardName, "面板 B")
        XCTAssertEqual(store.tags, ["render", "wifi"])

        a.link.connection.disconnect()
        b.link.connection.disconnect()
    }

    func testABoardThatConnectsLaterIsSubscribedAndOneThatLeavesIsDropped() async {
        let store = makeStore()
        let a = await connectedLink(boardA)
        store.setFirmwareLogEnabled(true)
        XCTAssertEqual(store.firmwareLogBoardCount, 0)

        store.updateLinks([a.link])
        await waitUntilTrue("the board never subscribed") { store.firmwareStates[self.boardA.id] == .on }

        let b = await connectedLink(boardB)
        store.updateLinks([a.link, b.link])
        await waitUntilTrue("the later board never subscribed") { store.firmwareStates[self.boardB.id] == .on }
        XCTAssertEqual(subscriptions(a.wire), [true], "a board already streaming is not asked again")

        store.updateLinks([b.link])
        XCTAssertNil(store.firmwareStates[boardA.id])
        XCTAssertEqual(store.firmwareLogBoardCount, 1)

        a.link.connection.disconnect()
        b.link.connection.disconnect()
    }

    func testAReconnectedBoardIsSubscribedAgainWithoutALateUnsubscribe() async {
        let store = makeStore()
        let a = await connectedLink(boardA)
        store.updateLinks([a.link])
        store.setFirmwareLogEnabled(true)
        await waitUntilTrue("the board never subscribed") { store.firmwareStates[self.boardA.id] == .on }

        // The same board on a new link: the old stream is over.
        a.link.connection.disconnect()
        let wire = FakeRinaTransport()
        let reconnected = await a.link.connection.connect(using: wire)
        XCTAssertTrue(reconnected)
        store.updateLinks([a.link])
        await waitUntilTrue("the reconnected board never subscribed") { self.subscriptions(wire) == [true] }
        await waitUntilTrue("the reconnected board never streamed") { store.firmwareStates[self.boardA.id] == .on }
        XCTAssertEqual(subscriptions(wire), [true], "an unsubscribe after the new subscribe would switch it off")

        a.link.connection.disconnect()
    }

    func testARenamedBoardIsCalledByItsNewNameWithoutSubscribingAgain() async {
        let store = makeStore()
        let a = await connectedLink(boardA)
        store.updateLinks([a.link])
        store.setFirmwareLogEnabled(true)
        await waitUntilTrue("the board never subscribed") { store.firmwareStates[self.boardA.id] == .on }

        // Same link, new name: what a rename in 璃奈板信息 does.
        let renamed = DebugLogBoard(id: boardA.id, name: "舞台左")
        store.updateLinks([DebugLogLink(board: renamed, connection: a.link.connection)])
        a.wire.emitEvent(type: .evLog, json: ["level": "I", "tag": "wifi", "msg": "after rename"])
        await waitUntilTrue("the firmware line never arrived") { store.flush(); return store.entries.count == 1 }

        XCTAssertEqual(store.entries.first?.boardName, "舞台左")
        XCTAssertEqual(store.boards, [renamed], "the board filter keeps the new name")
        XCTAssertEqual(subscriptions(a.wire), [true], "a rename is not a new link")

        a.link.connection.disconnect()
    }

    func testALineAboutAConnectedBoardUsesTheNameOfItsLink() async {
        let store = makeStore()
        let a = await connectedLink(boardA)
        store.updateLinks([a.link])

        // A writer holding another name for the same board, as the debug
        // tools do when the board reports none.
        store.log(.info, "sent", board: DebugLogBoard(id: boardA.id, name: "已保存的名字"))
        store.flush()
        XCTAssertEqual(store.entries.first?.boardName, "面板 A")
        XCTAssertEqual(store.boards, [boardA])

        a.link.connection.disconnect()
    }

    func testTurningTheFirmwareLogOffUnsubscribesAndStopsTakingLines() async {
        let store = makeStore()
        let a = await connectedLink(boardA)
        store.updateLinks([a.link])
        store.setFirmwareLogEnabled(true)
        await waitUntilTrue("the board never subscribed") { store.firmwareStates[self.boardA.id] == .on }

        store.setFirmwareLogEnabled(false)
        XCTAssertTrue(store.firmwareStates.isEmpty)
        await waitUntilTrue("the board was never unsubscribed") { self.subscriptions(a.wire) == [true, false] }

        a.wire.emitEvent(type: .evLog, json: ["level": "I", "msg": "still talking"])
        // A settle window, not a wait: nothing may arrive.
        try? await Task.sleep(for: .milliseconds(50))
        store.flush()
        XCTAssertTrue(store.entries.isEmpty)

        a.link.connection.disconnect()
    }

    func testARejectedSubscriptionIsReportedForItsBoard() async {
        let store = makeStore()
        let a = await connectedLink(boardA)
        a.wire.commandReply = ["ok": false, "error": "unsupported"]
        store.updateLinks([a.link])
        store.setFirmwareLogEnabled(true)

        await waitUntilTrue("the rejection was never reported") { store.firmwareLogFailure != nil }
        XCTAssertEqual(store.firmwareLogFailure?.board, boardA)
        XCTAssertEqual(store.firmwareLogBoardCount, 0)

        a.link.connection.disconnect()
    }

    // MARK: Debug tools

    func testDebugToolsWriteToTheLogUnderTheirBoard() {
        let store = makeStore()
        let debug = DebugViewModel(log: store)
        debug.log(.info, "no board yet")
        debug.logBoard = boardA
        debug.log(.warn, "about a")
        store.flush()

        XCTAssertEqual(store.entries.map(\.boardID), [nil, boardA.id])
        XCTAssertEqual(store.entries.map(\.source), [.app, .app])
    }

    func testSettingsHasOneLogSharedWithTheDebugTools() {
        let workspace = SettingsWorkspace(initialSelection: nil)
        XCTAssertTrue(workspace.debug.logStore === workspace.log)
    }
}
