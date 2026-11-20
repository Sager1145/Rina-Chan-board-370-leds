import SwiftUI

extension Animation {
    /// The one timing for an icon or title swapping with its state.
    static let stateSwap: Animation = .snappy(duration: 0.2)
}

/// An SF Symbol that morphs into its replacement when `systemName` changes.
/// Carries its own animation, because most of the state behind these is set
/// by a model outside any `withAnimation`. Falls back to a cross-fade under
/// Reduce Motion, which the system's own `.symbolEffect(.replace)` ignores.
struct SwapSymbol: View {
    var systemName: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: systemName)
            .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace))
            .animation(.stateSwap, value: systemName)
    }
}

/// `Label` whose icon morphs and whose title cross-fades when either changes.
struct SwapLabel: View {
    let title: LocalizedStringKey
    let systemImage: String

    init(_ title: LocalizedStringKey, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        Label {
            Text(title).contentTransition(.opacity)
        } icon: {
            SwapSymbol(systemName: systemImage)
        }
        // Icon and title can each change on their own (e.g. a constant icon
        // with a changing title), so both are tracked.
        .animation(.stateSwap, value: systemImage)
        .animation(.stateSwap, value: title)
    }
}

extension View {
    /// Starts this row's separator at the row's own leading edge. A list puts
    /// the separator under a row's first text, so a row that opens with an
    /// icon (a `Label`, a pill with a symbol) would start its line further in
    /// than the plain-text rows of the same card.
    func separatorFromRowEdge() -> some View {
        alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }

    /// Cross-fades a Text whose string changes with `value`.
    func swapText<V: Equatable>(_ value: V) -> some View {
        contentTransition(.opacity).animation(.stateSwap, value: value)
    }
}

/// The one pill button used across the app, drawn to match the command chips
/// on the Control tab (what `.bordered` + `.capsule` + `.small` rendered
/// there): footnote label, white text on the tint at low opacity, grey
/// when off or disabled.
///
/// A custom style rather than the system one, because the system style grows
/// on press and follows its label's height — a play icon swapping for a
/// ProgressView made a whole row jump. This one is always
/// `PillMetrics.height` tall at least, matches the tallest pill beside it in a
/// row, and only dims while pressed; a long title still wraps rather than
/// truncating.
/// The one height every pill button has, whatever its row holds (icons,
/// `CommandChip`s, wrapped or not) and on every platform. It is also the
/// 44-point tap target.
enum PillMetrics {
    static let height: CGFloat = 44
    /// Vertical padding `PillButtonStyle` adds around its label.
    static let verticalPadding: CGFloat = 6
    /// Least height a label has, so label plus padding is `height`.
    static var labelHeight: CGFloat { height - 2 * verticalPadding }
}

struct PillButtonStyle: ButtonStyle {
    /// Neutral grey fill, used for a toggle that is off.
    var isNeutral = false
    /// Told when a touch goes down on the pill and when it lifts, for a
    /// button that has to know what it showed when the press began.
    var onPressChanged: ((Bool) -> Void)?

    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.footnote)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, PillMetrics.verticalPadding)
            .frame(minHeight: PillMetrics.height, maxHeight: .infinity)
            .foregroundStyle(labelStyle)
            .background(Capsule().fill(fill))
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, isPressed in
                onPressChanged?(isPressed)
            }
            // A pill row stops growing at the largest standard text size
            // (see `PillButtonRow`); at the accessibility sizes a long press
            // shows the enlarged icon and title instead, as the tab bar does.
            .accessibilityShowsLargeContentViewer()
    }

    /// White label on a lit pill, grey on an off toggle, fainter grey when
    /// disabled; only the translucent fill carries the tint.
    private var labelStyle: AnyShapeStyle {
        if !isEnabled { return AnyShapeStyle(Color(.tertiaryLabel)) }
        return isNeutral ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)
    }

    private var fill: AnyShapeStyle {
        isEnabled && !isNeutral
            ? AnyShapeStyle(.tint.opacity(0.18))
            : AnyShapeStyle(Color(.secondarySystemFill))
    }
}

/// Button-shaped toggle in the pill style: tinted when on, grey when off.
struct PillToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            configuration.label
        }
        .buttonStyle(PillButtonStyle(isNeutral: !configuration.isOn))
        .accessibilityAddTraits(configuration.isOn ? [.isToggle, .isSelected] : .isToggle)
    }
}

/// Horizontal icon + title label used by every command control (§18), kept flat
/// so four chips share one row without clipping at larger Dynamic Type sizes.
struct CommandChip: View {
    /// Set by `ChipRow` when it wraps its chips: each then has the room for a
    /// whole title on up to two lines, and a 44-point tap target.
    @Environment(\.commandChipsWrap) private var wraps

    private let title: LocalizedStringKey
    private let systemImage: String

    init(_ title: LocalizedStringKey, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 4) {
            SwapSymbol(systemName: systemImage)
                .symbolRenderingMode(.hierarchical)
                .imageScale(.small)
            Text(title)
                .lineLimit(wraps ? 2 : 1)
                .minimumScaleFactor(wraps ? 1 : 0.7)
                .contentTransition(.opacity)
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, minHeight: PillMetrics.labelHeight)
        .contentShape(Capsule())
        .accessibilityLabel(Text(title))
        // Icon and title can each change on their own, so both are tracked.
        .animation(.stateSwap, value: systemImage)
        .animation(.stateSwap, value: title)
    }
}

