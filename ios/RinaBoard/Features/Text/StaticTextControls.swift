import SwiftUI

/// The transport row of static text: send, then four moves of the held text.
/// A character move is one Han character wide, a frame move one column.
/// "Back" shows earlier columns of the text (it moves right), "forward"
/// later ones (it moves left), the direction a scroll runs.
///
/// Same five-pill row as `TextPlaybackControls`, so the page keeps its
/// layout when the selector changes.
struct StaticTextControls: View {
    var isConnected: Bool
    var isUploading: Bool
    /// Determinate upload fraction (0...1) when known; nil shows a spinner.
    var uploadProgress: Double?
    var isGeneratingFont: Bool
    var canSend: Bool
    /// There is a text on the board for the moves to act on.
    var hasText: Bool
    /// The held text is not at the start / the end of its range.
    var canMoveBack: Bool
    var canMoveForward: Bool
    var onSend: () -> Void
    var onCharacterBack: () -> Void
    var onCharacterForward: () -> Void
    var onFrameBack: () -> Void
    var onFrameForward: () -> Void
    /// What the send pill is called while sending would take a board out of
    /// another mode; nil for the ordinary "发送".
    var sendTitle: String? = nil
    /// The text on the board was sent by another device: the moves stay off
    /// until the person takes it over.
    var observingForeign = false

    private var movesEnabled: Bool { isConnected && hasText && !observingForeign && !isUploading }

    var body: some View {
        HStack(spacing: 8) {
            sendControl
            control("chevron.backward.2", label: "后退一个字", action: onCharacterBack)
                .disabled(!movesEnabled || !canMoveBack)
            control("chevron.forward.2", label: "前进一个字", action: onCharacterForward)
                .disabled(!movesEnabled || !canMoveForward)
            control("chevron.backward", label: "上一帧", action: onFrameBack)
                .disabled(!movesEnabled || !canMoveBack)
            control("chevron.forward", label: "下一帧", action: onFrameForward)
                .disabled(!movesEnabled || !canMoveForward)
        }
        .buttonStyle(.pill)
        .frame(minHeight: PillMetrics.height)
        .fixedSize(horizontal: false, vertical: true)
        .pillButtonRow()
    }

    private var sendControl: some View {
        Button(action: onSend) {
            Group {
                if isUploading {
                    if let uploadProgress {
                        ProgressView(value: uploadProgress)
                            .progressViewStyle(.circular)
                            .controlSize(.mini)
                    } else {
                        ProgressView()
                            .controlSize(.mini)
                    }
                } else {
                    SwapSymbol(systemName: isGeneratingFont ? "hourglass" : "paperplane.fill")
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity)
            .animation(.stateSwap, value: isUploading)
        }
        .accessibilityLabel(isGeneratingFont ? Text("加载字体…")
                            : sendTitle.map { Text(verbatim: $0) } ?? Text("发送"))
        .accessibilityIdentifier("text.static.send")
        .disabled(!isConnected || isUploading || !canSend)
    }

    private func control(_ symbol: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(maxWidth: .infinity)
        }
        .accessibilityLabel(label)
    }
}

/// The Scrolling / Static selector: the same segmented switch as the
/// 演出 | 视频 one on the Live page, with no list card behind it.
struct TextDisplayModeSelector: View {
    @Binding var mode: TextDisplayMode
    var isDisabled = false

    var body: some View {
        Picker("显示方式", selection: $mode) {
            Text("滚动").tag(TextDisplayMode.scrolling)
            Text("静态").tag(TextDisplayMode.staticText)
        }
        .rinaSegmentedRow()
        .disabled(isDisabled)
        .accessibilityIdentifier("text.displayMode")
    }
}
