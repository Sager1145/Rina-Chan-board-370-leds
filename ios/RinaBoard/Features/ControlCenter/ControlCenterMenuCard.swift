import SwiftUI
import UIKit
import RinaCore

enum ControlCenterCardStop: String, CaseIterable {
    case collapsed, half, full

    var title: LocalizedStringKey {
        switch self {
        case .collapsed: "已收起"
        case .half: "半屏"
        case .full: "全屏"
        }
    }

    /// The grabber strip above the row of buttons.
    static let grabberHeight: CGFloat = 20
    /// The grabber, the row of buttons, and the gap under the row: all the
    /// collapsed sheet shows above the tab bar.
    static let collapsedHeight: CGFloat = grabberHeight + AppLayout.minimumTapTarget + 8

    init(_ stop: SheetStop) {
        switch stop {
        case .collapsed: self = .collapsed
        case .half: self = .half
        case .full: self = .full
        }
    }

    var sheetStop: SheetStop {
        switch self {
        case .collapsed: .collapsed
        case .half: .half
        case .full: .full
        }
    }

    /// How the sheet moves to a stop when nothing is dragging it: a spring
    /// with no bounce, as a system sheet settles, or a short fade-like ease
    /// under Reduce Motion.
    static func settleAnimation(reduceMotion: Bool, initialVelocity: Double = 0) -> Animation {
        reduceMotion ? .easeOut(duration: 0.15)
            : .interpolatingSpring(duration: 0.42, bounce: 0, initialVelocity: initialVelocity)
    }

    /// The stops for a page `availableHeight` tall above the tab bar.
    static func detents(availableHeight: CGFloat) -> SheetDetents {
        SheetDetents(collapsedHeight: Double(collapsedHeight),
                     availableHeight: availableHeight.isFinite ? Double(availableHeight) : Double(collapsedHeight))
    }

    func height(in availableHeight: CGFloat) -> CGFloat {
        guard availableHeight.isFinite else { return self == .collapsed ? Self.collapsedHeight : availableHeight }
        return CGFloat(Self.detents(availableHeight: availableHeight).height(at: sheetStop))
    }
}

/// The phone's control centre: one rounded sheet that wraps the bottom of
/// the tab, tab bar included, and pulls up over the page.
///
/// Applied inside each TabView destination, so the sheet is drawn under the
/// native tab bar (which stays the system's own and stays usable at every
/// stop) and above the page. All destinations share the selected stop.
struct ControlCenterMenuCard: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.duoWorkspace) private var duoWorkspace
    @Environment(\.foldedDuo) private var foldedDuo
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var stop: ControlCenterCardStop
    let namespace: Namespace.ID
    /// The software keyboard is up. A page's text field then gets the room
    /// the collapsed sheet would take above the keyboard; an open sheet stays,
    /// because the field being typed in may be its own.
    @State private var keyboardIsUp = false

    private var isEnabled: Bool {
        ControlCenterPlacement.resolve(
            splitLayout: BoardPageColumns.isSplit(horizontalSizeClass, duoWorkspace: duoWorkspace),
            foldedDuo: foldedDuo) == .menuCard
    }

    private var stepsAside: Bool { keyboardIsUp && stop == .collapsed }

    private var connectEntry: BoardConnectEntry? {
        guard isEnabled else { return nil }
        let stop = $stop, animation = ControlCenterCardStop.settleAnimation(reduceMotion: reduceMotion)
        return BoardConnectEntry { withAnimation(animation) { stop.wrappedValue = .half } }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.boardConnectEntry, connectEntry)
            .environment(\.controlCenterSheetStepsAside, stepsAside)
            .modifier(ControlCenterBarInset(height: isEnabled && !stepsAside ? ControlCenterCardStop.collapsedHeight : 0))
            .overlay(alignment: .bottom) {
                if #available(iOS 26.0, *), isEnabled {
                    GeometryReader { proxy in
                        ControlCenterSheet(stop: $stop, namespace: namespace,
                                           availableHeight: proxy.size.height,
                                           bottomInset: proxy.safeAreaInsets.bottom,
                                           screenSize: CGSize(
                                            width: proxy.size.width,
                                            height: proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    }
                    .opacity(stepsAside ? 0 : 1)
                    .allowsHitTesting(!stepsAside)
                    .accessibilityHidden(stepsAside)
                    .animation(.easeOut(duration: 0.2), value: stepsAside)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardIsUp = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardIsUp = false
            }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled { stop = .collapsed }
            }
    }
}

private struct ControlCenterSheetStepsAsideKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while the collapsed sheet is hidden for the keyboard, so a page
    /// keeps no room for it either.
    var controlCenterSheetStepsAside: Bool {
        get { self[ControlCenterSheetStepsAsideKey.self] }
        set { self[ControlCenterSheetStepsAsideKey.self] = newValue }
    }
}

/// Keeps a page clear of the collapsed sheet. On iOS 26 the space is a
/// system bar inset, so a scroll view's own bottom edge effect reaches up
/// over it and softens what scrolls under the glass.
struct ControlCenterBarInset: ViewModifier {
    let height: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.safeAreaBar(edge: .bottom, spacing: 0) { Color.clear.frame(height: height) }
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: height) }
        }
    }
}

/// The app's ground again, between the page and the sheet, over the tab
/// bar's part of the screen: nothing a page has scrolled down there shows
/// through the glass around the tab bar or in the gap around the sheet. It
/// fades in above the tab bar, so a row sliding under the sheet dims out
/// instead of being cut.
///
/// It is the sheet's own background and only as tall as that band, so it
/// lies over no control of the page.
private struct ControlCenterSheetGround: View {
    let screenSize: CGSize
    /// The height of the tab bar's part of the screen, under the safe area.
    let bottomInset: CGFloat

    private static let fade: CGFloat = 28

    var body: some View {
        // Laid out at the screen's size, as the page's own ground is, so the
        // colours line up; then cut down to the band at its bottom.
        RinaAppBackdropGround()
            .frame(width: screenSize.width, height: screenSize.height)
            .frame(width: screenSize.width, height: bottomInset + Self.fade, alignment: .bottom)
            .clipped()
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: Self.fade)
                    Color.black
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The sheet itself: a grabber, the row of important buttons with the
/// board-switch button at its trailing end, and under them the control list.
///
/// A drag anywhere on it moves it, following the finger; lifting settles it
/// on a stop (`SheetDetents` decides which). The list scrolls only when the
/// sheet is at its full stop, and there a pull down from the top of the list
/// brings the sheet down, as a system sheet does.
@available(iOS 26.0, *)
private struct ControlCenterSheet: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var stop: ControlCenterCardStop
    let namespace: Namespace.ID
    /// The page's height above the tab bar (and above the keyboard).
    let availableHeight: CGFloat
    /// What lies under the page's safe area: the tab bar and the home
    /// indicator, or the keyboard. The sheet's surface is drawn through it.
    let bottomInset: CGFloat
    /// The whole screen, for the ground under the sheet.
    let screenSize: CGSize

    /// The sheet's height while a finger holds it; nil at rest.
    @State private var draggedHeight: CGFloat?
    /// The height the sheet had when the finger landed.
    @State private var dragStartHeight: CGFloat = 0
    /// The height on screen right now, mid-animation included, so a finger
    /// that catches the sheet while it settles takes it from where it is.
    @State private var presented = PresentedHeight()

    /// The gap the sheet keeps from the screen's sides and bottom: the same
    /// on every side, so its corners are concentric with the screen's.
    private static let edgeGap: CGFloat = 6
    /// The gap under the status bar at the full stop.
    private static let topGap: CGFloat = 4

    private var detents: SheetDetents {
        ControlCenterCardStop.detents(availableHeight: availableHeight - Self.topGap)
    }

    private var restingHeight: CGFloat {
        CGFloat(detents.height(at: detents.resolved(stop.sheetStop)))
    }

    private var height: CGFloat { draggedHeight ?? restingHeight }

    /// The stop the sheet is drawn at: with the keyboard up there may be no
    /// room for the stop that is selected.
    private var shownStop: ControlCenterCardStop { ControlCenterCardStop(detents.resolved(stop.sheetStop)) }