/// The repeat symbol, struck through while looping is off. SF Symbols has no
/// `repeat.slash`, so the slash is drawn over it in the same direction as
/// `speaker.slash`.
struct RepeatSymbol: View {
    var isOn: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "repeat")
            .overlay {
                Capsule()
                    .frame(width: 1.5)
                    .padding(.vertical, -3)
                    // Under Reduce Motion the slash only fades; the collapse
                    // in height reads as movement.
                    .scaleEffect(y: reduceMotion || !isOn ? 1 : 0)
                    .opacity(isOn ? 0 : 1)
                    .rotationEffect(.degrees(-45))
            }
            .animation(.stateSwap, value: isOn)
    }
}

/// Puts a row of pill buttons in place of its list cell: the cell's grouped
/// background is cleared and the row has no insets, so the pills are
/// `PillMetrics.height` tall and reach its left and right edges.
///
/// The row follows Dynamic Type up to the largest standard size and no
/// further. Five icon pills at an accessibility size are wider than a phone
/// or a Slide Over window, and in a half-width iPad column a chip's title
/// shrank to "…"; past that size each pill offers the Large Content Viewer
/// instead (`PillButtonStyle`), the way the system tab bar does.
private struct PillButtonRow: ViewModifier {
    @Environment(\.defaultMinListRowHeight) private var rowHeight

    func body(content: Content) -> some View {
        content
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            // The cell may be taller than a pill (a Mac list row is about 51 pt
            // tall); the row takes its content's own height so the pills,
            // which fill the height they are given, stay `PillMetrics.height`.
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: rowHeight)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
    }
}

extension View {
    func pillButtonRow() -> some View {
        modifier(PillButtonRow())
    }
}

extension ButtonStyle where Self == PillButtonStyle {
    static var pill: PillButtonStyle { PillButtonStyle() }
}

extension ToggleStyle where Self == PillToggleStyle {
    static var pill: PillToggleStyle { PillToggleStyle() }
}


private struct CommandChipsWrapKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var commandChipsWrap: Bool {
        get { self[CommandChipsWrapKey.self] }
        set { self[CommandChipsWrapKey.self] = newValue }
    }
}

/// How many chips share a line. A phone's width fits two or three chips with
/// a whole title each; four or five squeezed into one line shrank their
/// titles until they were cut ("Board Expressions").
enum ChipRowPolicy {
    /// Large text wraps chips where the line is short: from one step above
    /// the default on a phone's width, but on an iPad or Mac window (regular
    /// width) only at the accessibility sizes, so a wide page at xLarge keeps
    /// its single line instead of a needless second one.
    static func isLargeType(_ size: DynamicTypeSize, isCompactWidth: Bool) -> Bool {
        isCompactWidth ? size >= .xLarge : size.isAccessibilitySize
    }

    static func columns(chipCount: Int, isCompactWidth: Bool, isLargeType: Bool) -> Int {
        guard chipCount > 0 else { return 1 }
        if isLargeType { return min(chipCount, 2) }
        guard isCompactWidth else { return chipCount }
        return min(chipCount, chipCount <= 4 ? 2 : 3)
    }
}

/// Equal-width chips in as many lines as the policy asks for; every line is
/// as tall as its tallest chip, at least a 44-point tap target when wrapped.
struct ChipRow<Content: View>: View {
    let count: Int
    /// A row that stays on one line at a compact width where the policy
    /// would wrap (the three Parts pills); wrapping at large text still holds.
    var singleLine = false
    @ViewBuilder var content: Content
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let largeType = ChipRowPolicy.isLargeType(dynamicTypeSize, isCompactWidth: horizontalSizeClass == .compact)
        let columns = singleLine && !largeType
            ? count
            : ChipRowPolicy.columns(chipCount: count, isCompactWidth: horizontalSizeClass == .compact,
                                    isLargeType: largeType)
        ChipRowLayout(columns: columns) { content }
            .environment(\.commandChipsWrap, columns < count)
    }
}

private struct ChipRowLayout: Layout {
    var columns: Int
    var spacing: CGFloat = 8

    private func rows(_ subviews: Subviews) -> [Range<Int>] {
        stride(from: 0, to: subviews.count, by: max(1, columns)).map {
            $0..<min($0 + max(1, columns), subviews.count)
        }
    }

    private func cellWidth(_ total: CGFloat) -> CGFloat {
        let n = CGFloat(max(1, columns))
        return max(0, (total - spacing * (n - 1)) / n)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        let cell = cellWidth(width)
        var height: CGFloat = 0
        let lines = rows(subviews)
        for line in lines {
            let tallest = line.map { subviews[$0].sizeThatFits(ProposedViewSize(width: cell, height: nil)).height }.max() ?? 0
            height += tallest
        }
        height += spacing * CGFloat(max(0, lines.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let cell = cellWidth(bounds.width)
        var y = bounds.minY
        for line in rows(subviews) {
            let tallest = line.map { subviews[$0].sizeThatFits(ProposedViewSize(width: cell, height: nil)).height }.max() ?? 0
            let height = tallest
            for (offset, index) in line.enumerated() {
                subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(offset) * (cell + spacing), y: y),
                                      anchor: .topLeading,
                                      proposal: ProposedViewSize(width: cell, height: height))
            }
            y += height + spacing
        }
    }
}
