import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// When a press on a board in the group preview becomes a reorder drag
/// (B7): a mouse or trackpad drags at once, like moving a Mac window; a
/// finger or Pencil long-presses first, like an icon on the Home Screen, so
/// a quick swipe still scrolls the row.
struct BoardReorderPress: Equatable {
    enum Policy: Equatable {
        /// Mouse or trackpad: a plain click-and-drag, after a small move.
        case pointer
        /// A finger or Pencil: a long press first. Moving away before it
        /// completes leaves the swipe to the scroll view.
        case touch
    }

    enum Decision: Equatable { case wait, begin, fail }

    static let pointerSlop: CGFloat = 4
    static let touchHold: TimeInterval = 0.25
    static let touchSlop: CGFloat = 10

    let policy: Policy
    let start: CGPoint
    let startTime: TimeInterval

    func decide(at point: CGPoint, time: TimeInterval) -> Decision {
        let distance = hypot(point.x - start.x, point.y - start.y)
        switch policy {
        case .pointer:
            return distance >= Self.pointerSlop ? .begin : .wait
        case .touch:
            if distance >= Self.touchSlop { return .fail }
            return time - startTime >= Self.touchHold ? .begin : .wait
        }
    }

    /// Every press on the Mac is the mouse or trackpad. On iPhone and iPad
    /// only a pointer press is.
    static func policy(for type: UITouch.TouchType) -> Policy {
        #if targetEnvironment(macCatalyst)
        return .pointer
        #else
        return type == .indirectPointer ? .pointer : .touch
        #endif
    }
}

/// One recognizer for the hold (touch) or the small move (pointer) and the
/// drag after it. A scroll view's pan waits for it to fail while it tracks a
/// press, so a swipe that moves away early still scrolls; scroll wheels and
/// two-finger trackpad scrolls are not presses and never wait.
final class BoardReorderGestureRecognizer: UIGestureRecognizer {
    private var press: BoardReorderPress?
    private weak var trackedTouch: UITouch?
    /// Window coordinates of the press and of the pointer now.
    private(set) var startLocation: CGPoint = .zero
    private(set) var currentLocation: CGPoint = .zero

