import AVFoundation
import PhotosUI
import SwiftUI
import RinaCore

/// 视频 page of the 演出 tab: import a local video (Photos or Files), play it
/// on the phone, and stream it to the board as on/off faces. Same shape as
/// 演出: the board preview on top, transport below, then the material and its
/// conversion.
///
/// Hosted by `PerformanceTabView`, which owns the list and page lifecycle;
/// this view only supplies the sections for one slice of the page — the board
/// preview is its own slice because the two-column layout puts it in the
/// other column.
struct VideoPlayerView: View {
    let part: PerformancePagePart

    @Environment(BoardSessionStore.self) private var sessions
    private var connection: BoardConnection { sessions.active.connection }
    @Environment(VideoPlayerModel.self) private var model
    /// Optional, like every object a preview or a test host may leave out.
    @Environment(PageScope.self) private var scope: PageScope?
    @Environment(ConfirmationPresenter.self) private var confirmations: ConfirmationPresenter?

    @State private var isImportingFile = false
    @State private var isPickingPhoto = false
    @State private var photoSelection: PhotosPickerItem?

    /// Stop stays reachable whenever something is playing or parked mid-way,
    /// connected or not — it is what silences the audio.
    private var isTransportActive: Bool { model.isPlaying || model.hasPlaybackProgress }
    /// It plays, but on boards other than the ones this page shows: its
    /// status and transport are then not about the boards in scope.
    private var playsElsewhere: Bool { model.isPlaying && !model.playsInScope(of: connection) }
    private var isConnected: Bool { connection.connectionState == .connected }

    var body: some View {
#if DEBUG // VBC
        let _ = ViewBodyCounter.hit(Self.self) // VBC
#endif // VBC
        switch part {
        case .previewBoard:
            previewBoard
        case .previewStatus:
            previewStatus
        case .transport:
            playbackSection
        case .content:
            sourcePreviewSection
            videoSection
            conversionSection
        }
    }

    // MARK: Source preview

