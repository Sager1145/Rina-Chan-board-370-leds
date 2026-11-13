import AVFoundation
import CoreTransferable
import Foundation
import PhotosUI
import QuartzCore
import RinaCore
import SwiftUI
import UniformTypeIdentifiers

/// Where imported videos are kept. It lives outside the model so the Photos
/// transfer closure, which runs off the main actor, can copy into it directly.
enum VideoFileStore {
    static let shared: PresetLiveFileStore = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return PresetLiveFileStore(directory: base.appendingPathComponent("Video", isDirectory: true))
    }()
}

private struct VideoSubmission: Sendable {
    let frame: PackedFrame
    let positionMs: Int
    let streamID: String
}

/// One playback frame handed to `LatestFrameProcessor`. `@unchecked Sendable`
/// is safe here: `buffer` is a retained, read-only copy handed back by
/// `AVPlayerItemVideoOutput.copyPixelBuffer`, and this job (and the buffer
/// inside it) is only ever touched by the single worker task processing it —
/// never concurrently by the main actor.
private struct VideoFrameJob: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let settings: VideoFrameQuantizer.Settings
    let transform: CGAffineTransform
}

private struct VideoFrameResult: Sendable {
    let luma: VideoFrameQuantizer.LumaImage
    let frame: PackedFrame
    let settings: VideoFrameQuantizer.Settings
}

/// `CGImage` is not `Sendable`; this box hands one off to a detached task
/// that only reads it once, immediately, so the crossing is safe.
private struct CGImageBox: @unchecked Sendable {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}

/// A video handed over by the Photos picker, already copied into app storage.
/// The picker's own file is deleted as soon as the closure returns, so the
/// copy has to happen inside it.
struct PickedVideo: Transferable {
    let url: URL
    let title: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let stored = try VideoFileStore.shared.copyIntoStorage(received.file)
            return PickedVideo(url: stored, title: received.file.deletingPathExtension().lastPathComponent)
        }
    }
}

private enum VideoImportError: LocalizedError {
    case noVideoTrack

    var errorDescription: String? {
        NSLocalizedString("该文件不包含视频画面", comment: "imported file has no video track")
    }
}

/// Plays an imported video locally and streams it to the board as on/off
/// faces.
///
/// Modelled on n2048-creative-technology/video-to-LED-matrix: frames are
/// pulled from the player at a fixed send rate, downsampled to the matrix
/// grid, and handed to a single-slot "latest frame wins" sender, so a slow
/// link drops frames instead of falling behind the video. The downsample and
/// on/off decision live in `VideoFrameQuantizer` (RinaCore).
@Observable
@MainActor
final class VideoPlayerModel {
    static let frameRates = [10, 15, 24, 30]

    private(set) var title: String?
    private(set) var isLoading = false
    private(set) var isPlaying = false
    /// Coarser than the ~10-30 Hz frame-loop tick: republishes only when the
    /// video position has moved at least `positionPublishStepMs`, so the
    /// observed property (and everything that reads it in the view body)
    /// settles at roughly 10 Hz instead of every tick. The exact position is
    /// kept separately in `precisePositionMs` for checkpoints and board sends.
    private(set) var positionMs = 0 {
        didSet {
            let progress = positionMs > 0
            if progress != hasPlaybackProgress { hasPlaybackProgress = progress }
        }
    }
    /// Derived from `positionMs`: whether there is a paused-or-stopped
    /// position worth resuming. Lets views avoid reading the raw position
    /// just to decide whether to show a transport.
    private(set) var hasPlaybackProgress = false
    private(set) var durationMs = 0
    private(set) var previewFrame = PackedFrame()
    var errorMessage: String?

    var settings: VideoFrameQuantizer.Settings {
        didSet {
            guard settings != oldValue else { return }
            saveSettings()
            refreshCurrentFrame()
        }
    }

    var frameRate: Int {
        didSet { defaults.set(frameRate, forKey: Self.frameRateKey) }
    }

    var loops: Bool {
        didSet { defaults.set(loops, forKey: Self.loopsKey) }
    }

    var isMuted: Bool {
        didSet {
            guard isMuted != oldValue else { return }
            defaults.set(isMuted, forKey: Self.mutedKey)
            player?.isMuted = isMuted
            if isPlaying, !isMuted, let connection = lastConnection {
                // The audio restarts with sound. The boards it plays on keep
                // their lease; a video with no board output stays so, for
                // the confirmed resume button to handle.
                play(connection: connection, keepOutput: true)
            }
        }
    }

    var hasVideo: Bool { player != nil }
    var needsBoardResume: Bool { isPlaying && output == nil }

    private static let fileKey = "videoFile"
    private static let titleKey = "videoTitle"
    private static let fitKey = "videoFit"
    private static let modeKey = "videoMode"
    private static let thresholdKey = "videoThreshold"
    private static let autoThresholdKey = "videoAutoThreshold"
    private static let invertKey = "videoInvert"
    private static let mirrorKey = "videoMirror"
    private static let frameRateKey = "videoFrameRate"
    private static let loopsKey = "videoLoops"
    private static let mutedKey = "videoMuted"
    private static let playbackFileKey = "videoPlaybackFile"
    private static let playbackPositionKey = "videoPlaybackPositionMs"
    private static let playbackStreamKey = "videoPlaybackStreamID"
    static let positionPublishStepMs = 100

