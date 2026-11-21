import SwiftUI
import RinaCore

extension EnvironmentValues {
    /// False while the window shows its error somewhere else (the Control
    /// Center's own list, the face library sheet), so it is stated once.
    @Entry var windowErrorOnPreview = true
}

/// The window's one transient error: a failed switch, then the Control
/// Center's, then the face library's. Closing it clears all three, as the
/// alert's 好 did.
struct WindowError: DynamicProperty {
    @Environment(ControlTargetSwitcher.self) private var switcher: ControlTargetSwitcher?
    @Environment(BoardControlCenterModel.self) private var controlCenter: BoardControlCenterModel?
    @Environment(FaceLibraryModel.self) private var faceLibrary: FaceLibraryModel?

    @MainActor var message: String? {
        Self.message(switcher: switcher, controlCenter: controlCenter, faceLibrary: faceLibrary)
    }

    @MainActor func clear() {
        Self.clear(switcher: switcher, controlCenter: controlCenter, faceLibrary: faceLibrary)
    }

    @MainActor static func message(switcher: ControlTargetSwitcher?, controlCenter: BoardControlCenterModel?,
                                   faceLibrary: FaceLibraryModel?) -> String? {
        switcher?.lastErrorMessage ?? controlCenter?.errorMessage ?? faceLibrary?.errorMessage
    }

    @MainActor static func clear(switcher: ControlTargetSwitcher?, controlCenter: BoardControlCenterModel?,
                                 faceLibrary: FaceLibraryModel?) {
        switcher?.lastErrorMessage = nil
        controlCenter?.errorMessage = nil
        faceLibrary?.errorMessage = nil
    }
}

/// The error in the board-mode notice's strip: red, its first line, the
/// whole text under 详情, and a close button.
struct WindowErrorStrip: View {
    let message: String
    var showsMessage = true
    var minimal = false
    let close: () -> Void

    var body: some View {
        NoticeStripContent(
            icon: "exclamationmark.octagon.fill", tint: .red, headline: Text("出错了"),
            showsDetail: showsMessage, minimal: minimal, detailsIdentifier: "error.details"
        ) {
            Text(verbatim: message.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? message)
                .accessibilityLabel(Text(verbatim: message))
                .accessibilityIdentifier("error.message")
        } actions: {
            EmptyView()
        } details: {
            Text(verbatim: message)
                .font(.caption)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: 280)
                .accessibilityIdentifier("error.detailsText")
        } closer: {
            Button(action: close) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("关闭"))
                .accessibilityIdentifier("error.dismiss")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("board.errorNotice")
        .statusProbe("errorNotice")
    }
}

/// Over a page's preview: the window's error while there is one, in the
/// mode notice's place (two strips do not fit in a quarter of the preview),
/// else `otherwise`. Closing the error brings the mode notice back. It never
/// pauses the preview: that follows the board's mode alone.
struct WindowErrorOverlay<Otherwise: View>: View {
    private let otherwise: Otherwise
    private var windowError = WindowError()
    @Environment(\.windowErrorOnPreview) private var onPreview
    @State private var previewHeight: CGFloat = 0

    init(@ViewBuilder otherwise: () -> Otherwise) {
        self.otherwise = otherwise()
    }

    var body: some View {
        if onPreview, let message = windowError.message {
            let height = Double(previewHeight)
            let layout = NoticeLayoutRules.stripLayout(previewHeight: height)
            Color.clear
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewHeight = $0 }
                .allowsHitTesting(false)
                .overlay(alignment: .top) {
                    WindowErrorStrip(message: message, showsMessage: layout == .twoLine,
                                     minimal: layout == .minimal, close: { windowError.clear() })
                        .noticeStripPlacement(previewHeight: height, minimal: layout == .minimal)
                }
        } else {
            otherwise
        }
    }
}

/// The window's error as the first row of a list that has no preview of its
/// own to draw it on (the Control Center's own list, the face library).
struct WindowErrorSection: View {
    private var windowError = WindowError()

    var body: some View {
        if let message = windowError.message {
            Section {
                WindowErrorStrip(message: message, close: { windowError.clear() })
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        }
    }
}