    private var showsContent: Bool { shownStop != .collapsed || draggedHeight != nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            if showsContent {
                NavigationStack {
                    BoardControlCenterView(onDismiss: { settle(on: .collapsed) }, usesAppBackground: true)
                }
                .environment(\.rinaBackdropIsShared, true)
                // The list goes under the title softly; a hard band would
                // cut rows across the glass.
                .scrollEdgeEffectStyle(.soft, for: .top)
                .frame(height: max(0, height - ControlCenterCardStop.collapsedHeight))
                // Rows leave the list's area dimmed out, under the row of
                // buttons above and over the tab bar below, never cut flat.
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                            .frame(height: 12)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: 16)
                    }
                }
                .opacity(detents.revealProgress(height: Double(height)))
                .transition(.opacity)
            }
        }
        .frame(height: height, alignment: .top)
        // The list leaving on a collapse fades at its old size; it must not
        // show below the shrinking sheet.
        .clipped()
        .modifier(PresentedHeightReader(height: height, presented: presented))
        .background { surface }
        .background(alignment: .bottom) {
            ControlCenterSheetGround(screenSize: screenSize, bottomInset: bottomInset)
                .padding(.bottom, -bottomInset)
        }
        .contentShape(.rect)
        .gesture(SheetPanGesture(
            scrollsContent: stop == .full,
            began: beginDrag, changed: drag(by:), ended: endDrag(velocity:)))
        .padding(.horizontal, Self.edgeGap)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("controlCenter.card")
    }

    /// One surface from the top of the sheet to the bottom of the screen, so
    /// the tab bar sits inside the sheet. All four corners share one radius,
    /// concentric with the screen's own where the sheet is near them.
    private var surface: some View {
        Color.clear
            .modifier(ControlCenterSheetSurface())
            .padding(.bottom, -max(0, bottomInset - Self.edgeGap))
            .accessibilityHidden(true)
    }

    private var header: some View {
        VStack(spacing: 0) {
            Button {
                settle(on: ControlCenterCardStop(detents.next(after: stop.sheetStop)))
            } label: {
                Capsule().fill(.tertiary).frame(width: 36, height: 5)
                    .frame(maxWidth: .infinity)
                    .frame(height: ControlCenterCardStop.grabberHeight)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("面板控制")
            .accessibilityValue(Text(shownStop.title))
            .accessibilityHint("展开控制中心")
            .accessibilityIdentifier("controlCenter.card.handle")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: settle(on: ControlCenterCardStop(detents.taller(than: stop.sheetStop)))
                case .decrement: settle(on: ControlCenterCardStop(detents.shorter(than: stop.sheetStop)))
                @unknown default: break
                }
            }

            HStack(spacing: 8) {
                ForEach([FoldedBoardControl.status, .mode, .previous, .next, .color], id: \.self) { control in
                    BoardControlCenterAccessory(
                        transitionSourceID: "controlCenter", transitionNamespace: namespace,
                        toolbarControl: control, onExpand: { settle(on: .half) })
                }
                Spacer(minLength: 8)
                BoardSwitchButton()
            }
            .padding(.horizontal, 12)
            .frame(height: AppLayout.minimumTapTarget)
            .padding(.bottom, 8)
        }
    }

    // MARK: Moving

    private func settleAnimation(velocity: Double = 0, to target: ControlCenterCardStop) -> Animation {
        ControlCenterCardStop.settleAnimation(
            reduceMotion: reduceMotion,
            initialVelocity: detents.springVelocity(from: Double(presented.value), to: target.sheetStop, velocity: velocity))
    }

    private func settle(on target: ControlCenterCardStop) {
        withAnimation(settleAnimation(to: target)) {
            stop = target
            draggedHeight = nil
        }
    }

    private func beginDrag() {
        dragStartHeight = presented.value > 0 ? presented.value : restingHeight
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { draggedHeight = dragStartHeight }
    }

    /// `translation` is the finger's travel down the screen.
    private func drag(by translation: CGFloat) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            draggedHeight = CGFloat(detents.height(draggedFromHeight: Double(dragStartHeight), by: Double(-translation)))
        }
    }

    private func endDrag(velocity: CGFloat) {
        let current = Double(draggedHeight ?? restingHeight)
        let target = ControlCenterCardStop(detents.settle(height: current, velocity: Double(-velocity)))
        withAnimation(settleAnimation(velocity: Double(-velocity), to: target)) {
            stop = target
            draggedHeight = nil
        }
    }
}