    /// Longest edge of the image the quantizer samples from. The grid is
    /// 22×18 with 5 samples per cell axis, so anything past ~110 px adds cost
    /// without changing the result.
    nonisolated private static let samplingEdge: CGFloat = 160

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let store: PresetLiveFileStore
    /// Observed so the source preview picks up a newly imported video.
    private(set) var player: AVPlayer?
    @ObservationIgnored private var videoOutput: AVPlayerItemVideoOutput?
    @ObservationIgnored private var imageGenerator: AVAssetImageGenerator?
    @ObservationIgnored private var storedURL: URL?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var frameLoop: Task<Void, Never>?
    @ObservationIgnored private var stillTask: Task<Void, Never>?
    @ObservationIgnored private var sender: LatestValueSender<VideoSubmission>?
    @ObservationIgnored private var preferredTransform = CGAffineTransform.identity
    @ObservationIgnored private var playbackClockStarted = false
    @ObservationIgnored private var frameProcessor: LatestFrameProcessor<VideoFrameJob, VideoFrameResult>?
    @ObservationIgnored private var lastLuma: VideoFrameQuantizer.LumaImage?
    @ObservationIgnored private var lastSubmitted: PackedFrame?
    @ObservationIgnored private var lastSubmittedPositionMs: Int?
    /// Exact playback position, updated every tick and at every transport
    /// transition. `positionMs` (observable) only republishes at coarse
    /// intervals; checkpoints, seeks and board sends must stay exact, so
    /// they read this instead.
    @ObservationIgnored private var precisePositionMs = 0
    @ObservationIgnored private weak var lastConnection: BoardConnection?
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var didRestore = false
    @ObservationIgnored private var sessionActive = false
    @ObservationIgnored private var playbackStartTask: Task<Void, Never>?
    @ObservationIgnored private var restoreTask: Task<Void, Never>?
    @ObservationIgnored private var lastPersistedPositionMs: Int?
    @ObservationIgnored private var playbackStreamID: String?
    /// True while this model is itself taking the boards. That ends the
    /// output of whoever held them, which can be this model; that must not
    /// pause the playback the boards are being taken for.
    @ObservationIgnored private var isAcquiringOutput = false
    /// The boards the video is playing on; nil while it only plays on the
    /// phone.
    private var output: OutputGroup?

    init(defaults: UserDefaults = .standard, store: PresetLiveFileStore = VideoFileStore.shared) {
        self.defaults = defaults
        self.store = store
        settings = VideoFrameQuantizer.Settings(
            fit: defaults.string(forKey: Self.fitKey).flatMap(VideoFrameQuantizer.Fit.init(rawValue:)) ?? .fill,
            mode: defaults.string(forKey: Self.modeKey).flatMap(VideoFrameQuantizer.Mode.init(rawValue:)) ?? .threshold,
            threshold: defaults.object(forKey: Self.thresholdKey) as? Double ?? 0.5,
            autoThreshold: defaults.object(forKey: Self.autoThresholdKey) as? Bool ?? true,
            invert: defaults.bool(forKey: Self.invertKey),
            mirror: defaults.bool(forKey: Self.mirrorKey)
        )
        let storedRate = defaults.integer(forKey: Self.frameRateKey)
        frameRate = Self.frameRates.contains(storedRate) ? storedRate : 15
        loops = defaults.object(forKey: Self.loopsKey) as? Bool ?? true
        isMuted = defaults.bool(forKey: Self.mutedKey)
        sender = LatestValueSender(minInterval: 0) { [weak self] submission in
            await self?.send(submission)
        }
        frameProcessor = LatestFrameProcessor(
            transform: Self.processFrame,
            deliver: { [weak self] result in self?.applyProcessedFrame(result) }
        )
    }

    // MARK: Import

    func restoreLastVideoIfNeeded() {
        guard !didRestore else { return }
        didRestore = true
        removeOrphanedFiles()
        guard player == nil else { return }
        restoreTask = makeRestoreTask()
    }

    /// Launch preload: returns once the persisted video has finished loading.
    func waitForRestore() async {
        await restoreTask?.value
    }