    var isActive: Bool { state == .began || state == .changed }

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    /// Escape: the drag ends as cancelled and the board settles back.
    func cancel() {
        if isActive { state = .cancelled }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches {
            guard trackedTouch == nil else {
                // A second finger: before the lift it is not a drag; after
                // the lift it is ignored.
                if state == .possible { state = .failed } else { ignore(touch, for: event) }
                continue
            }
            trackedTouch = touch
            let location = touch.location(in: nil)
            startLocation = location
            currentLocation = location
            let press = BoardReorderPress(policy: BoardReorderPress.policy(for: touch.type),
                                          start: location, startTime: touch.timestamp)
            self.press = press
            if press.policy == .touch {
                perform(#selector(holdElapsed), with: nil, afterDelay: BoardReorderPress.touchHold)
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        currentLocation = touch.location(in: nil)
        if state == .possible {
            evaluate(time: touch.timestamp)
        } else if isActive {
            state = .changed
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        currentLocation = touch.location(in: nil)
        state = isActive ? .ended : .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        state = isActive ? .cancelled : .failed
    }

    override func reset() {
        super.reset()
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(holdElapsed), object: nil)
        trackedTouch = nil
        press = nil
    }

    override func shouldBeRequiredToFail(by otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard trackedTouch != nil, let scroll = otherGestureRecognizer.view as? UIScrollView else { return false }
        return otherGestureRecognizer === scroll.panGestureRecognizer
    }

    @objc private func holdElapsed() {
        guard state == .possible else { return }
        evaluate(time: ProcessInfo.processInfo.systemUptime)
    }

    private func evaluate(time: TimeInterval) {
        guard let press else { return }
        switch press.decide(at: currentLocation, time: time) {
        case .wait: return
        case .begin: state = .began
        case .fail: state = .failed
        }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(holdElapsed), object: nil)
    }
}

/// One step of a board's drag, in the board's own points.
enum BoardReorderPhase: Equatable {
    case began
    case changed(CGSize)
    case ended(CGSize)
    case cancelled
}

/// Lays `BoardReorderGestureRecognizer` over one board of the preview, on
/// iPhone, iPad and Mac alike.
struct BoardReorderHandle: UIViewRepresentable {
    var isEnabled: Bool
    /// False refuses a `.began`: another board is already lifted (by
    /// another finger). The other phases' answer is not used.
    var onPhase: @MainActor (BoardReorderPhase) -> Bool

    func makeUIView(context: Context) -> BoardReorderHandleView { BoardReorderHandleView() }

    func updateUIView(_ view: BoardReorderHandleView, context: Context) {
        view.onPhase = onPhase
        view.reorderRecognizer.isEnabled = isEnabled
    }

    /// Play and Stop rebuild the row: a drag under way when its board goes
    /// away ends as cancelled instead of staying lifted.
    static func dismantleUIView(_ view: BoardReorderHandleView, coordinator: ()) {
        view.dismantle()
    }
}

final class BoardReorderHandleView: UIView {
    let reorderRecognizer = BoardReorderGestureRecognizer(target: nil, action: nil)
    var onPhase: (@MainActor (BoardReorderPhase) -> Bool)?
    private var isDragging = false
    private static weak var reportedFirstResponder: UIResponder?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        reorderRecognizer.addTarget(self, action: #selector(handle(_:)))
        addGestureRecognizer(reorderRecognizer)
        // The board is one VoiceOver element with its own move actions.
        isAccessibilityElement = false
        accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Takes the keyboard during a drag so Escape cancels it.
    override var canBecomeFirstResponder: Bool { true }

    /// One step of the drag, from the recognizer (or a test standing in for
    /// it). Returns false for a lift the preview refused and for every step
    /// after it, so a second finger on this board never moves the lifted one.
    @discardableResult
    func deliver(_ phase: BoardReorderPhase) -> Bool {
        switch phase {
        case .began:
            isDragging = onPhase?(phase) == true
            return isDragging
        case .changed:
            guard isDragging else { return false }
        case .ended, .cancelled:
            guard isDragging else { return false }
            isDragging = false
        }
        _ = onPhase?(phase)
        return true
    }

    /// SwiftUI dismantles the view during its own update, where the
    /// preview's state must not change: the cancel follows right after.
    func dismantle() {
        giveUpKeyFocus()
        let onPhase = onPhase
        self.onPhase = nil
        guard isDragging else { return }
        isDragging = false
        Task { @MainActor in _ = onPhase?(.cancelled) }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if reorderRecognizer.isActive, presses.contains(where: { $0.key?.keyCode == .keyboardEscape }) {
            reorderRecognizer.cancel()
            return
        }
        super.pressesBegan(presses, with: event)
    }

    @objc private func handle(_ recognizer: BoardReorderGestureRecognizer) {
        // Both points are kept in window space so the board moving cannot
        // feed back into tracking; converting them through this view gives
        // their difference along its axes and cancels its own offset.
        let start = convert(recognizer.startLocation, from: nil)
        let current = convert(recognizer.currentLocation, from: nil)
        let translation = CGSize(width: current.x - start.x, height: current.y - start.y)
        switch recognizer.state {
        case .began:
            // Refused: give the press up at once rather than track a drag
            // that moves nothing.
            if deliver(.began) { takeKeyFocus() } else { recognizer.cancel() }
        case .changed:
            deliver(.changed(translation))
        case .ended:
            deliver(.ended(translation))
            giveUpKeyFocus()
        case .cancelled, .failed:
            deliver(.cancelled)
            giveUpKeyFocus()
        default:
            break
        }
    }

    /// Never takes the keyboard from a text field being edited.
    private func takeKeyFocus() {
        Self.reportedFirstResponder = nil
        UIApplication.shared.sendAction(#selector(UIResponder.rinaReportFirstResponder(_:)), to: nil, from: nil, for: nil)
        guard !(Self.reportedFirstResponder is UITextInput) else { return }
        becomeFirstResponder()
    }

    private func giveUpKeyFocus() {
        if isFirstResponder { resignFirstResponder() }
    }

    fileprivate static func report(_ responder: UIResponder) { reportedFirstResponder = responder }
}

private extension UIResponder {
    @objc func rinaReportFirstResponder(_ sender: Any?) {
        BoardReorderHandleView.report(self)
    }
}