    /// The video itself as the phone plays it, next to the 22×18 board
    /// preview above. Shows the current frame while paused or stopped.
    /// Framed at the board's own shape and cropped the way 画面适配 crops it,
    /// so the window shows exactly the part of the picture the LEDs get.
    private var sourcePreviewSection: some View {
        Section {
            ZStack {
                if let player = model.player {
                    Color.black
                    PlayerLayerView(player: player, gravity: playerGravity)
                        .scaleEffect(x: model.settings.mirror ? -1 : 1)
                } else {
                    // Same neutral surface as the other empty previews, in
                    // both appearances; black is reserved for real video.
                    Color.primary.opacity(0.06)
                    VStack(spacing: 8) {
                        Image(systemName: "film")
                            .font(.largeTitle)
                        Text("没有视频")
                            .font(.subheadline)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .aspectRatio(CGFloat(LEDBoardGeometry.cols) / CGFloat(LEDBoardGeometry.rows),
                         contentMode: .fit)
            // Framed by the list card around it, so a black picture doesn't
            // dissolve into a dark-mode page. A stroke on a zero-inset row
            // doesn't work: the cell's own larger corner radius clips the
            // stroke's corners away.
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
            .accessibilityElement()
            .accessibilityLabel(previewAccessibilityDescription)
        }
    }

    /// The same mapping `VideoFrameQuantizer` applies to the square-pitch grid.
    private var playerGravity: AVLayerVideoGravity {
        switch model.settings.fit {
        case .fill: .resizeAspectFill
        case .fit: .resizeAspect
        case .stretch: .resize
        }
    }

    // MARK: Preview

    @ViewBuilder
    private var previewBoard: some View {
        BoardPagePreview(page: .video, isEnabled: !model.isPlaying && model.hasVideo && !model.isLoading,
                         disabledReason: NoticeActionText.text(
                            for: PageActionBlock.video(isPlaying: model.isPlaying, hasVideo: model.hasVideo,
                                                       isLoading: model.isLoading),
                            page: .video),
                         action: requestPlay) {
            #if DEBUG
            BoardPreviewRow(
                frame: model.previewFrame,
                accessibilityDescription: previewAccessibilityDescription,
                probeLabel: "video"
            )
            #else
            BoardPreviewRow(
                frame: model.previewFrame,
                accessibilityDescription: previewAccessibilityDescription
            )
            #endif
        }
    }

    /// Playing is the page's explicit output. Over boards in another mode
    /// it asks first.
    private func requestPlay() {
        confirmations.request(.playVideo) {
            model.play(connection: connection)
        }
    }

    @ViewBuilder
    private var previewStatus: some View {
        if playsElsewhere {
            BoardPreviewStatus("正在其他面板上播放", systemImage: "dot.radiowaves.left.and.right", tone: .neutral) {
                VideoPositionCounterView()
            }
        } else if model.isPlaying && isConnected && !model.needsBoardResume {
            BoardPreviewStatus("正在输出到面板", systemImage: "dot.radiowaves.left.and.right", tone: .live) {
                VideoPositionCounterView()
            }
        } else if model.isPlaying {
            BoardPreviewStatus("仅本地预览", systemImage: "iphone", tone: .pending) {
                VideoPositionCounterView()
            }
        } else if isConnected, let source = connection.output.source, source != .video {
            // Some other feature owns board output right now: show the
            // board's real mode instead of "已暂停" or "未播放".
            BoardOwnerStatus(source: source) {
                HStack(spacing: 4) {
                    Text(model.hasPlaybackProgress ? "已暂停" : "未播放")
                    VideoPositionCounterView()
                }
            }
        } else if model.hasPlaybackProgress {
            BoardPreviewStatus("已暂停", systemImage: "pause.circle", tone: .neutral) {
                VideoPositionCounterView()
            }
        } else if !isConnected {
            BoardPreviewDetailOnly {
                VideoPositionCounterView()
            }
        } else {
            BoardPreviewStatus("未播放", systemImage: "stop.circle", tone: .neutral) {
                VideoPositionCounterView()
            }
        }
    }

    private var previewAccessibilityDescription: String {
        guard let title = model.title else {
            return NSLocalizedString("视频预览，暂无内容", comment: "empty video preview")
        }
        return String(format: NSLocalizedString("视频预览：%@", comment: "video preview accessibility summary"), title)
    }

    // MARK: Playback

    /// Two sections: the pill row clears its cell background, so sharing a
    /// section with ordinary rows left it sitting on top of a broken card.
    @ViewBuilder
    private var playbackSection: some View {
        BoardStateCard(page: .video)
        Section {
            HStack(spacing: 8) {
                Button {
                    if model.isPlaying {
                        model.pause()
                    } else {
                        requestPlay()
                    }
                } label: {
                    SwapSymbol(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .accessibilityLabel(model.isPlaying
                                    ? Text("暂停")
                                    : scope?.switchTitle(for: .video).map { Text(verbatim: $0) } ?? Text("开始播放"))
                .disabled(playsElsewhere
                          || (!model.isPlaying
                              && (!model.hasVideo || model.isLoading || scope?.isReading(for: .video) == true)))

                Button {
                    model.stop()
                } label: {
                    Image(systemName: "stop.fill")
                        .frame(maxWidth: .infinity)
                }
                .accessibilityLabel(LocalizedStringKey("停止"))
                .disabled(!isTransportActive || playsElsewhere)

                Toggle(isOn: Binding(
                    get: { model.loops },
                    set: { model.loops = $0 }
                )) {
                    RepeatSymbol(isOn: model.loops)
                        .frame(maxWidth: .infinity)
                }
                .toggleStyle(.pill)
                .accessibilityLabel(LocalizedStringKey("循环播放"))

                // On means sound on: the pill lights up while audio plays
                // and goes grey when muted.
                Toggle(isOn: Binding(
                    get: { !model.isMuted },
                    set: { model.isMuted = !$0 }
                )) {
                    SwapSymbol(systemName: model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(maxWidth: .infinity)
                }
                .toggleStyle(.pill)
                .accessibilityLabel(LocalizedStringKey("声音"))
            }
            .buttonStyle(.pill)
            .pillButtonRow()
        }

        Section {
            VideoTransportSliderView()

            if model.needsBoardResume && isConnected {
                Button {
                    confirmations.request(.playVideo) {
                        model.resumeBoardOutput(connection: connection)
                    }
                } label: {
                    Label("继续输出到面板", systemImage: "dot.radiowaves.left.and.right")
                }
            }
        }
    }

    fileprivate static func formatMs(_ ms: Int) -> String {
        let totalSeconds = max(0, ms) / 1000
        return String(format: "%02d:%02d", totalSeconds / 60, totalSeconds % 60)
    }

    // MARK: Video

    private var videoSection: some View {
        Section {
            LabeledContent(NSLocalizedString("视频", comment: "video file row")) {
                if model.isLoading {
                    ProgressView()
                } else {
                    HStack(spacing: 8) {
                    Menu {
                        Button {
                            isPickingPhoto = true
                        } label: {
                            Label("从相册选择", systemImage: "photo.on.rectangle")
                        }
                        Button {
                            isImportingFile = true
                        } label: {
                            Label("从文件选择", systemImage: "folder")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(model.title ?? NSLocalizedString("导入视频…", comment: "choose a video"))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .swapText(model.title)
                            if model.hasVideo {
                                Image(systemName: "chevron.up.chevron.down")
                                    .imageScale(.small)
                            }
                        }
                    }
                    .accessibilityHint(model.hasVideo ? Text("更换视频") : Text(""))
                    if model.hasVideo {
                        Button {
                            model.clearVideo()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        // Borderless so a tap on the row doesn't also fire it.
                        .buttonStyle(.borderless)
                        .accessibilityLabel(LocalizedStringKey("清除视频"))
                    }
                    }
                }
            }
            // Presented from the row that opens them: inside a list,
            // modifiers on a multi-section view land on every row.
            .fileImporter(isPresented: $isImportingFile, allowedContentTypes: [.movie]) { result in
                if case .success(let url) = result {
                    Task { await model.importFile(from: url) }
                }
            }
            // The picker inline in a form-size sheet of our own. On iPad
            // `.photosPicker` presents a full-height sheet over a blurred
            // window; this matches the Files importer's form sheet instead.
            .sheet(isPresented: $isPickingPhoto) {
                PhotoVideoPickerSheet(selection: $photoSelection)
            }
            .onChange(of: photoSelection) { _, item in
                guard let item else { return }
                photoSelection = nil
                isPickingPhoto = false
                Task { await model.importFromPhotos(item) }
            }
        }
    }

    // MARK: Conversion

    private var conversionSection: some View {
        Section {
            Picker(NSLocalizedString("画面缩放", comment: "video fit picker"), selection: setting(\.fit)) {
                Text("填满画面").tag(VideoFrameQuantizer.Fit.fill)
                Text("完整显示").tag(VideoFrameQuantizer.Fit.fit)
                Text("拉伸").tag(VideoFrameQuantizer.Fit.stretch)
            }
            .pickerStyle(.menu)
            .tint(.secondary)

            Picker(NSLocalizedString("转换方式", comment: "video quantize mode picker"), selection: setting(\.mode)) {
                Text("阈值").tag(VideoFrameQuantizer.Mode.threshold)
                Text("抖动").tag(VideoFrameQuantizer.Mode.dither)
            }
            .pickerStyle(.menu)
            .tint(.secondary)

            Toggle("自动阈值", isOn: setting(\.autoThreshold))

            if !model.settings.autoThreshold {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("阈值")
                        Spacer()
                        Text(verbatim: "\(Int((model.settings.threshold * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: setting(\.threshold), in: 0...1)
                }
            }

            Toggle("反相", isOn: setting(\.invert))
            Toggle("镜像", isOn: setting(\.mirror))

            Picker(NSLocalizedString("帧率", comment: "video send frame rate picker"), selection: Binding(
                get: { model.frameRate },
                set: { model.frameRate = $0 }
            )) {
                ForEach(VideoPlayerModel.frameRates, id: \.self) { rate in
                    Text(verbatim: "\(rate) fps").tag(rate)
                }
            }
            .pickerStyle(.menu)
            .tint(.secondary)
        }
    }

    private func setting<Value>(_ keyPath: WritableKeyPath<VideoFrameQuantizer.Settings, Value>) -> Binding<Value> {
        Binding(
            get: { model.settings[keyPath: keyPath] },
            set: { model.settings[keyPath: keyPath] = $0 }
        )
    }
}

// MARK: - Isolated position readers
//
// `positionMs` republishes at ~10 Hz (see `VideoPlayerModel.tick`), well down
// from the ~10-30 Hz frame-loop tick, but it is still the fastest-changing
// value this tab observes. Confining its reads to these two small subviews
// keeps the rest of `VideoPlayerView`'s body — the transport buttons, the
// source/conversion pickers — from re-evaluating on every position update.

/// The "mm:ss / mm:ss · n fps" line shown as the preview status detail.
///
/// Not `private`: reused by `BoardOwnerStatus` (BoardPreviewRow.swift) so a
/// tab other than 视频 can show the same detail while it owns board output.
struct VideoPositionCounterView: View {
    @Environment(VideoPlayerModel.self) private var model

    var body: some View {
#if DEBUG // VBC
        let _ = ViewBodyCounter.hit(Self.self) // VBC
#endif // VBC
        if model.hasVideo {
            Text(verbatim: "\(VideoPlayerView.formatMs(model.positionMs)) / \(VideoPlayerView.formatMs(model.durationMs)) · \(model.frameRate) fps")
        }
    }
}

/// The scrub slider and its mm:ss labels.
private struct VideoTransportSliderView: View {
    @Environment(VideoPlayerModel.self) private var model

    @State private var isSeeking = false
    @State private var seekPositionMs: Double = 0

    var body: some View {
#if DEBUG // VBC
        let _ = ViewBodyCounter.hit(Self.self) // VBC
#endif // VBC
        VStack(alignment: .leading, spacing: 4) {
            Slider(
                value: Binding(
                    get: { isSeeking ? seekPositionMs : Double(model.positionMs) },
                    set: { seekPositionMs = $0 }
                ),
                in: 0...Double(max(1, model.durationMs)),
                onEditingChanged: { editing in
                    isSeeking = editing
                    if !editing {
                        model.seek(toMs: Int(seekPositionMs))
                    } else {
                        seekPositionMs = Double(model.positionMs)
                    }
                }
            )
            .disabled(!model.hasVideo)
            .accessibilityLabel("播放进度")
            .accessibilityValue(Text(verbatim: "\(VideoPlayerView.formatMs(model.positionMs)) / \(VideoPlayerView.formatMs(model.durationMs))"))
            .accessibilityAdjustableAction { direction in
                let delta: Int
                switch direction {
                case .increment: delta = max(1, model.durationMs / 20)
                case .decrement: delta = -max(1, model.durationMs / 20)
                @unknown default: return
                }
                let target = min(model.durationMs, max(0, model.positionMs + delta))
                seekPositionMs = Double(target)
                model.seek(toMs: target)
            }

            HStack {
                Text(VideoPlayerView.formatMs(isSeeking ? Int(seekPositionMs) : model.positionMs))
                Spacer()
                Text(VideoPlayerView.formatMs(model.durationMs))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

/// The Photos library inline, with our own 取消 in place of the system
/// picker's bar.
private struct PhotoVideoPickerSheet: View {
    @Binding var selection: PhotosPickerItem?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
#if DEBUG // VBC
        let _ = ViewBodyCounter.hit(Self.self) // VBC
#endif // VBC
        NavigationStack {
            PhotosPicker(selection: $selection, matching: .videos, preferredItemEncoding: .current) {
                EmptyView()
            }
            .photosPickerStyle(.inline)
            .photosPickerAccessoryVisibility(.hidden, edges: .top)
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(Text("从相册选择"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                MenuToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .modifier(FormSheetSizing())
    }
}

private struct FormSheetSizing: ViewModifier {
    func body(content: Content) -> some View {
#if DEBUG // VBC
        let _ = ViewBodyCounter.hit(Self.self) // VBC
#endif // VBC
        if #available(iOS 18.0, *) {
            content.presentationSizing(.form)
        } else {
            content
        }
    }
}

/// A bare `AVPlayerLayer`: the picture only. AVKit's `VideoPlayer` would add
/// its own transport, duplicating the controls above.
private struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let gravity: AVLayerVideoGravity

    func makeUIView(context: Context) -> PlayerLayerHostView {
        let view = PlayerLayerHostView()
        view.playerLayer.videoGravity = gravity
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: PlayerLayerHostView, context: Context) {
        if view.playerLayer.videoGravity != gravity {
            view.playerLayer.videoGravity = gravity
        }
        if view.playerLayer.player !== player {
            view.playerLayer.player = player
        }
    }

    final class PlayerLayerHostView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

// No #Preview: VideoPlayerModel and BoardConnection are wired together by the
// app entry point (see PresetLiveView.swift's identical note).
