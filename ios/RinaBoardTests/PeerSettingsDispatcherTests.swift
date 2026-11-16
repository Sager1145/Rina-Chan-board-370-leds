import Foundation
import XCTest
import RinaCore
@testable import RinaBoard

/// Brightness, colour and auto interval go to every selected board as a
/// peer: no board relays them, a board that fails or is away does not hold
/// the others back, and choosing boards writes nothing.
@MainActor
final class PeerSettingsDispatcherTests: XCTestCase {
    /// The settings commands a board can be sent.
    private static let settingCommands: Set<String> = ["set_brightness", "set_color", "set_auto_interval"]

    @MainActor
    private final class Rig {
        let defaults: UserDefaults
        let sessions = BoardSessionStore()
        let groups: BoardGroupStore
        let boards: BoardStore
        let selection: BoardSelectionStore
        private(set) var settings: PeerSettingsDispatcher
        var transports: [String: GroupControlFakeTransport] = [:]

        init(defaults: UserDefaults) {
            self.defaults = defaults
            groups = BoardGroupStore(defaults: defaults)
            boards = BoardStore(defaults: defaults)
            selection = BoardSelectionStore(
                groups: groups, sessions: sessions, boards: boards, defaults: defaults, lastBoardID: nil
            )
            settings = PeerSettingsDispatcher(
                groups: groups, selection: selection, defaults: defaults
            )
        }

        /// The dispatcher a new launch builds over the same preferences.
        func relaunchSettings() {
            settings = PeerSettingsDispatcher(
                groups: groups, selection: selection, defaults: defaults
            )
        }

        @discardableResult
        func connect(_ id: String, brightness: Int? = nil, color: String? = nil,
                     autoIntervalMs: Int? = nil) async -> BoardSession {
            let transport = GroupControlFakeTransport()
            transport.boardUUID = id
            transport.rendererBrightness = brightness
            transport.rendererColor = color
            transport.rendererAutoIntervalMs = autoIntervalMs
            let session = sessions.session(for: "ble:\(UUID().uuidString)", name: id)
            _ = await session.connection.connect(using: transport)
            transports[id] = transport
            return session
        }

        func session(_ id: String) -> BoardSession {
            sessions.sessions.first { $0.matchesGroupMember(physicalBoardID: id) }!
        }

        func connection(_ id: String) -> BoardConnection { session(id).connection }

        /// The board reports a brightness, as after a button press on it.
        func report(_ id: String, brightness: Int) async throws {
            transports[id]!.rendererBrightness = brightness
            _ = try await connection(id).getStatus()
        }

        /// Takes the board's link down and brings it back on a new one.
        func reconnect(_ id: String) async -> GroupControlFakeTransport {
            let old = transports[id]!
            let replacement = GroupControlFakeTransport()
            replacement.boardUUID = id
            replacement.rendererBrightness = old.rendererBrightness
            replacement.rendererColor = old.rendererColor
            replacement.rendererAutoIntervalMs = old.rendererAutoIntervalMs
            _ = await connection(id).connect(using: replacement)
            transports[id] = replacement
            return replacement
        }

        @discardableResult
        func target(_ ids: [String], mode: BoardGroup.Mode) throws -> BoardGroup {
            let group = groups.create(name: "测试组")
            groups.setMode(id: group.id, mode: mode)
            for id in ids {
                try groups.addMember(groupID: group.id, member: .init(physicalBoardID: id, displayName: id))
            }
            selection.target = .group(group.id)
            return groups.groups.first { $0.id == group.id }!
        }

        func brightness(_ id: String) -> Int? {
            transports[id]!.lastCmdField("set_brightness", "raw") as? Int
        }

        func settingWrites(_ id: String) -> [String] {
            transports[id]!.receivedCmdNames.filter { PeerSettingsDispatcherTests.settingCommands.contains($0) }
        }
    }

    private func rig() -> Rig { Rig(defaults: makeIsolatedDefaults()) }

