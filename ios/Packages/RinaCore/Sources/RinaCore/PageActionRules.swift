import Foundation

/// Why a page's main action (the notice's button, the page's own button)
/// cannot run now. Decided from plain flags so each page's reason can be
/// tested without its model; the page words it.
public enum PageActionBlock: Equatable, Sendable {
    /// Already running.
    case running
    case nothingToPlay
    case noVideo
    case loadingVideo
    case notConnected
    case starting
    case calibrating
    case noFaceLibrary

    /// 演出: needs a script and a song.
    public static func performance(isPlaying: Bool, canPlay: Bool) -> PageActionBlock? {
        if isPlaying { return .running }
        return canPlay ? nil : .nothingToPlay
    }

    /// 视频.
    public static func video(isPlaying: Bool, hasVideo: Bool, isLoading: Bool) -> PageActionBlock? {
        if isPlaying { return .running }
        if isLoading { return .loadingVideo }
        return hasVideo ? nil : .noVideo
    }

    /// 口型同步.
    public static func lipSync(isConnected: Bool, isRunning: Bool, isCalibrating: Bool, isStarting: Bool,
                               hasLibrary: Bool) -> PageActionBlock? {
        if isRunning { return .running }
        if !isConnected { return .notConnected }
        if isCalibrating { return .calibrating }
        if isStarting { return .starting }
        return hasLibrary ? nil : .noFaceLibrary
    }
}
