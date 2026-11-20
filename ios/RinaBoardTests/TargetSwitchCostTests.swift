import SwiftUI
import UIKit
import XCTest
import RinaCore
@testable import RinaBoard

/// V: choosing another target in the "控制对象" menu must not stall the app.
/// Mounts the real root view over two fake boards (each with a 64-face
/// library), switches board->board, board->group, group->board through the
/// switcher the menus use, and records per switch: how long `select` itself
/// runs, how busy the main run loop is afterwards, the body evaluations per
/// view type, and the reads each board was asked.
///
/// Opt-in (`RINA_PERF_GATE=1`; on a simulator pass
/// `TEST_RUNNER_RINA_PERF_GATE=1` to xcodebuild), and run on its own. Its
/// counts are not repeatable yet. Run first in the host process it usually
/// meets the budgets, but on a loaded machine the first visit's library read
/// can spill into the next switch. After any other test, even one that
/// mounts nothing, the same switches cost 22-54 bodies and RootTabView
/// re-runs with "@self changed", most likely because
/// its parent still supplies a new connection on every switch (item V
/// step 4, not done). Saved defaults are not the cause: the host's saved
/// settings are the same in both runs.
/// Back in the default plan once the counts stop depending on order.
@MainActor
final class TargetSwitchCostTests: XCTestCase {
    private var rig: PageRig?

    override func tearDown() async throws {
        #if DEBUG
        ViewBodyCounter.isEnabled = false
        #endif
        rig?.unmount()
        rig = nil
    }