    /// Waits for the persisted video to become usable before seeking and
    /// starting it. This explicit board-recovery path is the only restore
    /// operation that auto-plays; normal page restoration remains passive.
    func restorePlaybackFromBoard(
        connection: BoardConnection,
        streamID boardStreamID: String? = nil,
        positionMs boardPositionMs: Int? = nil,
        shouldResume: @escaping @MainActor () async -> Bool = { true }
    ) async {
        if !didRestore { removeOrphanedFiles() }
        didRestore = true
        let generation = connection.connectionGeneration
        let previousOutputSession = connection.output.session
        guard connection.connectionState == .connected,
              await shouldResume() else { return }
        guard let playbackFile = defaults.string(forKey: Self.playbackFileKey) else {
            if isPlaying { pause() }
            reportMissingOriginalStream()
            return
        }

        guard let savedStreamID = defaults.string(forKey: Self.playbackStreamKey),
              savedStreamID.count == 36,
              UUID(uuidString: savedStreamID) != nil,
              boardStreamID == nil || boardStreamID == savedStreamID else {
            if isPlaying { pause() }
            reportMissingOriginalStream()
            return
        }

        if isPlaying {
            guard storedURL?.lastPathComponent == playbackFile,
                  playbackStreamID == savedStreamID else {
                pause()
                reportMissingOriginalStream()
                return
            }
            guard !Task.isCancelled,
                  generation == connection.connectionGeneration,
                  previousOutputSession == connection.output.session,
                  await shouldResume() else { return }
            resumeBoardOutput(connection: connection, by: .automatic)
            return
        }

        if player == nil {
            let task = restoreTask ?? makeRestoreTask(named: playbackFile)
            restoreTask = task
            await task?.value
            restoreTask = nil
            // The played file is gone but a later import is still stored.
            // Load it passively here: the page's own restore is already
            // blocked by `didRestore`.
            if task == nil, player == nil, let fallback = makeRestoreTask() {
                restoreTask = fallback
                await fallback.value
                restoreTask = nil
            }
        }

        guard !Task.isCancelled,
              generation == connection.connectionGeneration,
              previousOutputSession == connection.output.session,
              defaults.string(forKey: Self.playbackFileKey) == playbackFile,
              storedURL?.lastPathComponent == playbackFile,
              player != nil,
              await shouldResume() else {
            if !Task.isCancelled,
               generation == connection.connectionGeneration,
               previousOutputSession == connection.output.session {
                reportMissingOriginalStream()
            }
            return
        }

        let checkpoint = defaults.integer(forKey: Self.playbackPositionKey)
        playbackStreamID = savedStreamID
        await seekForRestore(toMs: boardPositionMs ?? checkpoint)
        guard !Task.isCancelled,
              generation == connection.connectionGeneration,
              previousOutputSession == connection.output.session,
              storedURL?.lastPathComponent == playbackFile,
              await shouldResume() else { return }
        await startPlayback(connection: connection,
                            expectedGeneration: generation,
                            expectedOutputSession: previousOutputSession,
                            validateRestore: true,
                            shouldResume: shouldResume)
    }

    private func makeRestoreTask(named requestedName: String? = nil) -> Task<Void, Never>? {
        guard let name = requestedName ?? defaults.string(forKey: Self.fileKey) else { return nil }
        let url = store.storedURL(named: name)
        guard FileManager.default.fileExists(atPath: url.path) else {
            // A missing playback file only invalidates the playback
            // checkpoint: a video imported after it (and never played) is
            // still named by `fileKey` and must survive.
            if requestedName == nil || name == defaults.string(forKey: Self.fileKey) {
                forgetStoredVideo()
            } else {
                forgetPlaybackCheckpoint()
            }
            return nil
        }
        let restoredTitle = defaults.string(forKey: Self.titleKey)
            ?? url.deletingPathExtension().lastPathComponent
        return Task { [weak self] in
            await self?.load(url, title: restoredTitle, isNewImport: false)
        }
    }

    func importFile(from url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        isLoading = true
        let store = self.store
        do {
            // Videos can be hundreds of megabytes; never copy on the main actor.
            let stored = try await Task.detached { try store.copyIntoStorage(url) }.value
            await load(stored, title: url.deletingPathExtension().lastPathComponent, isNewImport: true)
        } catch {
            isLoading = false
            reportImportFailure(error)
        }
    }

    func importFromPhotos(_ item: PhotosPickerItem) async {
        isLoading = true
        do {
            guard let picked = try await item.loadTransferable(type: PickedVideo.self) else {
                isLoading = false
                return
            }
            await load(picked.url, title: picked.title, isNewImport: true)
        } catch {
            isLoading = false
            reportImportFailure(error)
        }
    }

    private func reportImportFailure(_ error: Error) {
        errorMessage = String(format: NSLocalizedString("导入视频失败：%@", comment: "video import failed"),
                              error.rinaUserMessage)
    }

    /// Validates the file before it replaces anything: a file that turns out
    /// not to be a playable video leaves the current one untouched.
    private func load(_ url: URL, title: String, isNewImport: Bool) async {
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        defer { if generation == loadGeneration { isLoading = false } }

        let asset = AVURLAsset(url: url)
        do {
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard !tracks.isEmpty else { throw VideoImportError.noVideoTrack }
            let duration = try await asset.load(.duration)
            let size = try await tracks[0].load(.naturalSize)
            let transform = try await tracks[0].load(.preferredTransform)
            guard generation == loadGeneration else {
                if isNewImport { store.remove(url) }
                return
            }
            install(asset: asset, naturalSize: size, transform: transform, duration: duration,
                    url: url, title: title)
        } catch {
            guard generation == loadGeneration else { return }
            // Either way the copy is unusable; a restored one would otherwise
            // sit in Application Support with nothing left pointing at it.
            store.remove(url)
            if isNewImport {
                reportImportFailure(error)
            } else {
                forgetStoredVideo()
            }
        }
    }

