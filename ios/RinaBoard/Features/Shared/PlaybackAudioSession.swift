import AVFoundation
import Foundation

/// All app audio-session and microphone lifecycle operations share one FIFO
/// queue: AVAudioSession activation can block, and must never block the UI.
enum AudioSessionWork {
    static let queue = DispatchQueue(label: "rina.audio-session", qos: .userInitiated)
}

/// Playback holders are accessed only on AudioSessionWork.queue.
enum PlaybackAudioSession {
    enum Holder: Hashable, Sendable {
        case performance, video
    }

    nonisolated(unsafe) private static var holders = Set<Holder>()

    /// Lip sync owns the microphone, and so the record category: switching
    /// to playback would stop its capture and end its output on boards the
    /// person is not looking at. Playback does not start over it.
    struct LipSyncRunning: LocalizedError {
        var errorDescription: String? {
            String(localized: "口型同步正在运行。请先停止口型同步，再开始播放。")
        }
    }

    @MainActor private static var microphoneUsers = Set<ObjectIdentifier>()
    @MainActor static var microphoneInUse: Bool { !microphoneUsers.isEmpty }

    @MainActor
    static func setMicrophone(_ user: AnyObject, inUse: Bool) {
        if inUse { microphoneUsers.insert(ObjectIdentifier(user)) } else { microphoneUsers.remove(ObjectIdentifier(user)) }
    }

    @MainActor
    static func acquire(_ holder: Holder) async throws {
        guard !microphoneInUse else { throw LipSyncRunning() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            AudioSessionWork.queue.async {
                do {
                    let session = AVAudioSession.sharedInstance()
                    try session.setCategory(.playback, mode: .default)
                    try session.setActive(true)
                    holders.insert(holder)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    static func release(_ holder: Holder) {
        AudioSessionWork.queue.async {
            guard holders.remove(holder) != nil, holders.isEmpty,
                  AVAudioSession.sharedInstance().category == .playback else { return }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}