    struct SwitchCost: CustomStringConvertible {
        let label: String
        var selectMs: Double
        var firstTurnMs: Double
        var busyMs: Double
        var longestMs: Double
        var hitches: Int
        var bodies: Int
        var top: [(name: String, count: Int)]
        var reads: [String: Int]
        var newCells = 0
        var heightChanges = 0
        var dequeues = 0
        var sizings = 0
        var batches = 0
        var listEvents: [String] = []
        /// Requests that change a board (commands, frames, uploads).
        var boardWrites = 0
        /// Defaults keys written during the measurement, with how many of
        /// those writes ran on the main thread.
        var savedKeys: [String: Int] = [:]
        var savedOnMain: [String: Int] = [:]
        var insertsOrDeletes: Int {
            listEvents.filter { $0.hasPrefix("insert") || $0.hasPrefix("delete") }.count
        }
        var description: String {
            var byBase: [String: Int] = [:]
            for entry in top { byBase[String(entry.name.prefix { $0 != "<" }), default: 0] += entry.count }
            let tops = byBase.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(40).map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
            let readText = reads.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            let savedText = savedKeys.sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value) (main \(savedOnMain[$0.key] ?? 0))" }.joined(separator: " ")
            return String(format: "%@: select %.1f ms, first turn %.1f ms, busy %.1f ms, longest %.1f ms, >16ms stretches %d, bodies %d, new list cells %d, list height changes %d, cells dequeued %d, cell self-sizings %d, batch updates %d %@\n  reads: %@\n  board writes: %d\n  saved: %@\n  views: %@",
                          label, selectMs, firstTurnMs, busyMs, longestMs, hitches, bodies, newCells, heightChanges, dequeues, sizings, batches,
                          listEvents.joined(separator: " "), readText, boardWrites, savedText, tops)
        }
    }

    func testTargetSwitchCost() async throws {
        #if !DEBUG
        throw XCTSkip("needs the DEBUG body counter")
        #else
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RINA_PERF_GATE"] == "1",
                          "RINA_PERF_GATE not set; the counts depend on test order (see the class comment)")
        try XCTSkipUnless(UIApplication.shared.applicationState == .active,
                          "requires the host app to be foregrounded for real render passes")
        let defaults = try XCTUnwrap(makeIsolatedDefaults() as? CountingUserDefaults)
        let rig = PageRig(defaults: defaults)
        self.rig = rig
        let faces = try Self.facesDocument(count: 64)
        for id in ["AAAA", "BBBB"] {
            let bleID = "ble:\(UUID().uuidString)"
            let session = rig.boards.sessions.session(for: bleID, name: "board \(id)")
            let transport = GroupControlFakeTransport()
            transport.wifiBoardId = id
            transport.caps.append("faces_conditional_read_v1")
            transport.facesDocument = faces
            _ = await session.connection.connect(using: transport)
            rig.boards.adopt(transport, as: id)
            rig.knownBoards.upsert(KnownBoard(id: bleID, name: "board \(id)", physicalBoardID: id))
        }
        let group = try rig.boards.target(["AAAA", "BBBB"], mode: .stitched)
        // A group that has been used before already knows its members' saved
        // ids and names: record them as the auto-connector does on the first
        // visit, so the switches below measure a group as it usually is.
        for id in ["AAAA", "BBBB"] {
            let proven = try XCTUnwrap(rig.boards.sessions.session(matchingGroupMember: id))
            for knownID in proven.knownIdentifiers {
                rig.boards.groups.rememberKnownBoardID(knownID, forPhysicalBoardID: id,
                                                       name: proven.connection.deviceName)
            }
        }
        rig.boards.selection.target = .single
        rig.boards.sessions.select(rig.boards.session("AAAA"))
        let settingsBoards = SettingsBoardStore(sessions: rig.boards.sessions, boardStore: rig.knownBoards,
                                                defaults: rig.defaults)
        try rig.mount(RootTabView().environment(settingsBoards))
        // The host app's own window keeps drawing (its starfield runs at 60
        // fps) under the rig's: hide it so only the rig's pages are measured.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let hostWindows = scene.windows.filter { $0.rootViewController !== rig.hostController && !$0.isHidden }
        hostWindows.forEach { $0.isHidden = true }
        defer { hostWindows.forEach { $0.isHidden = false } }
        // Boot overlay, draft restore, the first sync and face read. A loaded
        // machine can take far longer than usual: wait for the loader to be
        // gone and every card revealed, then a quiet second.
        let bootDeadline = ContinuousClock.now + .seconds(60)
        while (rig.bootLoader.isVisible || !rig.bootLoader.isCardRevealed(index: 2)
               || rig.faceLibrary.faceDocument.faces.isEmpty), ContinuousClock.now < bootDeadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertFalse(rig.bootLoader.isVisible, "the loader never finished")
        try? await Task.sleep(for: .seconds(2))

        var cellClass: AnyClass?
        func findCell(_ view: UIView) { if let list = view as? UICollectionView, let cell = list.visibleCells.first { cellClass = type(of: cell) }; view.subviews.forEach(findCell) }
        if let root = rig.hostController?.view { findCell(root) }
        ListActivity.install(cellClass: cellClass)
        let switcher = rig.targetSwitcher
        let boardA = try XCTUnwrap(rig.knownBoards.boards.first { $0.physicalBoardID == "AAAA" }?.id)
        let boardB = try XCTUnwrap(rig.knownBoards.boards.first { $0.physicalBoardID == "BBBB" }?.id)
        let steps: [(String, ControlTargetChoice)] = [
            ("A->B", .board(boardB)), ("B->A", .board(boardA)),
            ("A->group", .group(group.id)), ("group->B", .board(boardB)),
            ("B->group", .group(group.id)), ("group->A", .board(boardA)),
        ]
        var results: [SwitchCost] = [await measure("idle before", rig: rig) {}]
        for round in 0..<2 {
            for (label, choice) in steps {
                results.append(await measure("r\(round) \(label)", rig: rig) { switcher.select(choice) })
            }
        }
        results.append(await measure("idle after", rig: rig) {})
        if let soakDirectory = ProcessInfo.processInfo.environment["RINA_SWITCH_SOAK"] {
            // Profiling aid: an idle stretch, then a switching stretch of the
            // same length, each announced by a marker file, so a sampler can
            // take one profile of each and subtract.
            for phase in ["idle", "switch"] {
                FileManager.default.createFile(atPath: soakDirectory + "/\(phase)-started", contents: Data())
                for index in 0..<45 {
                    if phase == "switch" {
                        // RINA_SWITCH_SOAK_STEPS=boards keeps to board->board.
                        let soakSteps = ProcessInfo.processInfo.environment["RINA_SWITCH_SOAK_STEPS"] == "boards"
                            ? [steps[0], steps[1]] : steps
                        let (_, choice) = soakSteps[index % soakSteps.count]
                        switcher.select(choice)
                    }
                    try? await Task.sleep(for: .milliseconds(700))
                }
            }
            FileManager.default.createFile(atPath: soakDirectory + "/soak-done", contents: Data())
        }
        let report = results.map(\.description).joined(separator: "\n")
        print("TARGET-SWITCH-COST BEGIN\n\(report)\nTARGET-SWITCH-COST END")
        try report.write(to: FileManager.default.temporaryDirectory.appendingPathComponent("target-switch-cost.txt"),
                         atomically: true, encoding: .utf8)
        if ProcessInfo.processInfo.environment["RINA_SWITCH_SOAK"] == nil {
            XCTAssertEqual(rig.boards.selection.target, .single)
            assertBudgets(results)
        }
        #endif
    }

    /// Upper bounds per kind of switch, from measured runs. Lower one when a
    /// change makes the switch cheaper; never raise one to make a test pass.
    struct Budget {
        /// Page bodies evaluated.
        let bodies: Int
        /// List cells asked to size themselves.
        let sizings: Int
    }

    static let budgets: [String: Budget] = [
        // Counted views only, on a fresh install of the host app (pages the
        // host app's own saved settings switch on change these counts).
        // dfcecec: first visit 24-26 bodies / 9 sizings; board->board 17-20 / 0;
        // board->group 7-10 / 22-23; group->board 23-24 / 44-50.
        // Pages reading the board through the session store: 18-30 / 0-9; 14-15 / 0;
        // 7-9 / 22-25; 16-21 / 31-50. About 10% headroom for replies that land
        // in a different run-loop turn; the first visit's 55-page library read
        // spreads over a varying number of turns.
        "first A->B": Budget(bodies: 33, sizings: 10),
        "board->board": Budget(bodies: 16, sizings: 0),
        "board->group": Budget(bodies: 11, sizings: 25),
        "group->board": Budget(bodies: 23, sizings: 55),
    ]

    static func kind(of label: String) -> String? {
        guard label.hasPrefix("r") else { return nil }
        if label == "r0 A->B" { return "first A->B" }
        if label.hasSuffix("->group") { return "board->group" }
        if label.contains("group->") { return "group->board" }
        return "board->board"
    }

    private func assertBudgets(_ results: [SwitchCost]) {
        for cost in results {
            guard let kind = Self.kind(of: cost.label), let budget = Self.budgets[kind] else { continue }
            // Viewing another board or a group sends nothing to any board.
            XCTAssertEqual(cost.boardWrites, 0, "\(cost.label): a switch sent a write to a board")
            // The saved boards and groups did not change, so nothing re-saves them.
            for key in ["com.rinachan.board.knownBoards", "com.rinachan.board.groups"] {
                XCTAssertEqual(cost.savedKeys[key] ?? 0, 0, "\(cost.label): \(key) saved during a switch")
            }
            XCTAssertLessThanOrEqual(cost.bodies, budget.bodies, "\(cost.label): page bodies")
            XCTAssertLessThanOrEqual(cost.sizings, budget.sizings, "\(cost.label): cell self-sizings")
            if kind == "board->board" || kind == "first A->B" {
                // Both boards show the same rows.
                XCTAssertEqual(cost.insertsOrDeletes, 0, "\(cost.label): rows \(cost.listEvents)")
            }
            if kind == "board->board" {
                // The root reads the board only in tasks and actions. (On the
                // first visit B's library also loads, which the root reads.)
                let root = cost.top.filter { $0.name == "RootTabView" }.reduce(0) { $0 + $1.count }
                XCTAssertEqual(root, 0, "\(cost.label): RootTabView re-ran")
            }
        }
    }

    #if DEBUG
    private func measure(_ label: String, rig: PageRig, _ action: () -> Void) async -> SwitchCost {
        let readsBefore = readCounts(rig)
        let writesBefore = boardWriteCount(rig)
        let defaults = rig.defaults as? CountingUserDefaults
        let savesBefore = defaults?.writes.count ?? 0
        ListActivity.reset()
        ViewBodyCounter.reset()
        ViewBodyCounter.isEnabled = true
        let monitor = MainRunLoopBusyMonitor()
        let timeline = Timeline(rig: rig)
        monitor.onTurn = { stretch in timeline.turn(stretch) }
        monitor.start()
        let start = ContinuousClock.now
        action()
        let selectMs = Self.ms(ContinuousClock.now - start)
        try? await Task.sleep(for: .milliseconds(1500))
        monitor.stop()
        ViewBodyCounter.isEnabled = false
        print("TIMELINE \(label)\n" + timeline.lines.joined(separator: "\n"))
        let after = readCounts(rig)
        var reads: [String: Int] = [:]
        for (key, value) in after where value != readsBefore[key] { reads[key] = value - (readsBefore[key] ?? 0) }
        var savedKeys: [String: Int] = [:]
        var savedOnMain: [String: Int] = [:]
        for write in (defaults?.writes ?? []).dropFirst(savesBefore) {
            savedKeys[write.key, default: 0] += 1
            if write.onMain { savedOnMain[write.key, default: 0] += 1 }
        }
        var cost = SwitchCost(label: label, selectMs: selectMs, firstTurnMs: monitor.firstMs ?? 0, busyMs: monitor.busyMs, longestMs: monitor.longestMs,
                          hitches: monitor.hitches, bodies: ViewBodyCounter.total,
                          top: ViewBodyCounter.snapshot, reads: reads,
                          newCells: timeline.newCells, heightChanges: timeline.heightChanges,
                          dequeues: ListActivity.dequeues, sizings: ListActivity.sizings,
                          batches: ListActivity.batches, listEvents: ListActivity.events)
        cost.boardWrites = boardWriteCount(rig) - writesBefore
        cost.savedKeys = savedKeys
        cost.savedOnMain = savedOnMain
        return cost
    }
    #endif

    /// Requests that change something on a board, on both fake boards.
    private func boardWriteCount(_ rig: PageRig) -> Int {
        let writing: [RinaLinkMessageType] = [.cmd, .setFrame, .blobBegin, .blobChunk, .blobEnd, .blobAbort]
        return ["AAAA", "BBBB"].reduce(0) { total, id in
            let counts = rig.boards.transport(id).requestTypeCounts
            return total + writing.reduce(0) { $0 + (counts[$1.rawValue] ?? 0) }
        }
    }

    private func readCounts(_ rig: PageRig) -> [String: Int] {
        var counts: [String: Int] = [:]
        for id in ["AAAA", "BBBB"] {
            let wire = rig.boards.transport(id)
            for name in wire.receivedCmdNames { counts["\(id).\(name)", default: 0] += 1 }
            for (type, count) in wire.requestTypeCounts where type != RinaLinkMessageType.cmd.rawValue {
                counts["\(id).\(RinaLinkMessageType(rawValue: type).map { "\($0)" } ?? "\(type)")"] = count
            }
            counts["\(id).getFacesPages"] = wire.facesPageCount
            counts["\(id).frames"] = wire.receivedFrameBytes.count
        }
        return counts
    }

    static func ms(_ duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return Double(seconds) * 1000 + Double(attoseconds) / 1e15
    }

    /// The app's default library, repeated to `count` faces under fresh ids.
    static func facesDocument(count: Int) throws -> Data {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "default_faces", withExtension: "json"))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let base = try XCTUnwrap(object["faces"] as? [[String: Any]])
        var faces = base
        var index = 0
        while faces.count < count {
            var face = base[index % base.count]
            face["id"] = "\(face["id"] as? String ?? "face")_copy\(index)"
            face["order"] = faces.count + 1
            face["is_startup_default"] = false
            face["locked"] = false
            face["deletable"] = true
            face["type"] = "user"
            faces.append(face)
            index += 1
        }
        object["faces"] = faces
        return try JSONSerialization.data(withJSONObject: object)
    }
}

