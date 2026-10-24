import CoreGraphics
import Foundation

// MARK: - MusicPlaybackTransport

/// Command surface `PlayerService` uses to control the active music player.
///
/// The DRM WebView and the native yt-dlp/`AVPlayer` backend both conform, so the
/// player, queue, now-playing, lyrics, scrobbling, and UI layers stay unchanged.
@MainActor
protocol MusicPlaybackTransport: AnyObject {
    var currentVideoId: String? { get set }
    var isReady: Bool { get }
    var canRestartInPlace: Bool { get }
    var isDocumentNavigationInProgress: Bool { get }

    func acceptsPlaybackRequest(
        videoId: String,
        strategy: SingletonPlayerWebView.VideoLoadStrategy
    ) -> Bool
    func loadVideo(videoId: String)
    func loadVideo(videoId: String, strategy: SingletonPlayerWebView.VideoLoadStrategy)
    func play()
    func pause()
    func setAutoplayBlocked(_ blocked: Bool)
    func seek(to time: TimeInterval)
    func seekAndPause(to time: TimeInterval)
    func setVolume(_ volume: Double)
    func setNativePlaybackGeneration(_ generation: UInt64)
    func currentPlaybackSnapshot() async -> SingletonPlayerWebView.PlaybackSnapshot?
    func cancelPendingPlayback() async
    func tearDown()
    func restartInPlaceFromBeginning()
    func resumeReadyAdvertisementIfPresent()
    func cancelQueueInjection()
    func injectNextSong(
        videoId: String,
        afterVideoId sourceVideoId: String,
        attemptGeneration: Int
    ) -> Bool
    func isRouterNavigationPending(for videoId: String) -> Bool
    func showAirPlayPicker(at screenPoint: CGPoint?)
    func rebuildForAuthDataStoreChange(usesCookieFreeDataStore: Bool)
    func setMediaControlStyle(useNextPrev: Bool)
    func setPlaybackAudioQuality(_ quality: SettingsManager.PlaybackAudioQuality)
    func startLyricsPoll(lineRanges: [[String: Int]])
    func stopLyricsPoll()
}

// MARK: - SingletonPlayerWebView + MusicPlaybackTransport

extension SingletonPlayerWebView: MusicPlaybackTransport {
    var isReady: Bool {
        self.webView != nil
    }

    func loadVideo(videoId: String) {
        self.loadVideo(videoId: videoId, strategy: .standard)
    }
}
