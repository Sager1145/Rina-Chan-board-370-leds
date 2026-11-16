import XCTest
#if os(macOS)
import AppKit
import ApplicationServices
#endif

/// Opt in with TEST_RUNNER_RINA_GROUP_DRAG_HARDWARE=1 when invoking xcodebuild.
/// The operator must leave the existing "Rina Drag Test" two-board group selected
/// on the Text page, with the text stopped (while it scrolls the order is
/// locked by design and every drop springs back). This test activates the running app; it never launches with
/// fixture arguments, changes defaults, creates groups, or handles system alerts.
@MainActor
final class GroupDragHardwareUITests: XCTestCase {
    // The preview tiles of the two boards, by board uuid (the accessibility
    // identifier `group.preview.member.<uuid>`), never by name.
    private let leftName = "group.preview.member.5C56F1C7-F2FA-52E4-B174-EEAE7FAF4069"
    private let rightName = "group.preview.member.BD22B5CE-6CCD-5BE6-9A7F-9AFEFD322F78"
    private var app: XCUIApplication!

    /// B7 on the Mac: a plain click-and-drag (no hold) lifts the board, the
    /// neighbour slides while the mouse is down, the drop commits, and
    /// Escape mid-drag settles the board back.
    func testClickDragSlidesNeighbourAndRestoresOrder() throws {
        try prepare()
        #if os(macOS)
        guard AXIsProcessTrusted() else {
            throw XCTSkip("Native AX observer lacks Accessibility permission; grant it manually before rerunning. No permission dialog is automated.")
        }
        let running = try XCTUnwrap(NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.rinachan.board.mac").first)
        let initialLeft = try cell(named: leftName)
        let initialRight = try cell(named: rightName)
        XCTAssertLessThan(initialLeft.frame.midX, initialRight.frame.midX,
                          "Prepare the existing test group in B then A order before running.")
        attachScreen("before-forward-drag")

        try dragAndObserve(sourceName: leftName, targetName: rightName, pid: running.processIdentifier,
                           attachmentName: "forward")
        waitForOrder(left: rightName, right: leftName)
        attachScreen("after-forward-drop")

        try dragAndObserve(sourceName: leftName, targetName: rightName, pid: running.processIdentifier,
                           attachmentName: "reverse")
        waitForOrder(left: leftName, right: rightName)
        attachScreen("after-reverse-drop-original-order-restored")

        // Clicking and releasing at the same point is the valid no-move path.
        let point = try cell(named: leftName).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        point.click(forDuration: 0.05, thenDragTo: point, withVelocity: .slow, thenHoldForDuration: 0.3)
        waitForOrder(left: leftName, right: rightName)
        attachScreen("click-no-move-order-unchanged")

        // A short click-drag lifts the board at once but does not cross the
        // midpoint: it settles back in its own slot.
        let shortStart = try cell(named: leftName).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        let shortEnd = shortStart.withOffset(CGVector(dx: 35, dy: 0))
        shortStart.click(forDuration: 0.01, thenDragTo: shortEnd, withVelocity: .fast, thenHoldForDuration: 0)
        waitForOrder(left: leftName, right: rightName)
        attachScreen("short-click-drag-order-unchanged")

        // Escape while the mouse is still down over the neighbour's slot:
        // the board settles back and the drop commits nothing.
        try dragAndObserve(sourceName: leftName, targetName: rightName, pid: running.processIdentifier,
                           attachmentName: "escape", escapeAfter: 2.0)
        waitForOrder(left: leftName, right: rightName)
        attachScreen("escape-mid-drag-order-unchanged")
        #else
        throw XCTSkip("This focused physical-board observer requires the native macOS runner.")
        #endif
    }

    private func prepare() throws {
        continueAfterFailure = false
        guard ProcessInfo.processInfo.environment["RINA_GROUP_DRAG_HARDWARE"] == "1" else {
            throw XCTSkip("Opt-in physical-board test: set TEST_RUNNER_RINA_GROUP_DRAG_HARDWARE=1.")
        }
        app = XCUIApplication(bundleIdentifier: "com.rinachan.board.mac")
        guard app.state != .notRunning else {
            throw XCTSkip("Prepare the running real app and select Rina Drag Test before running; the test does not reset or launch it.")
        }
        app.activate()
        let textTab = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ OR label == %@", "Text", "文字滚动")).firstMatch
        if textTab.exists && textTab.isHittable {
            #if os(macOS)
            textTab.click()
            #else
            textTab.tap()
            #endif
        }
        // The operator's explicit precondition is necessary because the target
        // menu lives on another page. Do not silently select a different group.
        guard ProcessInfo.processInfo.environment["RINA_GROUP_DRAG_GROUP_SELECTED"] == "Rina Drag Test" else {
            throw XCTSkip("Confirm the existing Rina Drag Test target, then set TEST_RUNNER_RINA_GROUP_DRAG_GROUP_SELECTED='Rina Drag Test'.")
        }
        _ = try cell(named: leftName)
        _ = try cell(named: rightName)
        XCTAssertEqual(previewCells.count, 2, "Expected exactly the two physical board previews, not an editor list.")
    }

    private var previewCells: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "group.preview.member."))
    }

    private func cell(named name: String) throws -> XCUIElement {
        let element = previewCells.matching(identifier: name).firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 10), "Physical preview missing: \(name)")
        XCTAssertTrue(element.isHittable, "Physical preview is not hittable: \(name)")
        return element
    }

    private func waitForOrder(left: String, right: String) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
            let a = previewCells.matching(identifier: left).firstMatch
            let b = previewCells.matching(identifier: right).firstMatch
            return a.exists && b.exists && a.isEnabled && b.isEnabled && a.frame.midX < b.frame.midX
                && (a.label.hasPrefix("Board 1,") || a.label.hasPrefix("板 1，"))
                && (b.label.hasPrefix("Board 2,") || b.label.hasPrefix("板 2，"))
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 15), .completed,
                       "Committed preview order did not become \(left), \(right).")
    }


    private func attachScreen(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    #if os(macOS)
    private func dragAndObserve(sourceName: String, targetName: String, pid: pid_t,
                                attachmentName: String, escapeAfter: TimeInterval? = nil) throws {
        let source = try cell(named: sourceName)
        let target = try cell(named: targetName)
        let targetInitialX = target.frame.midX
        // Freeze coordinates against the app window. Element-relative target
        // coordinates would move when the neighbour slides under this gesture.
        let window = app.windows.firstMatch
        let origin = window.coordinate(withNormalizedOffset: .zero)
        let from = origin.withOffset(CGVector(dx: source.frame.midX - window.frame.minX,
                                              dy: source.frame.minY + source.frame.height * 0.35 - window.frame.minY))
        let to = origin.withOffset(CGVector(dx: target.frame.midX - window.frame.minX,
                                            dy: target.frame.minY + target.frame.height * 0.35 - window.frame.minY))
        let observer = DragAXObserver(pid: pid, boardName: targetName, escapeAfter: escapeAfter)
        observer.start()
        defer { observer.stop() }
        // No hold: a mouse drags a board at once.
        from.click(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 2)
        observer.stop()
        let samples = observer.samples
        let evidence = samples.map { sample in
            let label = sample.description.replacingOccurrences(of: "\"", with: "\"\"")
            return "\(sample.time),\(sample.mouseDown),\(sample.midX),\"\(label)\""
        }.joined(separator: "\n")
        let attachment = XCTAttachment(string: "time,mouseDown,targetMidX,description\n" + evidence)
        attachment.name = "\(attachmentName)-neighbour-during-native-gesture.csv"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertTrue(samples.contains { $0.mouseDown && abs($0.midX - targetInitialX) > 20 },
                      "No neighbour displacement observed while the mouse remained pressed. Final order alone cannot prove live movement.")
        if escapeAfter != nil {
            XCTAssertTrue(observer.sentEscape, "Escape was not posted while the mouse was down")
            XCTAssertTrue(samples.contains { $0.mouseDown && $0.escaped && abs($0.midX - targetInitialX) < 4 },
                          "After Escape the neighbour must slide back while the mouse is still down.")
        }

    }
    #endif
}