/// What the sheet is made of: the system's Liquid Glass where the system has
/// it (iOS 26), and a thin system material before that.
struct ControlCenterSheetSurface: ViewModifier {
    /// The radius away from the screen's corners, and on screens with none.
    static let minimumCornerRadius: CGFloat = 28

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: ConcentricRectangle(
                corners: .concentric(minimum: .fixed(Self.minimumCornerRadius)), isUniform: true))
        } else {
            content.background(.thinMaterial,
                               in: RoundedRectangle(cornerRadius: Self.minimumCornerRadius, style: .continuous))
        }
    }
}

/// The sheet's height as drawn this frame.
private final class PresentedHeight {
    var value: CGFloat = 0
}

/// Reads the height through an animation: SwiftUI sets `animatableData` to
/// every in-between value it draws and runs `body` with each, which is
/// where the value is recorded.
private struct PresentedHeightReader: ViewModifier, Animatable {
    var height: CGFloat
    let presented: PresentedHeight

    // Animatable is not main-actor isolated; a view modifier is.
    nonisolated var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }

    func body(content: Content) -> some View {
        presented.value = height
        return content
    }
}

/// The finger on the sheet, read by UIKit's own pan recognizer so it can be
/// ordered against the list's scrolling exactly as a system sheet orders
/// them: a vertical pan moves the sheet, and the list scrolls only at the
/// full stop, giving the pan back when it is pulled down from its top.
@available(iOS 18.0, *)
private struct SheetPanGesture: UIGestureRecognizerRepresentable {
    /// Whether the list under the header scrolls (the sheet is at full).
    var scrollsContent: Bool
    var began: () -> Void
    /// The finger's travel down the screen since it landed.
    var changed: (CGFloat) -> Void
    /// The finger's speed at lift, in points per second; down is positive.
    var ended: (_ velocity: CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        context.coordinator.scrollsContent = scrollsContent
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.scrollsContent = scrollsContent
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        // Window coordinates: the sheet moves under the finger, so its own
        // coordinate space would cancel the travel it is measuring.
        let window = recognizer.view?.window
        switch recognizer.state {
        case .began:
            began()
            changed(recognizer.translation(in: window).y)
        case .changed:
            changed(recognizer.translation(in: window).y)
        case .ended:
            ended(recognizer.velocity(in: window).y)
        case .cancelled, .failed:
            ended(0)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var scrollsContent = false

        /// The vertically scrolling view the finger is on, if it is on one.
        private func scrollView(under recognizer: UIGestureRecognizer) -> UIScrollView? {
            guard let host = recognizer.view else { return nil }
            var view = host.hitTest(recognizer.location(in: host), with: nil)
            while let current = view {
                // A sideways strip or a text view inside the list is not what
                // the drag would scroll.
                if let scroll = current as? UIScrollView, scroll.isScrollEnabled,
                   scroll.alwaysBounceVertical
                    || scroll.contentSize.height > scroll.bounds.height - scroll.adjustedContentInset.top - scroll.adjustedContentInset.bottom {
                    return scroll
                }
                if current === host { break }
                view = current.superview
            }
            return nil
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            // The direction of the drag: its speed, or its travel when the
            // finger moves too slowly to have one.
            var velocity = pan.velocity(in: pan.view?.window)
            if velocity == .zero { velocity = pan.translation(in: pan.view?.window) }
            // A sideways drag belongs to a slider or a swipe, never the sheet.
            guard abs(velocity.y) > abs(velocity.x) else { return false }
            // Below the full stop nothing scrolls: every vertical drag moves
            // the sheet. At full the list scrolls, and hands the drag over
            // only when it is pulled down while already at its top.
            guard scrollsContent, let scroll = scrollView(under: pan) else { return true }
            let atTop = scroll.contentOffset.y <= -scroll.adjustedContentInset.top + 0.5
            return atTop && velocity.y > 0
        }

        /// The list waits to see whether the drag is the sheet's. When it is
        /// not, the sheet's recognizer fails at once and the list scrolls
        /// with no delay.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && other.view is UIScrollView
        }
    }
}
