import AVFoundation
import Foundation

// MARK: - NativeMusicPlaybackEngine

/// Audio playback backed by `AVPlayer` and streams resolved through `yt-dlp`.
///
/// The engine deliberately speaks the same command surface as the DRM WebView
/// player. `PlayerService` owns queue state, intents, metadata, and presentation;
/// this class only resolves and plays audio and reports transport observations.
@MainActor
final class NativeMusicPlaybackEngine: NSObject, MusicPlaybackTransport {
    private let client: YTDLPClient
    private let logger = DiagnosticsLogger.ytDlp

    private var player: AVPlayer?
    private var playerItem: AVPlayerItem?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?

    private var loadTask: Task<Void, Never>?
    private var loadGeneration: UInt64 = 0
    private var didRetryCurrentLoad = false
    private var pendingStartAt: TimeInterval?
    private var wantsPlayback = false
    private var autoplayBlocked = false
    private var didSignalEnd = false
    private var volume: Double = 1

    weak var playerService: PlayerService?

    var currentVideoId: String?
    private(set) var isDocumentNavigationInProgress = false
    private(set) var canRestartInPlace = true

    var isReady: Bool {
        true
    }

    init(client: YTDLPClient = .shared) {
        self.client = client
        super.init()
    }

    // MARK: - Transport

    func acceptsPlaybackRequest(
        videoId: String,
        strategy: SingletonPlayerWebView.VideoLoadStrategy
    ) -> Bool {
        guard self.playerItem != nil, videoId == self.currentVideoId else { return true }
        return strategy != .standard
    }

    func loadVideo(videoId: String) {
        self.loadVideo(videoId: videoId, strategy: .standard)
    }

    func loadVideo(videoId: String, strategy: SingletonPlayerWebView.VideoLoadStrategy) {
        if videoId == self.currentVideoId, let playerItem = self.playerItem, playerItem.status != .failed {
            switch strategy {
            case .standard:
                return
            case .preferInPlaceWhenSameVideoId:
                self.restartFromBeginning(autoplays: !self.autoplayBlocked)
                return
            case .preferRouterWhenSameVideoId, .forceFullPageWhenSameVideoId:
                break
            }
        }

        self.beginLoad(videoId: videoId, startAt: nil)
    }

    func play() {
        self.wantsPlayback = true
        self.autoplayBlocked = false
        self.didSignalEnd = false

        if let player, let playerItem, playerItem.status == .readyToPlay {
            if self.isAtEnd(player: player, item: playerItem) {
                player.seek(to: .zero)
            }
            player.play()
            return
        }

        guard self.loadTask == nil else { return }
        if let videoId = self.currentVideoId {
            self.beginLoad(videoId: videoId, startAt: self.pendingStartAt)
        } else if let trackVideoId = self.playerService?.currentTrack?.videoId {
            self.beginLoad(videoId: trackVideoId, startAt: self.pendingStartAt)
        }
    }

    func pause() {
        self.wantsPlayback = false
        self.player?.pause()
    }

    func setAutoplayBlocked(_ blocked: Bool) {
        self.autoplayBlocked = blocked
        if blocked {
            self.wantsPlayback = false
            self.player?.pause()
        }
    }

    func seek(to time: TimeInterval) {
        self.applySeek(to: time, pauses: false)
    }

    func seekAndPause(to time: TimeInterval) {
        self.applySeek(to: time, pauses: true)
    }

    func setVolume(_ volume: Double) {
        self.volume = max(0, min(1, volume))
        self.player?.volume = Float(self.volume)
    }

    func setNativePlaybackGeneration(_ generation: UInt64) {
        _ = generation
    }

    func currentPlaybackSnapshot() async -> SingletonPlayerWebView.PlaybackSnapshot? {
        guard let player = self.player,
              let item = self.playerItem,
              item.status == .readyToPlay,
              !self.didSignalEnd
        else {
            return nil
        }

        return SingletonPlayerWebView.PlaybackSnapshot(
            progress: player.currentTime().seconds,
            duration: self.playbackDuration(player: player, item: item),
            videoId: self.currentVideoId
        )
    }

    func cancelPendingPlayback() async {
        self.releasePlayer()
    }

    func tearDown() {
        self.releasePlayer()
    }

    private func releasePlayer() {
        self.cancelLoad()
        self.detachPlayer()
        self.player?.pause()
        self.player = nil
        self.playerItem = nil
        self.currentVideoId = nil
        self.pendingStartAt = nil
        self.didSignalEnd = false
        self.isDocumentNavigationInProgress = false
    }

    func restartInPlaceFromBeginning() {
        self.restartFromBeginning(autoplays: true)
    }

    func resumeReadyAdvertisementIfPresent() {
        // yt-dlp playback has no advertisements or preroll media.
    }

    func cancelQueueInjection() {
        // The native queue is owned entirely by PlayerService.
    }

    func injectNextSong(
        videoId: String,
        afterVideoId sourceVideoId: String,
        attemptGeneration: Int
    ) -> Bool {
        _ = videoId
        _ = sourceVideoId
        _ = attemptGeneration
        return false
    }