#if os(macOS)
/// Reads only this application's native AX tree. The only input it sends is
/// the optional Escape key, to this application; it never automates system
/// dialogs.
private final class DragAXObserver: @unchecked Sendable {
    struct Sample {
        let time: TimeInterval
        let mouseDown: Bool
        /// Escape had been posted when this sample was taken.
        let escaped: Bool
        let midX: CGFloat
        let description: String
    }
    private let pid: pid_t
    /// The accessibility identifier of the board tile to follow.
    private let boardName: String
    /// Seconds after the mouse goes down to post Escape to the app, if any.
    private let escapeAfter: TimeInterval?
    private let lock = NSLock()
    private var stopped = false
    private var escaped = false
    private var recorded: [Sample] = []
    private let queue = DispatchQueue(label: "rina.drag.ax-observer")

    init(pid: pid_t, boardName: String, escapeAfter: TimeInterval? = nil) {
        self.pid = pid
        self.boardName = boardName
        self.escapeAfter = escapeAfter
    }
    var samples: [Sample] { lock.lock(); defer { lock.unlock() }; return recorded }
    var sentEscape: Bool { lock.lock(); defer { lock.unlock() }; return escaped }

    func start() {
        queue.async { [self] in
            let application = AXUIElementCreateApplication(pid)
            var downSince: TimeInterval?
            while !isStopped {
                let now = ProcessInfo.processInfo.systemUptime
                let down = CGEventSource.buttonState(.combinedSessionState, button: .left)
                if down, downSince == nil { downSince = now }
                if let escapeAfter, let downSince, down, !sentEscape, now - downSince >= escapeAfter {
                    // kVK_Escape, sent to this app only.
                    for keyDown in [true, false] {
                        CGEvent(keyboardEventSource: nil, virtualKey: 0x35, keyDown: keyDown)?.postToPid(pid)
                    }
                    lock.lock(); escaped = true; lock.unlock()
                }
                if let (label, midX) = findBoard(in: application, depth: 0) {
                    let sample = Sample(time: now, mouseDown: down, escaped: sentEscape,
                                        midX: midX, description: label)
                    lock.lock(); recorded.append(sample); lock.unlock()
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
    }

    func stop() { lock.lock(); stopped = true; lock.unlock(); queue.sync {} }
    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    private func attribute(_ key: CFString, from element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key, &value) == .success else { return nil }
        return value
    }

    private func findBoard(in element: AXUIElement, depth: Int) -> (String, CGFloat)? {
        guard depth < 20 else { return nil }
        let label = attribute(kAXDescriptionAttribute as CFString, from: element) as? String ?? ""
        let identifier = attribute(kAXIdentifierAttribute as CFString, from: element) as? String
        if identifier == boardName,
           let position = attribute(kAXPositionAttribute as CFString, from: element),
           let size = attribute(kAXSizeAttribute as CFString, from: element),
           CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() {
            var point = CGPoint.zero
            var dimensions = CGSize.zero
            if AXValueGetValue(position as! AXValue, .cgPoint, &point),
               AXValueGetValue(size as! AXValue, .cgSize, &dimensions) {
                return (label, point.x + dimensions.width / 2)
            }
        }
        let children = attribute(kAXChildrenAttribute as CFString, from: element) as? [AXUIElement] ?? []
        for child in children {
            if let found = findBoard(in: child, depth: depth + 1) { return found }
        }
        return nil
    }
}
#endif