/// How long the main run loop is awake, from each wake to the next sleep
/// (after Core Animation's commit, which runs just before it sleeps).
@MainActor
final class MainRunLoopBusyMonitor {
    private var observer: CFRunLoopObserver?
    private var wokeAt: CFAbsoluteTime?
    private(set) var busyMs: Double = 0
    private(set) var longestMs: Double = 0
    private(set) var hitches = 0
    /// The turn the switch itself ran in: the select, the SwiftUI update it
    /// causes and the commit, up to the first sleep.
    private(set) var firstMs: Double?
    var onTurn: ((Double) -> Void)?

    func start() {
        wokeAt = CFAbsoluteTimeGetCurrent()
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, CFIndex.max) { [weak self] _, activity in
            MainActor.assumeIsolated { self?.note(activity) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    func stop() {
        note(.beforeWaiting)
        if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        observer = nil
    }

    private func note(_ activity: CFRunLoopActivity) {
        let now = CFAbsoluteTimeGetCurrent()
        if activity == .afterWaiting {
            wokeAt = now
        } else if let woke = wokeAt {
            let stretch = (now - woke) * 1000
            busyMs += stretch
            longestMs = max(longestMs, stretch)
            if stretch > 16.7 { hitches += 1 }
            if firstMs == nil { firstMs = stretch }
            wokeAt = nil
            onTurn?(stretch)
        }
    }
}


/// Which state changed in each run-loop turn after a switch, and how many
/// page bodies that turn evaluated: ties each re-render pass to its cause.
@MainActor
final class Timeline {
    private let rig: PageRig
    private let start = ContinuousClock.now
    private var last: [String: String] = [:]
    private var lastBodies = 0
    private var lastControl = 0
    private var lastPerView: [String: Int] = [:]
    private(set) var lines: [String] = []

    /// Every list cell seen on screen during the measurement, so a cell
    /// that shows up later is one the switch made (created or dequeued).
    private var seenCells: Set<ObjectIdentifier> = []
    private var lastHeights: [CGFloat] = []
    private(set) var newCells = 0
    private(set) var heightChanges = 0

    init(rig: PageRig) {
        self.rig = rig
        last = fingerprint()
        let (cells, heights) = lists()
        seenCells = Set(cells.map { ObjectIdentifier($0.cell) })
        lastHeights = heights
    }

    /// The visible cells of every collection view in the rig's window (each
    /// SwiftUI `List`), with where they sit, and each list's content height.
    private func lists() -> (cells: [(cell: UICollectionViewCell, path: IndexPath)], heights: [CGFloat]) {
        var cells: [(UICollectionViewCell, IndexPath)] = []
        var heights: [CGFloat] = []
        func walk(_ view: UIView) {
            if let list = view as? UICollectionView, !list.isHidden, list.window != nil {
                heights.append(list.contentSize.height)
                for cell in list.visibleCells {
                    if let path = list.indexPath(for: cell) { cells.append((cell, path)) }
                }
            }
            view.subviews.forEach(walk)
        }
        if let root = rig.hostController?.view { walk(root) }
        return (cells, heights)
    }

    private func fingerprint() -> [String: String] {
        let connection = rig.boards.sessions.active.connection
        return [
            "active": "\(connection.boardIdentity ?? "-")",
            "target": "\(rig.boards.selection.target)",
            "selection": "\(rig.boards.selection.selection)",
            "scope": "\(rig.scope.boards.map { "\($0.id):\($0.mode)" })",
            "faces": "\(rig.faceLibrary.faceDocument.faces.count)/\(rig.faceLibrary.isLoading)",
            "status": "\(String(describing: connection.status).hashValue)",
            "preview": "\(String(describing: connection.preview).hashValue)",
            "frame": "\(connection.currentFrame.data.hashValue)",
            "cc": "\(rig.controlCenter.brightnessDraft) \(rig.controlCenter.colorHexDraft) \(String(describing: rig.controlCenter.modeOverride)) \(rig.controlCenter.autoIntervalDraft) \(String(describing: rig.controlCenter.connectionGreeting))",
            "draft": "\(rig.editor.draftFrame.data.hashValue) live=\(rig.editor.livePreview)",
            "tab": "\(rig.router.selectedTab)",
            "switching": "\(rig.targetSwitcher.isSwitching)",
            "readAt": "\(String(describing: connection.currentFrameReadAt))",
            "output": "\(String(describing: connection.output.source))",
            "link": "\(connection.connectionState) \(connection.connectionGeneration)",
            "editor": "sending=\(rig.editor.isSending) msg=\(String(describing: rig.editor.sendConfirmationMessage))",
            "reading": "\(rig.scope.isReading(for: .control))",
            "scopeNames": "\(rig.scope.boards.map(\.name))",
            "boot": "\(rig.bootLoader.isVisible) \(rig.bootLoader.isCardRevealed(index: 2))",
        ]
    }

    func turn(_ stretch: Double) {
        #if DEBUG
        let bodies = ViewBodyCounter.total
        let control = ViewBodyCounter.count("ControlView")
        let now = fingerprint()
        let changed = now.keys.filter { now[$0] != last[$0] }.sorted()
        var perView: [String: Int] = [:]
        for entry in ViewBodyCounter.snapshot { perView[String(entry.name.prefix { $0 != "<" }), default: 0] += entry.count }
        let (cells, heights) = lists()
        let fresh = cells.filter { !seenCells.contains(ObjectIdentifier($0.cell)) }
        fresh.forEach { seenCells.insert(ObjectIdentifier($0.cell)) }
        newCells += fresh.count
        let heightsChanged = heights != lastHeights
        if heightsChanged { heightChanges += 1 }
        let heightText = heightsChanged
            ? " heights \(lastHeights.map { Int($0) })->\(heights.map { Int($0) })" : ""
        lastHeights = heights
        let cellText = fresh.isEmpty ? "" : " newCells \(fresh.map { "\($0.path.section).\($0.path.item)" })"
        if bodies != lastBodies || !changed.isEmpty || stretch > 8 || !fresh.isEmpty || heightsChanged {
            let at = TargetSwitchCostTests.ms(ContinuousClock.now - start)
            let delta = perView.compactMap { name, count -> (String, Int)? in
                let d = count - (lastPerView[name] ?? 0); return d > 0 ? (name, d) : nil
            }.sorted { $0.1 > $1.1 }.prefix(45).map { "\($0.0)=\($0.1)" }.joined(separator: " ")
            lines.append(String(format: "  +%6.0f ms turn %5.1f ms bodies +%d ControlView +%d changed: %@%@%@\n      %@",
                                at, stretch, bodies - lastBodies, control - lastControl,
                                changed.joined(separator: ","), cellText, heightText, delta))
        }
        lastPerView = perView
        last = now
        lastBodies = bodies
        lastControl = control
        #endif
    }
}

/// Counts what the page lists do to their cells: cells dequeued (a row
/// drawn into a fresh or reused cell), self-sizing passes, batch updates and
/// the rows/sections each update inserts, deletes, reloads or reconfigures.
/// Test-only method swaps on UIKit, installed once.
@MainActor
enum ListActivity {
    static var dequeues = 0
    static var sizings = 0
    static var batches = 0
    static var events: [String] = []
    private static var installed: Set<String> = []

    static func reset() { dequeues = 0; sizings = 0; batches = 0; events = [] }

    static func install(cellClass: AnyClass?) {
        guard !installed.contains("list") else { return installSizing(cellClass) }
        installed.insert("list")
        let list: AnyClass = UICollectionView.self
        swapObject2(list, #selector(UICollectionView.dequeueReusableCell(withReuseIdentifier:for:))) { dequeues += 1 }
        swapBatch(list)
        for (name, selector) in [("insertItems", #selector(UICollectionView.insertItems(at:))),
                                 ("deleteItems", #selector(UICollectionView.deleteItems(at:))),
                                 ("reloadItems", #selector(UICollectionView.reloadItems(at:))),
                                 ("reconfigureItems", #selector(UICollectionView.reconfigureItems(at:)))] {
            swapPaths(list, selector, name: name)
        }
        for (name, selector) in [("insertSections", #selector(UICollectionView.insertSections(_:))),
                                 ("deleteSections", #selector(UICollectionView.deleteSections(_:))),
                                 ("reloadSections", #selector(UICollectionView.reloadSections(_:)))] {
            swapSections(list, selector, name: name)
        }
        installSizing(cellClass)
    }

    private static func installSizing(_ cellClass: AnyClass?) {
        guard let cellClass, !installed.contains(NSStringFromClass(cellClass)) else { return }
        installed.insert(NSStringFromClass(cellClass))
        swapObject1(cellClass, #selector(UICollectionViewCell.preferredLayoutAttributesFitting(_:))) { sizings += 1 }
    }

    private static func swapObject2(_ cls: AnyClass, _ sel: Selector, _ count: @escaping () -> Void) {
        guard let method = class_getInstanceMethod(cls, sel) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject, AnyObject) -> AnyObject
        let original = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        let block: @convention(block) (AnyObject, AnyObject, AnyObject) -> AnyObject = { me, a, b in
            MainActor.assumeIsolated { count() }
            return original(me, sel, a, b)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    private static func swapObject1(_ cls: AnyClass, _ sel: Selector, _ count: @escaping () -> Void) {
        guard let method = class_getInstanceMethod(cls, sel) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject) -> AnyObject
        let original = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        let block: @convention(block) (AnyObject, AnyObject) -> AnyObject = { me, a in
            MainActor.assumeIsolated { count() }
            return original(me, sel, a)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    private static func swapBatch(_ cls: AnyClass) {
        let sel = #selector(UICollectionView.performBatchUpdates(_:completion:))
        guard let method = class_getInstanceMethod(cls, sel) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        let block: @convention(block) (AnyObject, AnyObject?, AnyObject?) -> Void = { me, a, b in
            MainActor.assumeIsolated { batches += 1 }
            original(me, sel, a, b)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    private static func swapPaths(_ cls: AnyClass, _ sel: Selector, name: String) {
        guard let method = class_getInstanceMethod(cls, sel) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, NSArray) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        let block: @convention(block) (AnyObject, NSArray) -> Void = { me, paths in
            let text = (paths as? [IndexPath] ?? []).map { "\($0.section).\($0.item)" }.joined(separator: ",")
            MainActor.assumeIsolated { events.append("\(name)[\(text)]") }
            original(me, sel, paths)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    private static func swapSections(_ cls: AnyClass, _ sel: Selector, name: String) {
        guard let method = class_getInstanceMethod(cls, sel) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, NSIndexSet) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        let block: @convention(block) (AnyObject, NSIndexSet) -> Void = { me, sections in
            let text = (sections as IndexSet).map(String.init).joined(separator: ",")
            MainActor.assumeIsolated { events.append("\(name)[\(text)]") }
            original(me, sel, sections)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }
}