    /// Long enough for a write to have reached a fake board if one was going to.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(250))
    }

    // MARK: - Peers

    func testSettingReachesEverySelectedBoardWithoutGoingThroughAnyOfThem() async throws {
        let r = rig()
        let outsider = await r.connect("OUTSIDER")
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB"), FakeBoardIdentity.uuid("CCCC")] { await r.connect(id) }
        try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB"), FakeBoardIdentity.uuid("CCCC")], mode: .mirror)
        // The board on screen is not even one of the selected ones.
        r.sessions.select(outsider)

        r.settings.set(.brightness(77))
        r.settings.set(.color("#12ab34"))
        r.settings.set(.autoInterval(ms: 4000))

        await waitUntilTrue("every selected board gets all three settings") {
            [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB"), FakeBoardIdentity.uuid("CCCC")].allSatisfy {
                r.brightness($0) == 77
                    && r.transports[$0]!.lastCmdField("set_color", "hex") as? String == "#12ab34"
                    && r.transports[$0]!.lastCmdField("set_auto_interval", "ms") as? Int == 4000
            }
        }
        await settle()
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB"), FakeBoardIdentity.uuid("CCCC")] {
            XCTAssertEqual(r.settingWrites(id).count, 3, "\(id) is written once per setting, by nobody else")
            XCTAssertNil(r.connection(id).output.source, "a setting takes no output grant")
        }
        XCTAssertTrue(r.settingWrites("OUTSIDER").isEmpty, "a board outside the selection is not written")
        XCTAssertEqual(r.settings.summary(of: .brightness), .uniform(.brightness(77)))
    }

    func testOneBoardFailingDoesNotAffectTheOthers() async throws {
        let r = rig()
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB"), FakeBoardIdentity.uuid("CCCC")] { await r.connect(id, brightness: 30) }
        try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB"), FakeBoardIdentity.uuid("CCCC")], mode: .mirror)
        r.transports[FakeBoardIdentity.uuid("BBBB")]!.failCmds.insert("set_brightness")
        var reported: [String] = []
        r.settings.onFailure = { reported.append($0) }

        r.settings.set(.brightness(80))

        await waitUntilTrue("the other boards get the value") {
            r.brightness(FakeBoardIdentity.uuid("AAAA")) == 80 && r.brightness(FakeBoardIdentity.uuid("CCCC")) == 80
        }
        await waitUntilTrue("the failing board's refusal is recorded") {
            r.settings.failures[FakeBoardIdentity.uuid("BBBB")]?[.brightness] != nil
        }
        XCTAssertEqual(r.settingWrites(FakeBoardIdentity.uuid("BBBB")).count, 3, "the write is tried three times, then given up")
        XCTAssertEqual(reported.count, 1)
        XCTAssertNil(r.settings.failures[FakeBoardIdentity.uuid("AAAA")])
        XCTAssertNil(r.settings.failures[FakeBoardIdentity.uuid("CCCC")])
        XCTAssertEqual(r.settingWrites(FakeBoardIdentity.uuid("AAAA")), ["set_brightness"])
        XCTAssertEqual(r.settingWrites(FakeBoardIdentity.uuid("CCCC")), ["set_brightness"])

        // The board that refused is the one that shows a difference.
        XCTAssertEqual(r.settings.differences(for: FakeBoardIdentity.uuid("BBBB")),
                       [.init(reported: .brightness(30), desired: .brightness(80))])
        XCTAssertTrue(r.settings.differences(for: FakeBoardIdentity.uuid("AAAA")).isEmpty)
        XCTAssertTrue(r.settings.differences(for: FakeBoardIdentity.uuid("CCCC")).isEmpty)

        // "对齐" writes it again, to that board only.
        r.transports[FakeBoardIdentity.uuid("BBBB")]!.failCmds.remove("set_brightness")
        r.settings.align(boardID: FakeBoardIdentity.uuid("BBBB"))
        await waitUntilTrue("the board takes the value") { r.settings.differences(for: FakeBoardIdentity.uuid("BBBB")).isEmpty }
        XCTAssertEqual(r.brightness(FakeBoardIdentity.uuid("BBBB")), 80)
        XCTAssertNil(r.settings.failures[FakeBoardIdentity.uuid("BBBB")]?[.brightness])
        XCTAssertEqual(r.settingWrites(FakeBoardIdentity.uuid("AAAA")), ["set_brightness"])
    }

    func testSlowBoardDoesNotDelayTheOthersAndEndsOnTheLatestValue() async throws {
        let r = rig()
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")] { await r.connect(id) }
        try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        r.transports[FakeBoardIdentity.uuid("BBBB")]!.holdCmds.insert("set_brightness")

        r.settings.set(.brightness(40))
        await waitUntilTrue("the quick board has the first value") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 40 }
        await waitUntilTrue("the slow board is still on its first write") {
            r.transports[FakeBoardIdentity.uuid("BBBB")]!.heldCount("set_brightness") == 1
        }
        r.settings.set(.brightness(50))
        r.settings.set(.brightness(60))
        await waitUntilTrue("the quick board has the last value") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 60 }
        XCTAssertEqual(r.transports[FakeBoardIdentity.uuid("BBBB")]!.heldCount("set_brightness"), 1, "one write at a time per board")

        r.transports[FakeBoardIdentity.uuid("BBBB")]!.holdCmds.remove("set_brightness")
        r.transports[FakeBoardIdentity.uuid("BBBB")]!.releaseHeld("set_brightness")
        await waitUntilTrue("the slow board ends on the last value") { r.brightness(FakeBoardIdentity.uuid("BBBB")) == 60 }
        await settle()
        XCTAssertEqual(r.settingWrites(FakeBoardIdentity.uuid("BBBB")).count, 2, "the value in between is never written")
        XCTAssertTrue(r.settings.differences(for: FakeBoardIdentity.uuid("BBBB")).isEmpty)
    }

    // MARK: - A board that is away

    func testBoardThatWasAwayGetsWhatChangedWhenItComesBack() async throws {
        let r = rig()
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")] { await r.connect(id, brightness: 30, color: "#111111", autoIntervalMs: 2000) }
        try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        r.connection(FakeBoardIdentity.uuid("BBBB")).disconnect()
        await waitUntilTrue("the board is away") { r.connection(FakeBoardIdentity.uuid("BBBB")).connectionState != .connected }
        XCTAssertTrue(r.settings.isAvailable, "one connected board is enough")

        r.settings.set(.brightness(90))
        r.settings.set(.color("#abcdef"))
        await waitUntilTrue("the connected board gets both") {
            r.brightness(FakeBoardIdentity.uuid("AAAA")) == 90 && r.transports[FakeBoardIdentity.uuid("AAAA")]!.lastCmdField("set_color", "hex") as? String == "#abcdef"
        }
        XCTAssertEqual(r.settings.summary(of: .brightness), .uniform(.brightness(90)),
                       "the board that is away counts with what it will be given")
        XCTAssertTrue(r.settingWrites(FakeBoardIdentity.uuid("BBBB")).isEmpty)

        let replacement = await r.reconnect(FakeBoardIdentity.uuid("BBBB"))
        await waitUntilTrue("the returning board gets what changed while it was away") {
            replacement.lastCmdField("set_brightness", "raw") as? Int == 90
                && replacement.lastCmdField("set_color", "hex") as? String == "#abcdef"
        }
        await settle()
        XCTAssertEqual(Set(r.settingWrites(FakeBoardIdentity.uuid("BBBB"))), ["set_brightness", "set_color"],
                       "a setting nobody changed is not written again")
        XCTAssertEqual(r.settingWrites(FakeBoardIdentity.uuid("BBBB")).count, 2)
        XCTAssertEqual(r.settingWrites(FakeBoardIdentity.uuid("AAAA")).count, 2, "nothing is sent again to the board that stayed")
    }

    /// M16: a setting changed while a board was away is still written to it
    /// after the app was closed and opened again, and a returning board
    /// whose report differs does not make the app forget it.
    func testASettingChangedWhileABoardWasAwayIsWrittenAfterARelaunch() async throws {
        let r = rig()
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")] { await r.connect(id, brightness: 30) }
        try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        r.connection(FakeBoardIdentity.uuid("BBBB")).disconnect()
        await waitUntilTrue("the board is away") { r.connection(FakeBoardIdentity.uuid("BBBB")).connectionState != .connected }
        r.settings.set(.brightness(90))
        await waitUntilTrue("the connected board gets it") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 90 }
        XCTAssertTrue(r.settingWrites(FakeBoardIdentity.uuid("BBBB")).isEmpty)

        // The app is closed and opened again; B comes back reporting 30.
        r.relaunchSettings()
        let replacement = await r.reconnect(FakeBoardIdentity.uuid("BBBB"))
        await waitUntilTrue("the returning board gets what changed while it was away, after the relaunch") {
            replacement.lastCmdField("set_brightness", "raw") as? Int == 90
        }
        XCTAssertEqual(r.settings.intents[FakeBoardIdentity.uuid("BBBB")]?.brightness, 90,
                       "the intent was not replaced by the board's old report")
    }

    func testASettingThatWasWrittenBeforeARelaunchIsNotWrittenAgain() async throws {
        let r = rig()
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")] { await r.connect(id, brightness: 30) }
        try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        r.settings.set(.brightness(90))
        await waitUntilTrue("both get it") { [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")].allSatisfy { r.brightness($0) == 90 } }
        XCTAssertNil(r.defaults.data(forKey: PeerSettingsDispatcher.pendingKey), "nothing is waiting")

        r.relaunchSettings()
        _ = await r.reconnect(FakeBoardIdentity.uuid("BBBB"))
        await settle()
        XCTAssertTrue(r.settingWrites(FakeBoardIdentity.uuid("BBBB")).isEmpty, "the returning board is not written again")
    }

    func testWriteCutOffByADropIsSentAgainWhenTheBoardComesBack() async throws {
        let r = rig()
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")] { await r.connect(id, brightness: 30) }
        try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        r.transports[FakeBoardIdentity.uuid("BBBB")]!.holdCmds.insert("set_brightness")

        r.settings.set(.brightness(120))
        await waitUntilTrue("the write is on its way") { r.transports[FakeBoardIdentity.uuid("BBBB")]!.heldCount("set_brightness") == 1 }
        r.connection(FakeBoardIdentity.uuid("BBBB")).disconnect()
        await waitUntilTrue("the board is away") { r.connection(FakeBoardIdentity.uuid("BBBB")).connectionState != .connected }
        await settle()
        XCTAssertNil(r.settings.failures[FakeBoardIdentity.uuid("BBBB")], "a dropped link is not a refusal")

        let replacement = await r.reconnect(FakeBoardIdentity.uuid("BBBB"))
        await waitUntilTrue("the returning board gets the value") {
            replacement.lastCmdField("set_brightness", "raw") as? Int == 120
        }
    }

    func testNothingIsWrittenWhileEverySelectedBoardIsAway() async throws {
        let r = rig()
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")] { await r.connect(id, brightness: 30) }
        try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")] {
            r.connection(id).disconnect()
            await waitUntilTrue("\(id) is away") { r.connection(id).connectionState != .connected }
        }
        XCTAssertFalse(r.settings.isAvailable)

        r.settings.set(.brightness(90))
        XCTAssertTrue(r.settings.intents.isEmpty, "a control that is not available records nothing")

        let replacement = await r.reconnect(FakeBoardIdentity.uuid("AAAA"))
        await settle()
        XCTAssertNil(replacement.lastCmdField("set_brightness", "raw"))
    }

    // MARK: - Selecting writes nothing

    func testChangingTheSelectionWritesNothingAndShowsMultipleValues() async throws {
        let r = rig()
        let a = await r.connect(FakeBoardIdentity.uuid("AAAA"), brightness: 30, color: "#111111", autoIntervalMs: 1000)
        await r.connect(FakeBoardIdentity.uuid("BBBB"), brightness: 80, color: "#222222", autoIntervalMs: 3000)
        await r.connect(FakeBoardIdentity.uuid("CCCC"), brightness: 80, color: "#222222", autoIntervalMs: 3000)
        r.sessions.select(a)

        let mirror = try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        await settle()
        XCTAssertEqual(r.settings.summary(of: .brightness), .mixed([.brightness(30), .brightness(80)]))
        XCTAssertEqual(r.settings.summary(of: .color), .mixed([.color("#111111"), .color("#222222")]))
        XCTAssertEqual(r.settings.summary(of: .autoInterval), .mixed([.autoInterval(ms: 1000), .autoInterval(ms: 3000)]))
        XCTAssertTrue(r.settings.sharedValues.isEmpty)
        XCTAssertTrue(r.settings.differences(for: FakeBoardIdentity.uuid("AAAA")).isEmpty, "boards that differ from each other are not out of step")

        try r.target([FakeBoardIdentity.uuid("BBBB"), FakeBoardIdentity.uuid("CCCC")], mode: .stitched)
        await settle()
        XCTAssertEqual(r.settings.summary(of: .brightness), .uniform(.brightness(80)))
        r.selection.target = .group(mirror.id)
        await settle()
        r.selection.target = .single
        await settle()
        XCTAssertEqual(r.settings.summary(of: .brightness), .uniform(.brightness(30)))
        r.sessions.select(r.session(FakeBoardIdentity.uuid("BBBB")))
        await settle()

        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB"), FakeBoardIdentity.uuid("CCCC")] {
            XCTAssertTrue(r.settingWrites(id).isEmpty, "\(id) was written by a selection change")
        }
        XCTAssertNil(r.defaults.data(forKey: PeerSettingsDispatcher.intentKey), "nothing was asked of any board")
    }

    func testTouchingAControlGivesEverySelectedBoardTheValue() async throws {
        let r = rig()
        await r.connect(FakeBoardIdentity.uuid("AAAA"), brightness: 30)
        await r.connect(FakeBoardIdentity.uuid("BBBB"), brightness: 80)
        try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        XCTAssertNil(r.settings.summary(of: .brightness).uniformValue)

        r.settings.set(.brightness(50))

        XCTAssertEqual(r.settings.summary(of: .brightness), .uniform(.brightness(50)))
        await waitUntilTrue("both boards get it") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 50 && r.brightness(FakeBoardIdentity.uuid("BBBB")) == 50 }
        // The fake boards do not report again; an accepted write is enough.
        XCTAssertTrue(r.settings.differences(for: FakeBoardIdentity.uuid("AAAA")).isEmpty)
        XCTAssertTrue(r.settings.differences(for: FakeBoardIdentity.uuid("BBBB")).isEmpty)
    }

    func testWriteWaitingForABoardIsDroppedWhenTheBoardLeavesTheSelection() async throws {
        let r = rig()
        let a = await r.connect(FakeBoardIdentity.uuid("AAAA"), brightness: 30)
        await r.connect(FakeBoardIdentity.uuid("BBBB"), brightness: 30)
        r.sessions.select(a)
        try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        r.connection(FakeBoardIdentity.uuid("BBBB")).disconnect()
        await waitUntilTrue("the board is away") { r.connection(FakeBoardIdentity.uuid("BBBB")).connectionState != .connected }
        r.settings.set(.brightness(90))
        await waitUntilTrue("the connected board gets it") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 90 }

        r.selection.target = .single
        await settle()
        let replacement = await r.reconnect(FakeBoardIdentity.uuid("BBBB"))
        await settle()

        XCTAssertNil(replacement.lastCmdField("set_brightness", "raw"),
                     "a board that is no longer selected is not written when it comes back")
    }

    func testFailedWriteIsNotTriedAgainOnceTheBoardLeavesTheSelection() async throws {
        let r = rig()
        let a = await r.connect(FakeBoardIdentity.uuid("AAAA"), brightness: 30)
        await r.connect(FakeBoardIdentity.uuid("BBBB"), brightness: 30)
        r.sessions.select(a)
        try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        r.transports[FakeBoardIdentity.uuid("BBBB")]!.holdCmds.insert("set_brightness")
        r.transports[FakeBoardIdentity.uuid("BBBB")]!.failCmds.insert("set_brightness")
        var reported: [String] = []
        r.settings.onFailure = { reported.append($0) }

        r.settings.set(.brightness(50))
        await waitUntilTrue("the write is on its way") { r.transports[FakeBoardIdentity.uuid("BBBB")]!.heldCount("set_brightness") == 1 }
        r.selection.target = .single
        await settle()
        // The board refuses the write that was already out; another try
        // would now go straight through.
        r.transports[FakeBoardIdentity.uuid("BBBB")]!.holdCmds.remove("set_brightness")
        r.transports[FakeBoardIdentity.uuid("BBBB")]!.releaseHeld("set_brightness")
        // Longer than both waits between tries.
        await settle()
        await settle()

        XCTAssertEqual(r.settingWrites(FakeBoardIdentity.uuid("BBBB")), ["set_brightness"],
                       "a board that left the selection is not written again")
        XCTAssertNil(r.settings.failures[FakeBoardIdentity.uuid("BBBB")])
        XCTAssertTrue(reported.isEmpty, "its outcome is no one's")
    }

    func testReturningBoardIsNotGivenAnotherUnitsIntentAfterASelectionChange() async throws {
        let r = rig()
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB"), FakeBoardIdentity.uuid("CCCC")] { await r.connect(id, brightness: 30) }
        // The board is in a stitch whose brightness was set earlier.
        let stitch = try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("CCCC")], mode: .stitched)
        r.settings.set(.brightness(20))
        await waitUntilTrue("the stitch gets it") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 20 && r.brightness(FakeBoardIdentity.uuid("CCCC")) == 20 }

        // It is also in a mirror group, where a change waits for it.
        try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        r.connection(FakeBoardIdentity.uuid("AAAA")).disconnect()
        await waitUntilTrue("the board is away") { r.connection(FakeBoardIdentity.uuid("AAAA")).connectionState != .connected }
        r.settings.set(.brightness(80))
        await waitUntilTrue("the connected board gets it") { r.brightness(FakeBoardIdentity.uuid("BBBB")) == 80 }

        r.selection.target = .group(stitch.id)
        await settle()
        let replacement = await r.reconnect(FakeBoardIdentity.uuid("AAAA"))
        await settle()

        XCTAssertNil(replacement.lastCmdField("set_brightness", "raw"),
                     "nobody touched a control while the stitch was selected")
        XCTAssertEqual(r.settingWrites(FakeBoardIdentity.uuid("CCCC")).count, 1)
    }

    // MARK: - Differences

    func testValueChangedOnABoardOfItsOwnBecomesItsValue() async throws {
        let r = rig()
        let a = await r.connect(FakeBoardIdentity.uuid("AAAA"), brightness: 30)
        r.sessions.select(a)
        await settle()
        XCTAssertEqual(r.settings.members.map(\.boardID), [FakeBoardIdentity.uuid("AAAA")])

        r.settings.set(.brightness(80))
        await waitUntilTrue("the board gets it") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 80 }
        try await r.report(FakeBoardIdentity.uuid("AAAA"), brightness: 80)
        await settle()
        XCTAssertEqual(r.settings.intents[FakeBoardIdentity.uuid("AAAA")]?.brightness, 80)

        // Someone turns it down on the board.
        try await r.report(FakeBoardIdentity.uuid("AAAA"), brightness: 55)
        await waitUntilTrue("the board's own value replaces what was asked") {
            r.settings.intents[FakeBoardIdentity.uuid("AAAA")]?.brightness == nil
        }
        XCTAssertEqual(r.settings.summary(of: .brightness), .uniform(.brightness(55)))
        XCTAssertTrue(r.settings.differences(for: FakeBoardIdentity.uuid("AAAA")).isEmpty)
        await settle()
        XCTAssertEqual(r.settingWrites(FakeBoardIdentity.uuid("AAAA")), ["set_brightness"], "the board is not written back")
    }

    /// Row 33 with two boards: a press on B's own button changes B only. A
    /// and B are written nothing, B keeps the board's value as its own, and
    /// the control shows the boards now differ.
    func testAButtonPressOnOneOfTwoBoardsChangesOnlyThatBoard() async throws {
        let r = rig()
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")] { await r.connect(id, brightness: 30) }
        try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        r.settings.set(.brightness(80))
        await waitUntilTrue("both boards get it") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 80 && r.brightness(FakeBoardIdentity.uuid("BBBB")) == 80 }
        try await r.report(FakeBoardIdentity.uuid("AAAA"), brightness: 80)
        try await r.report(FakeBoardIdentity.uuid("BBBB"), brightness: 80)
        await settle()
        let writes = [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")].map(r.settingWrites)

        // B4 on B.
        try await r.report(FakeBoardIdentity.uuid("BBBB"), brightness: 55)
        await waitUntilTrue("B's own value replaces what was asked of it") {
            r.settings.intents[FakeBoardIdentity.uuid("BBBB")]?.brightness == nil
        }
        await settle()

        XCTAssertEqual(r.settings.intents[FakeBoardIdentity.uuid("AAAA")]?.brightness, 80, "A keeps what was asked of it")
        XCTAssertEqual([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")].map(r.settingWrites), writes, "nobody is written: the press is not forwarded")
        guard case .mixed = r.settings.summary(of: .brightness) else {
            return XCTFail("the boards differ now: \(r.settings.summary(of: .brightness))")
        }
    }

    func testValueChangedOnAStitchMemberShowsADifferenceUntilAligned() async throws {
        let r = rig()
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")] { await r.connect(id, brightness: 30) }
        let group = try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .stitched)
        XCTAssertEqual(r.settings.members.map(\.unitKey), [group.id.uuidString, group.id.uuidString],
                       "the boards of a stitch share one intent")

        r.settings.set(.brightness(80))
        await waitUntilTrue("both boards get it") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 80 && r.brightness(FakeBoardIdentity.uuid("BBBB")) == 80 }
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")] { try await r.report(id, brightness: 80) }

        try await r.report(FakeBoardIdentity.uuid("BBBB"), brightness: 55)
        await waitUntilTrue("the member shows where it differs") {
            r.settings.differences(for: FakeBoardIdentity.uuid("BBBB")) == [.init(reported: .brightness(55), desired: .brightness(80))]
        }
        XCTAssertTrue(r.settings.differences(for: FakeBoardIdentity.uuid("AAAA")).isEmpty)
        XCTAssertEqual(r.settings.summary(of: .brightness), .uniform(.brightness(80)), "the stitch keeps its value")
        await settle()
        XCTAssertEqual(r.settingWrites(FakeBoardIdentity.uuid("BBBB")).count, 1, "showing a difference writes nothing")

        r.settings.align(boardID: FakeBoardIdentity.uuid("BBBB"))
        await waitUntilTrue("the member is written again") { r.settingWrites(FakeBoardIdentity.uuid("BBBB")).count == 2 }
        XCTAssertEqual(r.brightness(FakeBoardIdentity.uuid("BBBB")), 80)
        try await r.report(FakeBoardIdentity.uuid("BBBB"), brightness: 80)
        await waitUntilTrue("the difference is gone") { r.settings.differences(for: FakeBoardIdentity.uuid("BBBB")).isEmpty }
        XCTAssertEqual(r.settingWrites(FakeBoardIdentity.uuid("AAAA")).count, 1, "aligning one board leaves the other alone")
    }

    // MARK: - Across launches

    func testIntentIsKeptAcrossLaunchesAndALaunchWritesNothing() async throws {
        let r = rig()
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")] { await r.connect(id, brightness: 30) }
        let group = try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .stitched)
        r.settings.set(.brightness(80))
        r.settings.set(.color("#abcdef"))
        await waitUntilTrue("both boards get both") { [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")].allSatisfy { r.settingWrites($0).count == 2 } }
        try await r.report(FakeBoardIdentity.uuid("AAAA"), brightness: 80)

        r.relaunchSettings()
        await settle()

        XCTAssertEqual(r.settings.intents[group.id.uuidString],
                       PeerSettings.Values(brightness: 80, colorHex: "#abcdef"))
        XCTAssertEqual([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")].map { r.settingWrites($0).count }, [2, 2], "a launch writes nothing")
        // The member that still reports its old value is shown, not written.
        XCTAssertEqual(r.settings.differences(for: FakeBoardIdentity.uuid("BBBB")).map(\.field), [.brightness])
        XCTAssertTrue(r.settings.differences(for: FakeBoardIdentity.uuid("AAAA")).isEmpty)
    }

    // MARK: - Brightness of several units moves together and keeps its differences (F1, M18)

    func testTheMasterBrightnessMovesEveryBoardByTheSameStepAndKeepsTheirDifferences() async throws {
        let r = rig()
        await r.connect(FakeBoardIdentity.uuid("AAAA"), brightness: 40)
        await r.connect(FakeBoardIdentity.uuid("BBBB"), brightness: 160)
        try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        XCTAssertEqual(r.settings.brightnessUnits.map(\.value), [40, 160])
        XCTAssertEqual(r.settings.brightnessMean, 100)

        r.settings.beginBrightnessGesture()
        r.settings.setBrightness(masterValue: 120)
        await waitUntilTrue("both boards moved by 20") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 60 && r.brightness(FakeBoardIdentity.uuid("BBBB")) == 180 }
        XCTAssertNotEqual(r.brightness(FakeBoardIdentity.uuid("AAAA")), 120, "no board is set to the master's value")
        XCTAssertNotEqual(r.brightness(FakeBoardIdentity.uuid("BBBB")), 120)

        // Back within the same gesture: the differences are as they were.
        r.settings.setBrightness(masterValue: 100)
        await waitUntilTrue("both boards back") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 40 && r.brightness(FakeBoardIdentity.uuid("BBBB")) == 160 }

        // The board at the limit stops while the other goes on.
        r.settings.setBrightness(masterValue: 190)
        await waitUntilTrue("B at its limit, A still moving") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 130 && r.brightness(FakeBoardIdentity.uuid("BBBB")) == 200 }
    }

    func testAStitchIsOneUnitOfTheMasterBrightness() async throws {
        let r = rig()
        await r.connect(FakeBoardIdentity.uuid("AAAA"), brightness: 50)
        await r.connect(FakeBoardIdentity.uuid("BBBB"), brightness: 50)
        try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .stitched)

        XCTAssertEqual(r.settings.brightnessUnits.count, 1, "a stitched group has one value")
        r.settings.beginBrightnessGesture()
        r.settings.setBrightness(masterValue: 90)
        await waitUntilTrue("both members get the group's one value") {
            r.brightness(FakeBoardIdentity.uuid("AAAA")) == 90 && r.brightness(FakeBoardIdentity.uuid("BBBB")) == 90
        }
    }

    func testSyncAllMakesTheBoardsEqualAndAUnitSliderTouchesOnlyThatUnit() async throws {
        let r = rig()
        await r.connect(FakeBoardIdentity.uuid("AAAA"), brightness: 40)
        await r.connect(FakeBoardIdentity.uuid("BBBB"), brightness: 160)
        try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)

        r.settings.setBrightness(70, forUnit: FakeBoardIdentity.uuid("BBBB"))
        await waitUntilTrue("B alone moved") { r.brightness(FakeBoardIdentity.uuid("BBBB")) == 70 }
        XCTAssertNil(r.brightness(FakeBoardIdentity.uuid("AAAA")), "A was not written")

        r.settings.syncAllBrightness(to: 100)
        await waitUntilTrue("both equal") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 100 && r.brightness(FakeBoardIdentity.uuid("BBBB")) == 100 }
    }

    func testASingleBoardFollowsTheSliderExactly() async throws {
        let r = rig()
        let session = await r.connect(FakeBoardIdentity.uuid("AAAA"), brightness: 40)
        r.sessions.select(session)
        await settle()   // the selection learns who the board is
        r.settings.beginBrightnessGesture()
        r.settings.setBrightness(masterValue: 133)
        await waitUntilTrue("A got the slider's value") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 133 }
    }

    // MARK: - One board, and the Control Center model

    func testControlCenterSettingsGoToTheSelectedBoardsNotTheBoardOnScreen() async throws {
        let r = rig()
        let outsider = await r.connect("OUTSIDER", brightness: 120)
        await r.connect(FakeBoardIdentity.uuid("AAAA"), brightness: 30)
        await r.connect(FakeBoardIdentity.uuid("BBBB"), brightness: 30)
        r.sessions.select(outsider)
        try r.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        let model = BoardControlCenterModel()
        model.peerSettings = r.settings

        model.sync(from: outsider.connection.status)
        XCTAssertEqual(model.draftBrightness, 30, "the controls show the selected boards' value")

        model.setBrightness(77, connection: outsider.connection)
        await model.setColor(hex: "#12AB34", connection: outsider.connection)
        model.setAutoInterval(2.5, connection: outsider.connection)

        await waitUntilTrue("both selected boards get all three") {
            [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")].allSatisfy {
                r.brightness($0) == 77
                    && r.transports[$0]!.lastCmdField("set_color", "hex") as? String == "#12ab34"
                    && r.transports[$0]!.lastCmdField("set_auto_interval", "ms") as? Int == 2500
            }
        }
        XCTAssertTrue(r.settingWrites("OUTSIDER").isEmpty)
    }

    /// The hardware suites build their group controls with this helper.
    func testGroupControlCenterModelWritesToEveryMemberOfTheGroup() async throws {
        let r = rig()
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")] { await r.connect(id, brightness: 30) }
        let group = r.groups.create(name: "硬件组")
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")] {
            try r.groups.addMember(groupID: group.id, member: .init(physicalBoardID: id, displayName: id))
        }
        let controls = groupControlCenterModel(
            group: group.id, sessions: r.sessions, groups: r.groups, defaults: makeIsolatedDefaults())

        controls.setBrightness(61, connection: r.connection(FakeBoardIdentity.uuid("AAAA")))

        await waitUntilTrue("both members get it") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 61 && r.brightness(FakeBoardIdentity.uuid("BBBB")) == 61 }
    }

    /// The Control Center's slider (and so the watch's crown, which goes
    /// through the same model) moves two boards relatively.
    func testTheControlCenterSliderMovesDifferentBoardsRelatively() async throws {
        let r = rig()
        await r.connect(FakeBoardIdentity.uuid("AAAA"), brightness: 40)
        await r.connect(FakeBoardIdentity.uuid("BBBB"), brightness: 160)
        let group = r.groups.create(name: "硬件组")
        r.groups.setMode(id: group.id, mode: .mirror)
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")] {
            try r.groups.addMember(groupID: group.id, member: .init(physicalBoardID: id, displayName: id))
        }
        let controls = groupControlCenterModel(
            group: group.id, sessions: r.sessions, groups: r.groups, defaults: makeIsolatedDefaults())
        controls.sync(from: r.connection(FakeBoardIdentity.uuid("AAAA")).status)
        XCTAssertEqual(controls.draftBrightness, 100, "the slider stands at the mean while the boards differ")

        controls.brightnessDragBegan()
        controls.setBrightness(130, connection: r.connection(FakeBoardIdentity.uuid("AAAA")))
        await waitUntilTrue("both moved by 30") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 70 && r.brightness(FakeBoardIdentity.uuid("BBBB")) == 190 }
    }

    /// A unit at its limit, and a release before the throttled last value is
    /// sent: the last value is applied to the values the drag began from, and
    /// a drag that follows at once goes on from them (M18, F1 step 4).
    func testReleasingTheSliderBeforeTheLastValueIsSentDoesNotDriftAClampedUnit() async throws {
        let r = rig()
        await r.connect(FakeBoardIdentity.uuid("AAAA"), brightness: 20)
        await r.connect(FakeBoardIdentity.uuid("BBBB"), brightness: 190)
        let group = r.groups.create(name: "硬件组")
        r.groups.setMode(id: group.id, mode: .mirror)
        for id in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")] {
            try r.groups.addMember(groupID: group.id, member: .init(physicalBoardID: id, displayName: id))
        }
        let controls = groupControlCenterModel(
            group: group.id, sessions: r.sessions, groups: r.groups, defaults: makeIsolatedDefaults())
        controls.sync(from: r.connection(FakeBoardIdentity.uuid("AAAA")).status)
        let a = r.connection(FakeBoardIdentity.uuid("AAAA"))
        XCTAssertEqual(controls.draftBrightness, 105)

        controls.brightnessDragBegan()
        controls.setBrightness(120, connection: a)
        await waitUntilTrue("mid-drag value sent, B clamped") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 35 && r.brightness(FakeBoardIdentity.uuid("BBBB")) == 200 }
        controls.setBrightness(125, connection: a)   // waits for the sender's interval
        // The slider's release arrives before it is sent: nothing to call.

        await waitUntilTrue("the last value is 20 above the start") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 40 }
        XCTAssertEqual(r.brightness(FakeBoardIdentity.uuid("BBBB")), 200)

        // A new drag at once: the thumb stands at 125, a step of 1 is 1.
        controls.brightnessDragBegan()
        controls.setBrightness(126, connection: a)
        await waitUntilTrue("one step moves A by one") { r.brightness(FakeBoardIdentity.uuid("AAAA")) == 41 }
    }

    func testRefusedWriteReachesTheControlCenterAsAnError() async throws {
        let r = rig()
        let a = await r.connect(FakeBoardIdentity.uuid("AAAA"), brightness: 30)
        r.sessions.select(a)
        let model = BoardControlCenterModel()
        model.peerSettings = r.settings
        r.transports[FakeBoardIdentity.uuid("AAAA")]!.failCmds.insert("set_brightness")

        model.setBrightness(77, connection: a.connection)

        await waitUntilTrue("the refusal is shown") { model.errorMessage != nil }
        XCTAssertEqual(r.settings.differences(for: FakeBoardIdentity.uuid("AAAA")),
                       [.init(reported: .brightness(30), desired: .brightness(77))])
    }
}

