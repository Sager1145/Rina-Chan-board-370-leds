import Foundation
import Observation

/// State machine for the boot loader (see docs/BOOT_ANIMATION_SPEC.md).
///
/// It owns *when* each phase begins and nothing else: the overlay turns each
/// phase into Core Animation animations built from `BootTimeline`, so there
/// is exactly one clock, no per-frame sampling on the main thread, and no
/// per-property state to drift out of sync.
///
/// The outro is held until the app's launch loading has finished
/// (`markLoadingComplete`), so nothing is still loading when the loader goes
/// away. It never waits on the board.
///
/// The app's tabs are not mounted behind the breathing loader until launch
/// loading is done and the minimum display has passed (`allowsContentMount`);
/// the outro then waits for them to report they have drawn
/// (`markContentMounted`), so its reveal still opens onto the app. Until
/// then a rotation, fold or window resize lays out only the loader, so the
/// app answers the system's rotation at once and the loader turns with iOS's
/// own rotation animation. With the tabs mounted, their first layout at each
/// new size held the main thread for ≈0.4–0.6 s, and the system shows the
/// old frame stretched to the new screen until the app commits — the round
/// avatar became an ellipse.
@Observable
@MainActor
final class BootLoaderModel {
    enum Phase: Equatable {
        case idle
        /// Halo breathing since `since`, waiting for the first screen.
        case breathing(since: Date)
        /// P2…P5 running since `since`.
        case outro(since: Date)
        case done
    }

    private(set) var phase: Phase = .idle
    /// How many first-page cards the waterfall has revealed so far.
    private(set) var revealedCount = 0
    private(set) var revealsAllCards = false

    private(set) var reduceMotion = false
    /// False from P4b on: the overlay stops intercepting touches while the
    /// mask opens and stays inert until it is removed.
    private(set) var interceptsTouches = true
    /// Bumped by `replay()`; the overlay keys its stage view on it.
    private(set) var runID = 0
    /// The app's tabs may be mounted. Set once launch loading is done and the
    /// minimum display has passed, while the loader still breathes; stays
    /// true for good, including across `replay()`.
    private(set) var allowsContentMount = false
    /// The mounted tabs have appeared and drawn (`markContentMounted`).
    private(set) var contentMounted = false

    var isVisible: Bool { phase != .done }

    var breathPeriod: TimeInterval {
        reduceMotion ? BootTimeline.breathReduced : BootTimeline.breath
    }

    private var minimumDisplay: TimeInterval {
        #if DEBUG
        // Shared by the Debug slider and launch arguments, including iPad
        // hardware runs. Release always uses the normal minimum.
        return max(BootTimeline.minDisplay, min(300, UserDefaults.standard.double(forKey: "bootMinimumDisplay")))
        #else
        return BootTimeline.minDisplay
        #endif
    }

    private var sequence: Task<Void, Never>?
    private var waterfall: Task<Void, Never>?
    /// A finish requested before `start` (legacy `finishQueued`): the first
    /// screen's `onAppear` can run ahead of the root's.
    private var finishQueued = false
    /// Launch loading (drafts, fonts, libraries) has finished. Survives
    /// `replay()`: a replayed loader has nothing left to wait for.
    private(set) var loadingComplete = false
    /// A finish requested while loading was still running.
    private var finishAwaitingLoad = false
    private var loadTimeout: Task<Void, Never>?
    /// Card count of the last waterfall, so a replay can re-run it.
    private var waterfallCount = 3
    /// Longest the outro waits for the tabs to draw after allowing them to
    /// mount, so a stuck first page cannot strand the user behind the loader.
    static let maxContentMountWait: TimeInterval = 3.0

    func isCardRevealed(index: Int) -> Bool {
        revealsAllCards || revealedCount > index
    }

    // MARK: Lifecycle