    func isRouterNavigationPending(for videoId: String) -> Bool {
        _ = videoId
        return false
    }

    func showAirPlayPicker(at screenPoint: CGPoint?) {
        _ = screenPoint
        // AVPlayer participates in system AirPlay routing (Control Center).
        self.logger.debug("AirPlay route picker uses system routing for native playback")
    }

    func rebuildForAuthDataStoreChange(usesCookieFreeDataStore: Bool) {
        _ = usesCookieFreeDataStore
    }

    func setMediaControlStyle(useNextPrev: Bool) {
        _ = useNextPrev
    }

    func setPlaybackAudioQuality(_ quality: SettingsManager.PlaybackAudioQuality) {
        _ = quality
    }

    func startLyricsPoll(lineRanges: [[String: Int]]) {
        _ = lineRanges
        // Native playback drives lyric lines directly from the playback clock in PlayerService.
    }

    func stopLyricsPoll() {
        // Native playback drives lyric lines directly from the playback clock in PlayerService.
    }

    // MARK: - Loading

    private func beginLoad(videoId: String, startAt: TimeInterval?, isRetry: Bool = false) {
        self.cancelLoad()
        self.detachPlayer()
        self.player?.pause()

        self.loadGeneration &+= 1
        let generation = self.loadGeneration
        self.currentVideoId = videoId
        self.pendingStartAt = startAt
        self.didSignalEnd = false
        self.didRetryCurrentLoad = isRetry
        self.wantsPlayback = !self.autoplayBlocked
        self.isDocumentNavigationInProgress = true

        self.loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let url = try await self.client.streamURL(for: videoId)
                guard !Task.isCancelled, self.loadGeneration == generation else { return }
                self.attachPlayerItem(url: url, videoId: videoId, startAt: startAt)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.loadGeneration == generation else { return }
                self.handleLoadFailure(error, videoId: videoId, startAt: startAt)
            }
        }
    }

    private func attachPlayerItem(url: URL, videoId: String, startAt: TimeInterval?) {
        let item = AVPlayerItem(url: url)
        let player = self.player ?? AVPlayer()
        let loadGeneration = self.loadGeneration
        player.automaticallyWaitsToMinimizeStalling = true
        player.replaceCurrentItem(with: item)
        player.volume = Float(self.volume)

        self.player = player
        self.playerItem = item
        self.isDocumentNavigationInProgress = false

        if let knownDuration = self.knownDuration(), knownDuration > 0 {
            // googlevideo MP4 streams can report a doubled duration through
            // AVFoundation even though they play at the correct rate. The track
            // metadata is authoritative and bounds both the clock and the end event.
            item.forwardPlaybackEndTime = CMTime(seconds: knownDuration, preferredTimescale: 600)
        }

        self.statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.handleItemStatus()
            }
        }
        self.timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.publishPlaybackState()
            }
        }
        self.endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handlePlaybackEnded(generation: loadGeneration)
            }
        }
        self.timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.publishPlaybackState()
            }
        }

        if let startAt, startAt > 0 {
            item.seek(to: CMTime(seconds: startAt, preferredTimescale: 600), completionHandler: nil)
        }
        self.logger.debug("Attached native playback item for \(videoId)")
    }

    private func handleItemStatus() {
        guard let item = self.playerItem else { return }

        switch item.status {
        case .readyToPlay:
            self.isDocumentNavigationInProgress = false
            if let pendingStartAt = self.pendingStartAt {
                self.pendingStartAt = nil
                item.seek(to: CMTime(seconds: pendingStartAt, preferredTimescale: 600), completionHandler: nil)
            }
            if self.wantsPlayback {
                self.player?.play()
            } else {
                self.player?.pause()
            }
            self.publishPlaybackState()
        case .failed:
            self.handleItemFailure(item.error)
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    private func handleItemFailure(_: Error?) {
        let videoId = self.currentVideoId
        self.logger.error("AVPlayer item failed for \(videoId ?? "unknown")")

        guard let videoId else { return }
        guard !self.didRetryCurrentLoad else {
            self.isDocumentNavigationInProgress = false
            self.playerService?.state = .error(YTDLPError.noStreamURL.localizedDescription)
            return
        }

        // A cached googlevideo URL can expire mid-session; resolve once more.
        self.didRetryCurrentLoad = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.client.invalidateStreamURL(for: videoId)
            let shouldPlay = self.wantsPlayback
            self.beginLoad(videoId: videoId, startAt: self.currentProgress(), isRetry: true)
            self.wantsPlayback = shouldPlay
        }
    }

    private func handleLoadFailure(_ error: Error, videoId: String, startAt: TimeInterval?) {
        self.isDocumentNavigationInProgress = false
        self.loadTask = nil

        guard !self.didRetryCurrentLoad else {
            self.logger.error("yt-dlp resolution failed for \(videoId)")
            self.playerService?.state = .error(
                (error as? YTDLPError)?.localizedDescription ?? YTDLPError.processFailed(status: -1).localizedDescription
            )
            return
        }

        self.didRetryCurrentLoad = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.client.invalidateStreamURL(for: videoId)
            let shouldPlay = self.wantsPlayback
            self.beginLoad(videoId: videoId, startAt: startAt, isRetry: true)
            self.wantsPlayback = shouldPlay
        }
    }

    // MARK: - Observation

    private func publishPlaybackState() {
        guard let player = self.player,
              let item = self.playerItem,
              item.status == .readyToPlay,
              !self.didSignalEnd
        else {
            return
        }

        let duration = self.playbackDuration(player: player, item: item)
        guard duration > 0 else { return }

        let forwardEnd = item.forwardPlaybackEndTime
        if !forwardEnd.isValid || forwardEnd == .indefinite || forwardEnd == .positiveInfinity,
           let known = self.knownDuration(),
           known > 0
        {
            item.forwardPlaybackEndTime = CMTime(seconds: known, preferredTimescale: 600)
        }

        let progress = player.currentTime().seconds
        guard progress.isFinite else { return }

        let isPlaying = self.wantsPlayback
            && (player.rate > 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate)

        self.playerService?.updatePlaybackState(
            isPlaying: isPlaying,
            progress: max(0, min(progress, duration)),
            duration: duration,
            observedVideoId: self.currentVideoId
        )
    }

    private func handlePlaybackEnded(generation: UInt64) {
        guard generation == self.loadGeneration, !self.didSignalEnd else { return }
        self.didSignalEnd = true

        let endedVideoId = self.currentVideoId
        let duration: TimeInterval = if let player = self.player, let item = self.playerItem {
            self.playbackDuration(player: player, item: item)
        } else {
            0
        }

        let endedDuration = duration > 0 ? duration : (self.playerService?.duration ?? 0)
        let endedProgress = endedDuration > 0 ? endedDuration : (self.playerService?.progress ?? 0)

        self.player?.pause()
        self.playerService?.updatePlaybackState(
            isPlaying: false,
            progress: endedProgress,
            duration: endedDuration,
            observedVideoId: endedVideoId
        )

        Task { @MainActor [weak self] in
            await self?.playerService?.handleTrackEnded(observedVideoId: endedVideoId)
        }
    }

    // MARK: - Helpers

    private func applySeek(to time: TimeInterval, pauses: Bool) {
        if pauses {
            self.wantsPlayback = false
            self.autoplayBlocked = true
        }
        self.didSignalEnd = false

        guard let player = self.player,
              let item = self.playerItem,
              item.status == .readyToPlay
        else {
            self.pendingStartAt = max(0, time)
            return
        }

        let clamped = max(0, min(time, self.playbackDuration(player: player, item: item)))
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        if pauses {
            player.pause()
        } else if self.wantsPlayback {
            player.play()
        }
    }

    private func restartFromBeginning(autoplays: Bool) {
        self.didSignalEnd = false
        self.wantsPlayback = autoplays

        guard let player = self.player, let item = self.playerItem, item.status == .readyToPlay else {
            guard let videoId = self.currentVideoId else { return }
            self.beginLoad(videoId: videoId, startAt: 0)
            return
        }

        player.seek(to: .zero)
        if autoplays {
            player.play()
        } else {
            player.pause()
        }
    }

    private func cancelLoad() {
        self.loadTask?.cancel()
        self.loadTask = nil
        self.loadGeneration &+= 1
    }

    private func detachPlayer() {
        if let timeObserver, let player {
            player.removeTimeObserver(timeObserver)
        }
        self.timeObserver = nil

        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        self.endObserver = nil
        self.statusObservation?.invalidate()
        self.statusObservation = nil
        self.timeControlObservation?.invalidate()
        self.timeControlObservation = nil
    }

    private func isAtEnd(player: AVPlayer, item: AVPlayerItem) -> Bool {
        let duration = self.playbackDuration(player: player, item: item)
        guard duration > 0 else { return false }
        return player.currentTime().seconds >= duration - 0.25
    }

    private func playbackDuration(player: AVPlayer, item: AVPlayerItem) -> TimeInterval {
        if let known = self.knownDuration(), known > 0 {
            return known
        }
        let itemDuration = item.duration.seconds
        if itemDuration.isFinite, itemDuration > 0 {
            return itemDuration
        }
        let observed = player.currentItem?.duration.seconds ?? 0
        if observed.isFinite, observed > 0 {
            return observed
        }
        return self.playerService?.duration ?? 0
    }

    private func knownDuration() -> TimeInterval? {
        if let duration = self.playerService?.currentTrack?.duration,
           duration.isFinite,
           duration > 0
        {
            return duration
        }
        if let duration = self.playerService?.duration, duration.isFinite, duration > 0 {
            return duration
        }
        return nil
    }

    private func currentProgress() -> TimeInterval {
        guard let player = self.player else { return self.pendingStartAt ?? 0 }
        let progress = player.currentTime().seconds
        return progress.isFinite ? progress : 0
    }
}
