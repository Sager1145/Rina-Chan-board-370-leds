import AVFoundation
import CoreVideo
import Darwin
import XCTest
import RinaCore
@testable import RinaBoard

/// Coverage for perf PR-11 item 1: `positionMs` republishes at ~100 ms
/// granularity instead of every frame-loop tick, while every checkpoint,
/// restore and seek site keeps using the exact position
/// (`VideoPlayerModel.precisePositionMs`, exercised here through the
/// internal `applyExactPosition(_:)` seam extracted from `tick()`).
@MainActor
final class VideoProgressPublishingTests: XCTestCase {

    func testGeneratedFixtureDecodesWithPlainPlayer() async throws {
        let context = try Self.makeContext()
        defer { context.cleanUp() }
        let url = try await Self.makeVideo(at: context.root.appendingPathComponent("decode.mp4"))
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.play()
        defer { player.pause() }
        let deadline = Date().addingTimeInterval(5)
        while player.currentTime().seconds < 0.2, item.status != .failed, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNil(item.error)
        XCTAssertGreaterThan(player.currentTime().seconds, 0.1,
                             "fixture failed to decode: \(String(describing: item.error))")
    }

    func testFrameOrientationPreservesPortraitAndMirroredVideo() throws {
        let image = try XCTUnwrap(VideoFrameQuantizer.LumaImage(width: 3, height: 2,
                                                               pixels: [1, 2, 3, 4, 5, 6]))
        let portrait = try XCTUnwrap(VideoPlayerModel.orientedLuma(image,
            transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 2, ty: 0)))
        XCTAssertEqual(portrait.width, 2)
        XCTAssertEqual(portrait.height, 3)
        XCTAssertEqual(portrait.pixels, [4, 1, 5, 2, 6, 3])
        let mirror = try XCTUnwrap(VideoPlayerModel.orientedLuma(image,
            transform: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 3, ty: 0)))
        XCTAssertEqual(mirror.pixels, [3, 2, 1, 6, 5, 4])
        XCTAssertEqual(VideoPlayerModel.orientedLuma(image, transform: .identity), image)
    }

    func testPortraitStillUsesUprightSamplingBox() async throws {
        let context = try Self.makeContext()
        defer { context.cleanUp() }
        let transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 108, ty: 0)
        let url = try await Self.makeVideo(at: context.root.appendingPathComponent("portrait.mp4"),
                                           width: 192, height: 108, transform: transform)
        let model = context.makeModel()
        await model.importFile(from: url)
        XCTAssertTrue(model.hasVideo)
        // Inspect the actual installed AVFoundation adapter, rather than a
        // duplicate sampling-size formula or a test-only production setter.
        let generator = try XCTUnwrap(Mirror(reflecting: model).children.first {
            $0.label == "imageGenerator"
        }?.value as? AVAssetImageGenerator)
        XCTAssertEqual(generator.maximumSize, CGSize(width: 90, height: 160))
        // Decode with a separate adapter so the assertion does not race the
        // model's in-flight initial-preview request on the same generator.
        let decoder = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        decoder.appliesPreferredTrackTransform = generator.appliesPreferredTrackTransform
        decoder.maximumSize = generator.maximumSize
        let image = try await decoder.image(at: .zero).image
        // maximumSize is a bounding box; AVFoundation may round the fitted
        // dimension down by one pixel for the encoded clean aperture.
        XCTAssertTrue((89...90).contains(image.width))
        XCTAssertTrue((159...160).contains(image.height))
    }

    // MARK: Unmuting a running video

    /// The video plays on A alone; B, also in scope, shows a scroll.
    private func videoPlayingOnAlone(_ context: VideoProgressTestContext) async throws
        -> (rig: PeerOutputRig, model: VideoPlayerModel, a: BoardConnection, b: BoardConnection) {
        let rig = PeerOutputRig(defaults: context.defaults)
        for id in ["AAAA", "BBBB"] { await rig.connect(id) }
        let a = rig.connection("AAAA"), b = rig.connection("BBBB")
        _ = b.arbiter.request(.text, on: b, by: .user)
        let model = context.makeModel()
        await model.importFile(from: try await Self.makeVideo(at: context.root.appendingPathComponent("unmute.mp4")))
        XCTAssertTrue(model.hasVideo)
        try rig.target(["AAAA", "BBBB"], mode: .mirror)
        BoardOutputContext.$memberLimit.withValue([FakeBoardIdentity.uuid("AAAA")]) { model.play(connection: a) }
        await waitUntilTrue("the video never started") { model.isPlaying }
        return (rig, model, a, b)
    }

    func testUnmutingAVideoKeepsItsLeaseAndAsksNothingOfTheOtherBoardsInScope() async throws {
        let context = try Self.makeContext()
        defer { context.cleanUp() }
        let (rig, model, a, b) = try await videoPlayingOnAlone(context)
        defer { model.stop(); for id in ["AAAA", "BBBB"] { rig.connection(id).disconnect() } }
        let lease = a.output.session
        let bLease = b.output.session
        let sentToB = rig.transport("BBBB").receivedFrameBytes.count
        let commandsToB = rig.transport("BBBB").receivedCmdNames

        model.isMuted = false
        try? await Task.sleep(for: .milliseconds(500))

        XCTAssertTrue(model.isPlaying)
        XCTAssertEqual(a.output.session, lease, "unmuting restarts the audio, not the board output")
        XCTAssertEqual(b.output.session, bLease)
        XCTAssertEqual(b.output.source, .text)
        XCTAssertEqual(rig.transport("BBBB").receivedFrameBytes.count, sentToB)
        XCTAssertEqual(rig.transport("BBBB").receivedCmdNames, commandsToB)
        XCTAssertFalse(model.needsBoardResume)
    }

    /// The board dropped and came back without restoring the video, which
    /// plays on on the phone. Unmuting must not hide the confirmed resume
    /// button or leave the video holding an empty, finished output.
    func testUnmutingAfterTheBoardDroppedLeavesTheResumeButtonAndTouchesNoBoard() async throws {
        let context = try Self.makeContext()
        defer { context.cleanUp() }
        let (rig, model, a, b) = try await videoPlayingOnAlone(context)
        defer { model.stop(); for id in ["AAAA", "BBBB"] { rig.connection(id).disconnect() } }
        rig.drop("AAAA")
        await waitUntilTrue("the board output never ended with its link") { model.needsBoardResume }
        await rig.bringBack("AAAA")
        let bLease = b.output.session
        let sentToB = rig.transport("BBBB").receivedFrameBytes.count
        let commandsToB = rig.transport("BBBB").receivedCmdNames

        model.isMuted = false
        try? await Task.sleep(for: .milliseconds(500))

        XCTAssertTrue(model.isPlaying)
        XCTAssertTrue(model.needsBoardResume, "the confirmed resume button is still there")
        XCTAssertNil(a.output.source, "nothing took A again by itself")
        XCTAssertEqual(b.output.session, bLease)
        XCTAssertEqual(rig.transport("BBBB").receivedFrameBytes.count, sentToB)
        XCTAssertEqual(rig.transport("BBBB").receivedCmdNames, commandsToB)
    }

    /// M2 for a video, through the sync the app runs: it plays on A alone
    /// while the scope also holds B, which scrolls text. A drops and comes
    /// back; the sync that followed A restores the video on A, and B is sent
    /// nothing at all.
    func testAReconnectRestoresTheVideoOnItsOwnBoardsAndAsksNothingOfOthers() async throws {
        let context = try Self.makeContext()
        defer { context.cleanUp() }
        let tabMode = UserDefaults.standard.string(forKey: PerformanceTabMode.storageKey)
        UserDefaults.standard.set(PerformanceTabMode.video.rawValue, forKey: PerformanceTabMode.storageKey)
        defer { UserDefaults.standard.set(tabMode, forKey: PerformanceTabMode.storageKey) }
        let (rig, model, a, b) = try await videoPlayingOnAlone(context)
        defer { model.stop(); for id in ["AAAA", "BBBB"] { rig.connection(id).disconnect() } }
        let streamID = try XCTUnwrap(context.defaults.string(forKey: "videoPlaybackStreamID"))
        let deps = BoardSyncCoordinator.Dependencies(
            router: AppRouter(), boardStore: BoardStore(defaults: rig.defaults),
            editor: ControlViewModel(), textModel: TextViewModel(), lipSyncModel: LipSyncModel(),
            controlCenter: BoardControlCenterModel(), faceLibrary: FaceLibraryModel(),
            performance: PresetLiveModel(), video: model, scenePhase: { .active })
        deps.router.selectedTab = .presetLive
        let coordinator = BoardSyncCoordinator()
        let report = ["outputMode": "video", "outputStreamID": streamID, "playback": "idle"]
        rig.transport("AAAA").rendererFields = report
        func sync() async {
            await coordinator.synchronize(connection: a, deps: deps, draftsRestored: true,
                                          showControlCenter: .constant(false))
        }
        await sync()
        XCTAssertTrue(model.isPlaying, "a board reporting the video leaves it playing")
        let bLease = b.output.session
        let sentToB = rig.transport("BBBB").receivedFrameBytes.count
        let commandsToB = rig.transport("BBBB").receivedCmdNames.filter { !$0.hasPrefix("get_") }

        rig.drop("AAAA")
        await waitUntilTrue("the board output never ended with its link") { model.needsBoardResume }
        await sync()
        let wire = await rig.bringBack("AAAA")
        wire.rendererFields = report
        await sync()

        XCTAssertTrue(model.isPlaying)
        XCTAssertFalse(model.needsBoardResume, "the board output is back")
        XCTAssertEqual(a.output.source, .video, "A got the video back")
        XCTAssertEqual(b.output.session, bLease, "B was not touched")
        XCTAssertEqual(b.output.source, .text)
        XCTAssertEqual(rig.transport("BBBB").receivedFrameBytes.count, sentToB)
        XCTAssertEqual(rig.transport("BBBB").receivedCmdNames.filter { !$0.hasPrefix("get_") }, commandsToB)
    }

    // MARK: Coarse publishing (no player needed: `applyExactPosition` only
    // touches `precisePositionMs` / `positionMs`)

    func testTicksWithinOneBucketProduceNoObservableChange() {
        let model = VideoProgressPublishingTests.makeBareModel()
        XCTAssertEqual(model.positionMs, 0)

        for ms in [10, 30, 50, 70, 90] {
            model.applyExactPosition(ms)
            XCTAssertEqual(model.positionMs, 0, "tick at \(ms)ms is still inside the first bucket")
        }

        // Crossing the bucket boundary republishes exactly once.
        model.applyExactPosition(105)
        XCTAssertEqual(model.positionMs, 105)
    }

    /// A regression that republishes on every tick (instead of only when the
    /// position has drifted by `positionPublishStepMs`) would report far more
    /// than the two changes this sequence is designed to produce.
    func testTicksCrossingSeveralBucketsProduceExactChangeCount() {
        let model = VideoProgressPublishingTests.makeBareModel()
        let ticks = [10, 30, 50, 70, 90,      // bucket 0 — no change yet
                     105, 110, 120, 140, 160, 190, // one change at 105, then held
                     210, 220, 240, 260, 290,      // one change at 210, then held
                     295, 298]                     // still held: within 100ms of 210

        var changeCount = 0
        var lastPublished = model.positionMs
        var observedChanges: [Int] = []
        for ms in ticks {
            model.applyExactPosition(ms)
            if model.positionMs != lastPublished {
                changeCount += 1
                observedChanges.append(model.positionMs)
                lastPublished = model.positionMs
            }
        }

        XCTAssertEqual(changeCount, 2, "expected exactly two bucket crossings, saw \(observedChanges)")
        XCTAssertEqual(observedChanges, [105, 210])
    }

    func testHasPlaybackProgressTracksPublishedPosition() {
        let model = VideoProgressPublishingTests.makeBareModel()
        XCTAssertFalse(model.hasPlaybackProgress)

        model.applyExactPosition(150)
        XCTAssertTrue(model.hasPlaybackProgress)

        // stop() is a transport transition: it publishes 0 immediately
        // (bypassing the coarse filter), which must clear the flag.
        model.stop()
        XCTAssertEqual(model.positionMs, 0)
        XCTAssertFalse(model.hasPlaybackProgress)
    }

    // MARK: Transport transitions publish immediately, not through the
    // coarse filter

    func testSeekWithinCurrentBucketPublishesImmediately() async throws {
        let context = try VideoProgressPublishingTests.makeContext()
        defer { context.cleanUp() }
        let videoURL = try await VideoProgressPublishingTests.makeVideo(
            at: context.root.appendingPathComponent("seek.mp4"))
        let model = context.makeModel()
        await model.importFile(from: videoURL)
        XCTAssertTrue(model.hasVideo)

        // Simulate a sub-bucket tick: precise position moves, but the coarse
        // observable does not.
        model.applyExactPosition(30)
        XCTAssertEqual(model.positionMs, 0)

        // A user drag to a position inside that same bucket must still show
        // up right away — it must never look "stuck" because the coarse
        // per-tick filter swallowed it.
        model.seek(toMs: 45)
        XCTAssertEqual(model.positionMs, 45)
    }

    // MARK: Checkpoint exactness

    func testCheckpointAtPauseUsesExactPositionNotCoarseValue() async throws {
        let context = try VideoProgressPublishingTests.makeContext()
        defer { context.cleanUp() }
        let videoURL = try await VideoProgressPublishingTests.makeVideo(
            at: context.root.appendingPathComponent("pause.mp4"))
        let model = context.makeModel()
        await model.importFile(from: videoURL)

        // A tick inside the first bucket: precise position is 83ms, but the
        // published, 100ms-coarse `positionMs` is still 0.
        model.applyExactPosition(83)
        XCTAssertEqual(model.positionMs, 0)

        model.pause()

        // pause() is a transport transition: it must publish the exact
        // position immediately, not leave the observable sitting on
        // whatever the last coarse bucket happened to be.
        XCTAssertEqual(model.positionMs, 83, "pause must publish the exact position immediately")
        XCTAssertEqual(context.defaults.integer(forKey: "videoPlaybackPositionMs"), 83,
                       "the persisted checkpoint must be the exact position, not the coarse one")
    }

    /// A pause reachable shortly after a start — e.g. `tick()`'s stall
    /// detector — can land inside the very first (sub-100ms) bucket, where
    /// the coarse `positionMs` has never moved off 0. That must not read as
    /// "nothing to resume": the published position and `hasPlaybackProgress`
    /// must reflect the exact paused position right away.
    func testPauseInsideFirstBucketPublishesExactPositionAndShowsProgress() async throws {
        let context = try VideoProgressPublishingTests.makeContext()
        defer { context.cleanUp() }
        let videoURL = try await VideoProgressPublishingTests.makeVideo(
            at: context.root.appendingPathComponent("pause-first-bucket.mp4"))
        let model = context.makeModel()
        await model.importFile(from: videoURL)

        model.applyExactPosition(60)
        XCTAssertEqual(model.positionMs, 0)
        XCTAssertFalse(model.hasPlaybackProgress)

        model.pause()

        XCTAssertEqual(model.positionMs, 60)
        XCTAssertTrue(model.hasPlaybackProgress,
                      "a paused position inside the first bucket must still show as resumable progress")
        XCTAssertEqual(context.defaults.integer(forKey: "videoPlaybackPositionMs"), 60)
    }

    func testCheckpointAtDisconnectUsesExactPosition() async throws {
        let context = try VideoProgressPublishingTests.makeContext()
        defer { context.cleanUp() }
        let videoURL = try await VideoProgressPublishingTests.makeVideo(
            at: context.root.appendingPathComponent("disconnect.mp4"))
        let model = context.makeModel()
        await model.importFile(from: videoURL)

        model.applyExactPosition(37)
        XCTAssertEqual(model.positionMs, 0)

        // What the model does when its boards' links drop: local playback
        // state is untouched, only the board output and its checkpoint are
        // dropped. `suspendBoardOutput` is a second transport-transition
        // site (alongside `pause()`) and must publish immediately too.
        model.suspendBoardOutput()

        XCTAssertEqual(model.positionMs, 37)
        XCTAssertEqual(context.defaults.integer(forKey: "videoPlaybackPositionMs"), 37)
    }

    /// The one place a coarse value could otherwise escape the app: the
    /// board-reported stream position sent with every frame. A regression
    /// that reverted `publish()` to read the throttled `positionMs` instead
    /// of `precisePositionMs` would round this down to 0.
    func testBoardSendReasonUsesExactPosition() async throws {
        let context = try VideoProgressPublishingTests.makeContext()
        defer { context.cleanUp() }
        let videoURL = try await VideoProgressPublishingTests.makeVideo(
            at: context.root.appendingPathComponent("reason.mp4"))
        let model = context.makeModel()
        await model.importFile(from: videoURL)

        let connection = BoardConnection()
        let transport = FakeRinaTransport()
        let connected = await connection.connect(using: transport)
        XCTAssertTrue(connected)
        defer { connection.disconnect() }

        // Reaches the same "actively sending" state `startPlayback()` does,
        // without racing a real `AVPlayer`'s frame-decode timing.
        model.beginBoardOutputForTesting(connection: connection)
        model.applyExactPosition(83)
        XCTAssertEqual(model.positionMs, 0, "still inside the first bucket")
        model.publishFrameForTesting(PackedFrame())

        try await transport.waitForSent(type: .setFrame, count: 1)
        let frame = try XCTUnwrap(transport.lastSent(type: .setFrame))
        let reason = try VideoProgressPublishingTests.reasonString(from: frame)
        XCTAssertTrue(reason.hasSuffix(":83"), "reason was \(reason)")
    }

    func testCheckpointAtStopIsExactlyZero() async throws {
        let context = try VideoProgressPublishingTests.makeContext()
        defer { context.cleanUp() }
        let videoURL = try await VideoProgressPublishingTests.makeVideo(
            at: context.root.appendingPathComponent("stop.mp4"))
        let model = context.makeModel()
        await model.importFile(from: videoURL)

        model.applyExactPosition(650)
        XCTAssertEqual(model.positionMs, 650)

        model.stop()

        XCTAssertEqual(model.positionMs, 0)
        XCTAssertEqual(context.defaults.integer(forKey: "videoPlaybackPositionMs"), 0)
    }

    /// End-to-end: a short, non-looping video is actually played to
    /// completion, and `playbackReachedEnd()` must checkpoint the exact
    /// duration rather than whatever the coarse observable last happened to
    /// hold.
    func testCheckpointAtEndOfPlaybackIsExactDuration() async throws {
        let context = try VideoProgressPublishingTests.makeContext()
        defer { context.cleanUp() }
        context.defaults.set(false, forKey: "videoLoops")
        let videoURL = try await VideoProgressPublishingTests.makeVideo(
            at: context.root.appendingPathComponent("end.mp4"))
        let model = context.makeModel()
        await model.importFile(from: videoURL)
        let durationMs = model.durationMs
        XCTAssertGreaterThan(durationMs, 0)

        let connection = BoardConnection()
        defer { connection.disconnect() }
        model.play(connection: connection)

        // Wait for the async `startPlayback()` to actually flip `isPlaying`
        // before polling for completion. A decoder failure or premature pause
        // fails the final exact-duration assertions without restarting it.
        let startDeadline = Date().addingTimeInterval(2)
        while !model.isPlaying, Date() < startDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(model.isPlaying, "playback did not start")

        let deadline = Date().addingTimeInterval(10)
        while model.isPlaying, model.positionMs < durationMs, Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }

        XCTAssertFalse(model.isPlaying, "playback should have reached the end")
        XCTAssertEqual(model.positionMs, durationMs)
        XCTAssertEqual(context.defaults.integer(forKey: "videoPlaybackPositionMs"), durationMs)
    }

    // MARK: Fixtures

    /// Decodes the `reason` string `BoardConnection.setFrame` packs into a
    /// `setFrame` payload as `[playback byte][reason length][reason bytes][frame bytes]`.
    private static func reasonString(from frame: RinaLinkFrame) throws -> String {
        let payload = [UInt8](frame.payload)
        guard payload.count >= 2 else {
            throw CocoaError(.coderReadCorrupt)
        }
        let length = Int(payload[1])
        guard payload.count >= 2 + length else {
            throw CocoaError(.coderReadCorrupt)
        }
        return String(decoding: payload[2..<(2 + length)], as: UTF8.self)
    }

    private static func makeBareModel() -> VideoPlayerModel {
        let identifier = UUID().uuidString
        let suiteName = "RinaBoard.VideoProgress.Bare.\(identifier)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defaults.set(true, forKey: "videoMuted")
        let store = PresetLiveFileStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("RinaBoard-VideoProgress-Bare-\(identifier)", isDirectory: true))
        return VideoPlayerModel(defaults: defaults, store: store)
    }

    private static func makeContext() throws -> VideoProgressTestContext {
        let identifier = UUID().uuidString
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("RinaBoard-VideoProgress-\(identifier)", isDirectory: true)
        let stored = root.appendingPathComponent("Stored", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suiteName = "RinaBoard.VideoProgress.\(identifier)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        // No test audio session is needed; only the video clock and frames
        // participate in these publishing/checkpoint assertions.
        defaults.set(true, forKey: "videoMuted")
        return VideoProgressTestContext(root: root,
                                        suiteName: suiteName,
                                        defaults: defaults,
                                        store: PresetLiveFileStore(directory: stored))
    }

    /// Short, silent, solid-color video: enough for `AVPlayerItemVideoOutput`
    /// to have a video track and a real duration, without needing anything
    /// about the decoded picture itself.
    private static func makeVideo(at url: URL, width: Int = 64, height: Int = 64,
                                  transform: CGAffineTransform = .identity) async throws -> URL {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        input.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        XCTAssertTrue(writer.canAdd(input))
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        // 60 frames @ 30fps = 2.0s: short enough to actually finish in a test.
        for index in 0..<60 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(1))
            }
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
            XCTAssertEqual(status, kCVReturnSuccess)
            let pixelBuffer = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
                memset(base, index.isMultiple(of: 2) ? 0x10 : 0xE0,
                       CVPixelBufferGetDataSize(pixelBuffer))
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            XCTAssertTrue(adaptor.append(pixelBuffer,
                                         withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30)))
        }

        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
        return url
    }
}

private struct VideoProgressTestContext {
    let root: URL
    let suiteName: String
    let defaults: UserDefaults
    let store: PresetLiveFileStore

    @MainActor
    func makeModel() -> VideoPlayerModel {
        VideoPlayerModel(defaults: defaults, store: store)
    }

    func cleanUp() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }
}