    /// Idempotent: `onAppear` can fire more than once for the same root view.
    func start(reduceMotion: Bool) {
        guard phase == .idle else { return }
        self.reduceMotion = reduceMotion
        phase = .breathing(since: Date())

        // A load that hangs must not strand the user behind the loader.
        if !loadingComplete {
            loadTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(BootTimeline.maxLoadWait)) } catch { return }
                self?.markLoadingComplete()
            }
        }

        // Nothing behind the loader drives the finish any more (the tabs
        // mount with the outro), so ask for it now: `requestFinish` still
        // waits for launch loading, the minimum display and a near peak.
        finishQueued = false
        requestFinish()
    }

    /// Waterfall reveal of the first page's cards. Runs under the breathing
    /// loader as soon as the first page mounts; its reveal mask shows the
    /// result. Its trailing `requestFinish` is a no-op once a finish is under
    /// way.
    func beginWaterfall(count: Int) {
        guard waterfall == nil, count > 0 else { return }
        waterfallCount = count
        waterfall = Task { [weak self] in
            guard let self else { return }
            if self.reduceMotion {
                self.revealedCount = count
            } else {
                // The legacy loop sleeps after *every* item, the last one
                // included, before the settle (app.js:13906-13910).
                for index in 0..<count {
                    self.revealedCount = index + 1
                    do { try await Task.sleep(for: .seconds(BootTimeline.waterfallStagger)) }
                    catch { return }
                }
            }
            do { try await Task.sleep(for: .seconds(BootTimeline.waterfallSettle)) }
            catch { return }
            self.requestFinish()
        }
    }

    /// Aligns to the next halo-breath peak when it is near, then runs P2…P5.
    /// Idempotent.
    func requestFinish() {
        if phase == .idle {
            finishQueued = true
            return
        }
        guard case .breathing(let since) = phase, sequence == nil else { return }
        guard loadingComplete else {
            finishAwaitingLoad = true
            return
        }

        sequence = Task { [weak self] in
            guard let self else { return }
            let period = self.breathPeriod

            // Hold the loader for at least `minDisplay` so a fast launch does
            // not flash it.
            let minWait = max(0, minimumDisplay - Date().timeIntervalSince(since))
            if minWait > 0 {
                do { try await Task.sleep(for: .seconds(minWait)) } catch { return }
            }

            // Mount the tabs behind the still-breathing loader and wait for
            // them to draw: their build holds the main thread, but the breath
            // is a render-server animation and keeps going.
            self.allowsContentMount = true
            let mountDeadline = Date().addingTimeInterval(Self.maxContentMountWait)
            while !self.contentMounted, Date() < mountDeadline {
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }

            // Land the outro on a halo peak if one is near.
            let peakWait = BootTimeline.delayToHaloPeak(elapsed: Date().timeIntervalSince(since),
                                                        period: period)
            if peakWait > 0 {
                do { try await Task.sleep(for: .seconds(peakWait)) } catch { return }
            }

            self.phase = .outro(since: Date())
            do { try await Task.sleep(for: .seconds(BootTimeline.revealStart)) } catch { return }
            self.interceptsTouches = false
            do {
                try await Task.sleep(for: .seconds(BootTimeline.outroDuration - BootTimeline.revealStart))
            } catch { return }
            self.finish()
        }
    }

    /// The tabs have appeared and drawn; releases an outro waiting on them.
    /// Idempotent.
    func markContentMounted() {
        contentMounted = true
    }

    /// The app's launch loading is done; releases a finish that was waiting
    /// on it. Idempotent.
    func markLoadingComplete() {
        guard !loadingComplete else { return }
        loadingComplete = true
        loadTimeout?.cancel(); loadTimeout = nil
        if finishAwaitingLoad {
            finishAwaitingLoad = false
            requestFinish()
        }
    }

    /// Debug aid: run the whole loader again from P0 over whatever screen is
    /// showing. Anything still in flight is cancelled first.
    func replay() {
        sequence?.cancel(); sequence = nil
        waterfall?.cancel(); waterfall = nil
        finishQueued = false
        finishAwaitingLoad = false
        revealedCount = 0
        revealsAllCards = false
        interceptsTouches = true
        runID += 1
        phase = .idle
        start(reduceMotion: reduceMotion)
        beginWaterfall(count: waterfallCount)
    }

    private func finish() {
        guard phase != .done else { return }
        phase = .done
        revealsAllCards = true
    }

}