// MARK: - Five units

extension PeerSettingsDispatcherTests {
    private static let five = [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB"), FakeBoardIdentity.uuid("CCCC"), FakeBoardIdentity.uuid("DDDD"), FakeBoardIdentity.uuid("EEEE")]
    private static let startBrightness = [20, 60, 100, 140, 180]

    private func fiveMirrorRig() async throws -> Rig {
        let r = rig()
        for (id, value) in zip(Self.five, Self.startBrightness) { await r.connect(id, brightness: value) }
        try r.target(Self.five, mode: .mirror)
        return r
    }

    func testFiveMirroredBoardsAreFiveUnitsAndAFiveStitchIsOne() async throws {
        let mirror = try await fiveMirrorRig()
        XCTAssertEqual(mirror.settings.brightnessUnits.count, 5)
        XCTAssertEqual(mirror.settings.brightnessUnits.map(\.value), Self.startBrightness)
        let stitch = rig()
        for id in Self.five { await stitch.connect(id, brightness: 50) }
        try stitch.target(Self.five, mode: .stitched)
        XCTAssertEqual(stitch.settings.brightnessUnits.count, 1)
    }

    func testTheMasterMovesFiveUnitsByOneStepClampsAndRestoresTheDifferences() async throws {
        let r = try await fiveMirrorRig()
        XCTAssertEqual(r.settings.brightnessMean, 100)
        r.settings.beginBrightnessGesture()
        r.settings.setBrightness(masterValue: 110)
        await waitUntilTrue("every board moved by 10") {
            Self.five.indices.allSatisfy { r.brightness(Self.five[$0]) == Self.startBrightness[$0] + 10 }
        }
        r.settings.setBrightness(masterValue: 100)
        await waitUntilTrue("every board back") {
            Self.five.indices.allSatisfy { r.brightness(Self.five[$0]) == Self.startBrightness[$0] }
        }
        // The brightest stops at its limit while the others go on.
        r.settings.setBrightness(masterValue: 190)
        let limit = r.settings.brightnessUnits[4].range.upperBound
        await waitUntilTrue("E at its limit, A still moving") {
            r.brightness(FakeBoardIdentity.uuid("EEEE")) == limit && r.brightness(FakeBoardIdentity.uuid("AAAA")) == 110
        }
    }

    func testOneUnitsSliderWritesOnlyThatUnitAndMatchAllWritesAllFive() async throws {
        let r = try await fiveMirrorRig()
        r.settings.setBrightness(77, forUnit: FakeBoardIdentity.uuid("CCCC"))
        await waitUntilTrue("C moved") { r.brightness(FakeBoardIdentity.uuid("CCCC")) == 77 }
        for id in Self.five where id != FakeBoardIdentity.uuid("CCCC") { XCTAssertNil(r.brightness(id), "\(id) was not written") }

        r.settings.syncAllBrightness(to: 90)
        await waitUntilTrue("all five equal") { Self.five.allSatisfy { r.brightness($0) == 90 } }
    }

    func testASlowBoardDoesNotDelayTheOtherFour() async throws {
        let r = try await fiveMirrorRig()
        r.transports[FakeBoardIdentity.uuid("EEEE")]!.holdCmds = ["set_brightness"]
        r.settings.syncAllBrightness(to: 120)
        await waitUntilTrue("the four others got it") { Self.five.dropLast().allSatisfy { r.brightness($0) == 120 } }
        XCTAssertNil(r.brightness(FakeBoardIdentity.uuid("EEEE")), "E still waits for its reply")
        r.transports[FakeBoardIdentity.uuid("EEEE")]!.holdCmds = []
        r.transports[FakeBoardIdentity.uuid("EEEE")]!.releaseHeld("set_brightness")
    }

    func testAnOfflineBoardGetsTheValueWhenItReturns() async throws {
        let r = try await fiveMirrorRig()
        r.connection(FakeBoardIdentity.uuid("DDDD")).disconnect()
        r.settings.syncAllBrightness(to: 111)
        await waitUntilTrue("the four online got it") {
            [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB"), FakeBoardIdentity.uuid("CCCC"), FakeBoardIdentity.uuid("EEEE")].allSatisfy { r.brightness($0) == 111 }
        }
        let back = await r.reconnect(FakeBoardIdentity.uuid("DDDD"))
        await waitUntilTrue("D got it on return") { back.lastCmdField("set_brightness", "raw") as? Int == 111 }
    }

    func testAMasterTickIsOneReconcileAndOnePersistForAllUnits() async throws {
        let r = try await fiveMirrorRig()
        r.settings.beginBrightnessGesture()
        let before = r.settings.persistCount
        r.settings.setBrightness(masterValue: 120)
        XCTAssertEqual(r.settings.persistCount - before, 1, "five units are written in one batch")
    }

    func testAnOfflineUnitIsNamedByItsSavedBoardNotItsKey() async throws {
        let r = try await fiveMirrorRig()
        r.boards.upsert(KnownBoard(id: "saved-d", name: "客厅的板", physicalBoardID: FakeBoardIdentity.uuid("DDDD")))
        r.connection(FakeBoardIdentity.uuid("DDDD")).disconnect()
        let name = r.settings.brightnessUnits.first { $0.key == FakeBoardIdentity.uuid("DDDD") }?.name
        XCTAssertEqual(name, "客厅的板")
    }
}