    private func install(asset: AVURLAsset, naturalSize: CGSize, transform: CGAffineTransform,
                         duration: CMTime, url: URL, title: String) {
        stop()
        teardownPlayer()
        if let previous = storedURL, previous != url { store.remove(previous) }

        let size = Self.samplingSize(for: naturalSize)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        let item = AVPlayerItem(asset: asset)
        item.add(output)

        let player = AVPlayer(playerItem: item)
        player.isMuted = isMuted
        player.actionAtItemEnd = .pause
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.playbackReachedEnd() }
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let uprightSize = CGRect(origin: .zero, size: naturalSize).applying(transform).size
        generator.maximumSize = Self.samplingSize(for: uprightSize)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 20)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 20)

        self.player = player
        preferredTransform = transform
        videoOutput = output
        imageGenerator = generator
        storedURL = url
        self.title = title
        durationMs = duration.isNumeric ? max(0, Int((duration.seconds * 1000).rounded())) : 0
        positionMs = 0
        precisePositionMs = 0
        lastLuma = nil
        previewFrame = PackedFrame()
        errorMessage = nil
        defaults.set(url.lastPathComponent, forKey: Self.fileKey)
        defaults.set(title, forKey: Self.titleKey)
        renderStill(atMs: 0)
    }

    /// Drops the current video: stops it, deletes the stored copy and forgets
    /// it, so the next launch does not restore it either.
    func clearVideo() {
        // Invalidates a load or restore still in flight.
        loadGeneration += 1
        restoreTask?.cancel()
        restoreTask = nil
        isLoading = false
        stop()
        teardownPlayer()
        if let storedURL { store.remove(storedURL) }
        storedURL = nil
        forgetStoredVideo()
        title = nil
        durationMs = 0
        positionMs = 0
        precisePositionMs = 0
        lastLuma = nil
        lastPersistedPositionMs = nil
        playbackStreamID = nil
        previewFrame = PackedFrame()
        errorMessage = nil
    }

    /// Deletes every stored file no saved key points at: copies left behind
    /// when the app died mid-import or before an old video was removed, and
    /// half-copied `.importing` files. Runs once, at the first restore, before
    /// the user can start an import that this would race with.
    private func removeOrphanedFiles() {
        let keep = Set([Self.fileKey, Self.playbackFileKey].compactMap { defaults.string(forKey: $0) })
        let files = (try? FileManager.default.contentsOfDirectory(
            at: store.directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where !keep.contains(file.lastPathComponent) {
            store.remove(file)
        }
    }

    private func forgetStoredVideo() {
        defaults.removeObject(forKey: Self.fileKey)
        defaults.removeObject(forKey: Self.titleKey)
        forgetPlaybackCheckpoint()
    }

    private func forgetPlaybackCheckpoint() {
        defaults.removeObject(forKey: Self.playbackFileKey)
        defaults.removeObject(forKey: Self.playbackPositionKey)
        defaults.removeObject(forKey: Self.playbackStreamKey)
    }

    private func teardownPlayer() {
        frameLoop?.cancel()
        frameLoop = nil
        stillTask?.cancel()
        stillTask = nil
        frameProcessor?.invalidate()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        videoOutput = nil
        imageGenerator = nil
    }

    // MARK: Transport

    /// - Parameter keepOutput: a restart of a video that is already playing
    ///   (unmuting): the board output it holds, or lacks, is left as it is.
    func play(connection: BoardConnection, keepOutput: Bool = false) {
        playbackStartTask?.cancel()
        // Unmuting restarts a video that is already playing, so the frame
        // loop is still ticking while the start below waits for the audio
        // session. Disarm the system-pause check in `tick()` first, or it
        // takes this pause for one and cancels the restart.
        playbackClockStarted = false
        player?.pause()
        deactivateSessionIfNeeded()
        playbackStartTask = Task { [weak self] in
            await self?.startPlayback(connection: connection, keepOutput: keepOutput)
        }
    }

    private func startPlayback(
        connection: BoardConnection,
        keepOutput: Bool = false,
        expectedGeneration: UUID? = nil,
        expectedOutputSession: UUID? = nil,
        validateRestore: Bool = false,
        shouldResume: @MainActor () async -> Bool = { true }
    ) async {
        guard !Task.isCancelled else { return }
        guard let player else {
            errorMessage = NSLocalizedString("请先导入视频", comment: "play pressed with no video")
            return
        }
        lastConnection = connection
        // Audio first: taking the board stops whichever feature holds it, and
        // that must not happen for a start that is about to fail.
        if !isMuted, !(await activateSessionIfNeeded()) {
            // A restart of a running video (unmute) left the player paused;
            // without audio it stays paused, so stop claiming playback.
            if !Task.isCancelled, isPlaying { pause() }
            return
        }
        guard !Task.isCancelled else {
            deactivateSessionIfNeeded()
            return
        }
        if validateRestore {
            guard expectedGeneration == connection.connectionGeneration,
                  expectedOutputSession == connection.output.session,
                  connection.connectionState == .connected,
                  await shouldResume() else {
                deactivateSessionIfNeeded()
                return
            }
        }
        if keepOutput {
            // The boards and the lease stay as they are.
        } else if connection.connectionState == .connected {
            acquireOutput(connection: connection, by: validateRestore ? .automatic : .user)
        } else {
            output?.detach()
            output = nil
        }
        if durationMs > 0, precisePositionMs >= durationMs - 50 {
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: { _ in })
            positionMs = 0
            precisePositionMs = 0
        }
        stillTask?.cancel()
        playbackClockStarted = false
        player.play()
        isPlaying = true
        preparePlaybackStream(restoring: validateRestore)
        savePlaybackPosition(force: true)
        errorMessage = nil
        // Put the face that is already on screen on the board right away
        // instead of waiting for the video to decode its next frame.
        refreshCurrentFrame()
        startFrameLoop()
    }

    func pause() {
        playbackStartTask?.cancel()
        playbackStartTask = nil
        // A transport transition: publish the exact position immediately,
        // even if it is still inside the current coarse bucket (or the very
        // first one), so the counter/slider and `hasPlaybackProgress` never
        // lag behind what was actually checkpointed.
        positionMs = precisePositionMs
        savePlaybackPosition(force: true)
        suspendBoardOutput()
        player?.pause()
        deactivateSessionIfNeeded()
        isPlaying = false
        frameLoop?.cancel()
        frameLoop = nil
        frameProcessor?.invalidate()
    }

    func stop() {
        playbackStartTask?.cancel()
        playbackStartTask = nil
        pause()
        player?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        positionMs = 0
        precisePositionMs = 0
        savePlaybackPosition(force: true)
        deactivateSessionIfNeeded()
        renderStill(atMs: 0)
    }

    func seek(toMs ms: Int) {
        guard let player else { return }
        let clamped = max(0, min(durationMs, ms))
        positionMs = clamped
        precisePositionMs = clamped
        // A frame processed from the pre-seek position must not be published
        // after this jump, same as pause/seekForRestore/teardown below.
        frameProcessor?.invalidate()
        savePlaybackPosition(force: true)
        player.seek(to: CMTime(value: CMTimeValue(clamped), timescale: 1000),
                    toleranceBefore: .zero, toleranceAfter: .zero)
        // While playing, the video output delivers the new position on its own.
        if !isPlaying { renderStill(atMs: clamped) }
    }

    private func seekForRestore(toMs ms: Int) async {
        guard let player else { return }
        let clamped = max(0, min(durationMs, ms))
        stillTask?.cancel()
        stillTask = nil
        frameProcessor?.invalidate()
        lastLuma = nil
        previewFrame = PackedFrame()
        positionMs = clamped
        precisePositionMs = clamped
        savePlaybackPosition(force: true)
        await withCheckedContinuation { continuation in
            player.seek(to: CMTime(value: CMTimeValue(clamped), timescale: 1000),
                        toleranceBefore: .zero,
                        toleranceAfter: .zero) { _ in
                continuation.resume()
            }
        }
    }

    private func playbackReachedEnd() {
        guard isPlaying, let player else { return }
        if loops {
            player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            player.play()
        } else {
            positionMs = durationMs
            precisePositionMs = durationMs
            savePlaybackPosition(force: true)
            isPlaying = false
            suspendBoardOutput()
            frameLoop?.cancel()
            frameLoop = nil
            frameProcessor?.invalidate()
            deactivateSessionIfNeeded()
        }
    }

    // MARK: Board output

    /// The boards whose links dropped while this goes on playing on the
    /// phone, by identity. Empty while it plays on boards or not at all.
    private var droppedBoards: Set<String> = []

    /// It is playing on a board other than `connection`, so what
    /// `connection` reports must neither stop nor restore it: no board's
    /// report decides what its peers show. After its boards dropped, those
    /// are the boards it still belongs to; only their reports decide it.
    func playsElsewhere(than connection: BoardConnection) -> Bool {
        if let output { return output.playsBeyond(connection) }
        guard !droppedBoards.isEmpty else { return false }
        return !droppedBoards.contains(connection.boardIdentity ?? connection.lastKnownBoardIdentity ?? "")
    }

    /// Whether what plays is playing on the boards `connection` stands for
    /// in the scope. A playback with no board output yet is the page's own;
    /// one whose boards dropped belongs to those boards only.
    func playsInScope(of connection: BoardConnection) -> Bool {
        if let output { return output.startedInScope(of: connection) }
        guard !droppedBoards.isEmpty else { return true }
        let scope = Set(connection.arbiter.members(around: connection, limited: false).map(\.id))
        return !droppedBoards.isDisjoint(with: scope)
    }

    /// No board is playing the video any more. Other output took them:
    /// stop playing, like 演出 does. Their links dropped: only the board
    /// output ends, and the video goes on playing on the phone.
    private func outputEnded(_ end: OutputGroup.End) {
        guard !isAcquiringOutput else { return }
        if end == .taken { pause() } else {
            let dropped = output?.startedMemberIDs ?? []
            suspendBoardOutput()
            droppedBoards = dropped
        }
    }

    func suspendBoardOutput() {
        droppedBoards = []
        // Also reached directly when the boards' links drop, bypassing
        // `pause()`, so it needs its own immediate publish for the same
        // reason.
        positionMs = precisePositionMs
        savePlaybackPosition(force: true)
        // The boards keep the frame they show, and the lease it was sent under.
        output?.detach()
        output = nil
        lastSubmitted = nil
        lastSubmittedPositionMs = nil
        sender?.cancel()
    }

    /// Explicitly takes a fresh lease for a video that kept playing locally
    /// after the board connection dropped.
    func resumeBoardOutput(connection: BoardConnection, by initiator: OutputArbitration.Initiator = .user) {
        guard isPlaying, connection.connectionState == .connected, output == nil else { return }
        lastConnection = connection
        acquireOutput(connection: connection, by: initiator)
        refreshCurrentFrame()
    }

    private func acquireOutput(connection: BoardConnection, by initiator: OutputArbitration.Initiator) {
        isAcquiringOutput = true
        defer { isAcquiringOutput = false }
        let previous = output
        droppedBoards = []
        var started: OutputGroup?
        let boards = connection.arbiter.begin(.video, by: initiator, around: connection) { [weak self] end in
            guard let self, self.output === started else { return }
            self.outputEnded(end)
        }
        started = boards
        output = boards
        // The video moved: boards it was on that are not in scope now are
        // given up, not left held by an output nothing can stop.
        previous?.end()
        lastSubmitted = nil
        lastSubmittedPositionMs = nil
    }

    private func send(_ submission: VideoSubmission) async {
        guard let boards = output, boards.isCurrent else { return }
        do {
            try await boards.send(
                submission.frame,
                playback: .idle,
                reason: "video:\(submission.streamID):\(max(0, submission.positionMs))"
            )
        } catch is CancellationError {
        } catch RatePumpError.dropped {
            if output === boards {
                lastSubmitted = nil
                lastSubmittedPositionMs = nil
            }
        } catch {
            guard output === boards, boards.isCurrent else { return }
            lastSubmitted = nil
            lastSubmittedPositionMs = nil
            errorMessage = String(format: NSLocalizedString("发送失败：%@", comment: "frame send failed"),
                                  error.rinaUserMessage)
        }
    }

    // MARK: Frames

    private func startFrameLoop() {
        frameLoop?.cancel()
        frameLoop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.tick()
                try? await Task.sleep(for: .seconds(1.0 / Double(max(1, self.frameRate))))
            }
        }
    }

    /// Applies a freshly observed exact playback position: `precisePositionMs`
    /// always takes it, while the coarser observable `positionMs` only
    /// republishes once it has drifted by `positionPublishStepMs` from the
    /// last published value. Called from the per-tick clock, so per-tick
    /// drift is what gets throttled here. Transport transitions (seek, stop,
    /// end of playback, a fresh import, restarting after the end) assign
    /// `positionMs` directly instead of going through this method, so they
    /// always publish immediately regardless of the current bucket.
    ///
    /// Kept internal (not `private`) so tests can drive the publish
    /// granularity deterministically without depending on real `AVPlayer`
    /// timing.
    func applyExactPosition(_ now: Int) {
        precisePositionMs = now
        if abs(now - positionMs) >= Self.positionPublishStepMs { positionMs = now }
    }

    #if DEBUG
    /// Test-only: puts the model into the same "actively sending to a
    /// connected board" state `startPlayback()` reaches, without starting
    /// real `AVPlayer` playback or the frame loop. Lets board-send tests
    /// assert on the exact reason string deterministically instead of
    /// racing real frame-decode timing. Compiled out of release builds.
    func beginBoardOutputForTesting(connection: BoardConnection) {
        lastConnection = connection
        acquireOutput(connection: connection, by: .user)
        preparePlaybackStream(restoring: false)
    }

    /// Test-only: publishes a frame through the same path a real decoded
    /// frame takes, so its exact reason string can be asserted directly.
    /// Compiled out of release builds.
    func publishFrameForTesting(_ frame: PackedFrame) {
        publish(frame)
    }
    #endif

    private func tick() {
        guard let player, let videoOutput else { return }
        if player.currentItem?.status == .failed {
            let failure = player.currentItem?.error
            pause()
            errorMessage = failure?.rinaUserMessage
                ?? NSLocalizedString("视频无法播放", comment: "video player item failed without an error")
            return
        }
        if player.timeControlStatus == .playing { playbackClockStarted = true }
        let seconds = player.currentTime().seconds
        if seconds.isFinite {
            let now = max(0, min(durationMs, Int((seconds * 1000).rounded())))
            applyExactPosition(now)
            savePlaybackPosition(force: false)
        }
        // The system stops AVPlayer on its own for a call, Siri or unplugged
        // headphones. Follow it, or the page keeps claiming playback while
        // the board freezes on one face. Reaching the end also stops the
        // player; that case belongs to `playbackReachedEnd`.
        if playbackClockStarted, player.timeControlStatus == .paused,
           player.rate == 0, precisePositionMs < durationMs - 250 {
            pause()
            return
        }
        let itemTime = videoOutput.itemTime(forHostTime: CACurrentMediaTime())
        guard videoOutput.hasNewPixelBuffer(forItemTime: itemTime),
              let buffer = videoOutput.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) else { return }
        frameProcessor?.submit(VideoFrameJob(buffer: buffer, settings: settings, transform: preferredTransform))
    }

    /// Off-main-actor transform run by `frameProcessor`: decode luma, then
    /// quantize to a board frame.
    @Sendable nonisolated private static func processFrame(_ job: VideoFrameJob) -> VideoFrameResult? {
        let state = RinaPerf.signposter.beginInterval("VideoFrameProcess")
        #if DEBUG || RINA_PERF_LOG
        let frameStart = ContinuousClock.now
        #endif
        defer {
            RinaPerf.signposter.endInterval("VideoFrameProcess", state)
            #if DEBUG || RINA_PERF_LOG
            VideoFrameTiming.record(stage: "VideoFrameProcess", elapsed: ContinuousClock.now - frameStart)
            VideoFrameTiming.frameCompleted()
            #endif
        }
        guard let decoded = luma(from: job.buffer),
              let luma = orientedLuma(decoded, transform: job.transform) else { return nil }
        let quantizeState = RinaPerf.signposter.beginInterval("VideoQuantize")
        #if DEBUG || RINA_PERF_LOG
        let quantizeStart = ContinuousClock.now
        #endif
        let frame = VideoFrameQuantizer.frame(from: luma, settings: job.settings)
        RinaPerf.signposter.endInterval("VideoQuantize", quantizeState)
        #if DEBUG || RINA_PERF_LOG
        VideoFrameTiming.record(stage: "VideoQuantize", elapsed: ContinuousClock.now - quantizeStart)
        #endif
        return VideoFrameResult(luma: luma, frame: frame, settings: job.settings)
    }

    /// Applies a result from `frameProcessor`. If settings changed mid-flight
    /// (rare, user-rate), the frame was quantized with stale settings, so
    /// re-render from the decoded luma instead of publishing it directly.
    private func applyProcessedFrame(_ result: VideoFrameResult) {
        lastLuma = result.luma
        if result.settings == settings {
            publish(result.frame)
        } else {
            render(result.luma)
        }
    }

    /// Paused frames come from an image generator: the video output only
    /// delivers frames while the player is running.
    private func renderStill(atMs ms: Int) {
        guard let generator = imageGenerator else { return }
        stillTask?.cancel()
        let time = CMTime(value: CMTimeValue(ms), timescale: 1000)
        let settingsSnapshot = settings
        stillTask = Task { [weak self] in
            guard let cgImage = try? await generator.image(at: time).image else { return }
            let box = CGImageBox(cgImage)
            let result = await Task.detached(priority: .userInitiated) { () -> VideoFrameResult? in
                guard let luma = Self.luma(from: box.image) else { return nil }
                let frame = VideoFrameQuantizer.frame(from: luma, settings: settingsSnapshot)
                return VideoFrameResult(luma: luma, frame: frame, settings: settingsSnapshot)
            }.value
            guard !Task.isCancelled, let self, self.imageGenerator === generator, !self.isPlaying,
                  let result else { return }
            self.lastLuma = result.luma
            if result.settings == self.settings {
                self.publish(result.frame)
            } else {
                self.render(result.luma)
            }
        }
    }

    private func refreshCurrentFrame() {
        if let lastLuma { render(lastLuma) }
    }

    /// UserDefaults writes are throttled to roughly twice per second while
    /// playing, with exact checkpoints at transport and lifecycle boundaries.
    private func savePlaybackPosition(force: Bool) {
        guard player != nil else { return }
        let checkpoint = max(0, min(durationMs, precisePositionMs))
        if !force, let lastPersistedPositionMs,
           abs(checkpoint - lastPersistedPositionMs) < 500 { return }
        defaults.set(checkpoint, forKey: Self.playbackPositionKey)
        lastPersistedPositionMs = checkpoint
    }

    private func render(_ luma: VideoFrameQuantizer.LumaImage) {
        publish(VideoFrameQuantizer.frame(from: luma, settings: settings))
    }

    private func publish(_ frame: PackedFrame) {
        previewFrame = frame
        guard output != nil, let playbackStreamID else { return }
        // Refresh static frames twice per second so the board's reported
        // stream position remains useful without sending every decoded frame.
        let positionDelta = lastSubmittedPositionMs.map { abs(precisePositionMs - $0) } ?? Int.max
        guard frame != lastSubmitted || positionDelta >= 1_000 else { return }
        lastSubmitted = frame
        lastSubmittedPositionMs = precisePositionMs
        sender?.submit(VideoSubmission(frame: frame,
                                       positionMs: precisePositionMs,
                                       streamID: playbackStreamID))
    }

    private func preparePlaybackStream(restoring: Bool) {
        guard let storedURL else { return }
        let file = storedURL.lastPathComponent
        if !restoring {
            let savedFile = defaults.string(forKey: Self.playbackFileKey)
            if savedFile != file || defaults.string(forKey: Self.playbackStreamKey) == nil {
                playbackStreamID = UUID().uuidString
            } else if playbackStreamID == nil {
                playbackStreamID = defaults.string(forKey: Self.playbackStreamKey)
            }
        }
        guard let playbackStreamID else { return }
        defaults.set(file, forKey: Self.playbackFileKey)
        defaults.set(playbackStreamID, forKey: Self.playbackStreamKey)
    }

    private func reportMissingOriginalStream() {
        errorMessage = NSLocalizedString("无法找到此视频的原始播放流", comment: "video recovery stream missing")
    }

    private func saveSettings() {
        defaults.set(settings.fit.rawValue, forKey: Self.fitKey)
        defaults.set(settings.mode.rawValue, forKey: Self.modeKey)
        defaults.set(settings.threshold, forKey: Self.thresholdKey)
        defaults.set(settings.autoThreshold, forKey: Self.autoThresholdKey)
        defaults.set(settings.invert, forKey: Self.invertKey)
        defaults.set(settings.mirror, forKey: Self.mirrorKey)
    }

    // MARK: Image conversion

    nonisolated private static func samplingSize(for size: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return CGSize(width: samplingEdge, height: samplingEdge) }
        let scale = min(1, samplingEdge / max(size.width, size.height))
        return CGSize(width: max(2, (size.width * scale).rounded()),
                      height: max(2, (size.height * scale).rounded()))
    }

    /// Rec. 709 luma from a BGRA buffer. Strides over the source when the
    /// output ignored the requested size, so cost stays bounded either way.
    nonisolated private static func luma(from buffer: CVPixelBuffer) -> VideoFrameQuantizer.LumaImage? {
        let state = RinaPerf.signposter.beginInterval("VideoLumaConvert")
        #if DEBUG || RINA_PERF_LOG
        let start = ContinuousClock.now
        #endif
        defer {
            RinaPerf.signposter.endInterval("VideoLumaConvert", state)
            #if DEBUG || RINA_PERF_LOG
            VideoFrameTiming.record(stage: "VideoLumaConvert", elapsed: ContinuousClock.now - start)
            #endif
        }
        let lockState = RinaPerf.signposter.beginInterval("VideoPixelLock")
        #if DEBUG || RINA_PERF_LOG
        let lockStart = ContinuousClock.now
        #endif
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              let base = CVPixelBufferGetBaseAddress(buffer) else {
            RinaPerf.signposter.endInterval("VideoPixelLock", lockState)
            return nil
        }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let stride = max(1, Int((Double(max(width, height)) / Double(samplingEdge)).rounded(.up)))
        let w = width / stride
        let h = height / stride
        RinaPerf.signposter.endInterval("VideoPixelLock", lockState)
        #if DEBUG || RINA_PERF_LOG
        VideoFrameTiming.record(stage: "VideoPixelLock", elapsed: ContinuousClock.now - lockStart)
        #endif
        guard w > 0, h > 0 else { return nil }
        let source = base.assumingMemoryBound(to: UInt8.self)
        var pixels = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = source + y * stride * bytesPerRow
            for x in 0..<w {
                let p = row + x * stride * 4
                let luma = (54 * Int(p[2]) + 183 * Int(p[1]) + 19 * Int(p[0])) >> 8
                pixels[y * w + x] = UInt8(min(255, luma))
            }
        }
        return VideoFrameQuantizer.LumaImage(width: w, height: h, pixels: pixels)
    }

    /// Apply the track's orientation to the small decoded image. Keeping the
    /// player on its native decode path avoids a video-compositor service for
    /// an app that consumes pixel buffers without an AVPlayerLayer.
    nonisolated static func orientedLuma(_ image: VideoFrameQuantizer.LumaImage,
                                        transform: CGAffineTransform) -> VideoFrameQuantizer.LumaImage? {
        let linear = CGAffineTransform(a: transform.a, b: transform.b,
                                       c: transform.c, d: transform.d, tx: 0, ty: 0)
        guard !linear.isIdentity else { return image }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height).applying(linear)
        let width = Int(bounds.width.rounded()), height = Int(bounds.height.rounded())
        guard width > 0, height > 0 else { return nil }
        let inverse = linear.inverted()
        var pixels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let source = CGPoint(x: bounds.minX + CGFloat(x) + 0.5,
                                     y: bounds.minY + CGFloat(y) + 0.5).applying(inverse)
                let sx = min(image.width - 1, max(0, Int(source.x.rounded(.down))))
                let sy = min(image.height - 1, max(0, Int(source.y.rounded(.down))))
                pixels[y * width + x] = image.pixels[sy * image.width + sx]
            }
        }
        return VideoFrameQuantizer.LumaImage(width: width, height: height, pixels: pixels)
    }

    nonisolated private static func luma(from image: CGImage) -> VideoFrameQuantizer.LumaImage? {
        let size = samplingSize(for: CGSize(width: image.width, height: image.height))
        let w = Int(size.width)
        let h = Int(size.height)
        var pixels = [UInt8](repeating: 0, count: w * h)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: w, height: h,
                                          bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? VideoFrameQuantizer.LumaImage(width: w, height: h, pixels: pixels) : nil
    }

    // MARK: Audio session

    private func activateSessionIfNeeded() async -> Bool {
        guard !Task.isCancelled else { return false }
        sessionActive = true
        do {
            try await PlaybackAudioSession.acquire(.video)
            guard !Task.isCancelled else { return false }
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            deactivateSessionIfNeeded()
            errorMessage = error.rinaUserMessage
            return false
        }
    }

    private func deactivateSessionIfNeeded() {
        guard sessionActive else { return }
        sessionActive = false
        PlaybackAudioSession.release(.video)
    }
}
