import Foundation
import AVFoundation
import MediaPlayer

@MainActor
extension MusicPlaybackSession {
    @objc func handleItemDidPlayToEnd(_ notification: Notification) {
        if sleepTimerPauseAtTrackEnd {
            sleepTimerPauseAtTrackEnd = false
            pause()
            onSleepTimerEnded?()
            return
        }

        switch repeatMode {
        case .one:
            seek(0)
            play()
        case .all:
            if hasNextMediaItem() {
                skipToNext()
            } else if !queue.isEmpty {
                skipToTrack(0)
            } else {
                state = .ended
                isPlaying = false
                onEnded?()
            }
        case .off:
            if hasNextMediaItem() {
                skipToNext()
            } else {
                state = .ended
                isPlaying = false
                onEnded?()
            }
        }
    }

    @objc func handleItemFailedToPlayToEnd(_ notification: Notification) {
        guard let item = notification.object as? AVPlayerItem, item === player.currentItem else { return }
        let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            ?? MusicPlayerError.playbackFailed(message: "Playback failed")
        errorManager.handle(error)
    }

    public func prepare(_ urlString: String) async throws(MusicPlayerError) {
        guard let url = URL(string: urlString) else {
            throw MusicPlayerError.invalidUrl
        }
        resolutionGeneration &+= 1
        currentStreamInfo = nil
        player.pause()
        isPlaying = false
        let track = TrackMetadata(
            id: urlString,
            title: "",
            artistsString: "",
            album: nil,
            artworkUri: "",
            url: urlString,
            extra: nil
        )
        queue = [track]
        originalQueue = [track]
        currentIndex = 0
        repeatMode = .off
        isShuffled = false
        currentTime = 0
        duration = 0
        bufferedTime = 0
        let stream = MusicResolvedTrackStream(
            streamURL: urlString,
            isHls: url.pathExtension.lowercased() == "m3u8"
        )
        replaceCurrentItem(with: url, track: track, stream: stream)
        notifyQueueChanged()
        state = .buffering
    }

    public func play() {
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
        if playbackSpeed != 1.0 {
            player.rate = Float(playbackSpeed)
        }
        isPlaying = true
        if state == .ready || state == .buffering {
            onPlaybackStateChanged?(state, isPlaying)
        }
        updateNowPlayingInfo()
    }

    public func pause() {
        player.pause()
        isPlaying = false
        onPlaybackStateChanged?(state, isPlaying)
        updateNowPlayingProgress()
    }

    public func seek(_ positionSeconds: Double) {
        let safePosition = positionSeconds.isFinite ? max(0.0, positionSeconds) : 0.0
        let time = CMTime(seconds: safePosition, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = safePosition
        updateNowPlayingProgress()
    }

    public func seekTo(_ positionMs: Double, _ autoPlay: Bool) {
        seek(positionMs / 1000.0)
        if autoPlay {
            play()
        }
    }

    public func hasNextMediaItem() -> Bool {
        return currentIndex + 1 < queue.count
    }

    public func hasPreviousMediaItem() -> Bool {
        return currentIndex > 0
    }

    public func skipToNext() {
        if hasNextMediaItem() {
            skipToTrack(currentIndex + 1)
        } else if repeatMode == .all && !queue.isEmpty {
            skipToTrack(0)
        }
    }

    public func skipToPrevious() {
        if currentTime > 3.0 {
            seek(0)
        } else if hasPreviousMediaItem() {
            skipToTrack(currentIndex - 1)
        } else if repeatMode == .all && !queue.isEmpty {
            skipToTrack(Int32(queue.count - 1))
        } else {
            seek(0)
        }
    }

    public func skipToTrack(_ index: Int32) {
        guard index >= 0 && index < queue.count else { return }
        currentIndex = index
        currentTime = 0
        duration = 0
        bufferedTime = 0
        let track = queue[Int(index)]
        loadAndPlayTrack(track)
        notifyQueueChanged()
    }

    func loadAndPlayTrack(_ track: TrackMetadata, autoplay: Bool? = nil, isRetry: Bool = false) {
        let shouldAutoplay = autoplay ?? isPlaying
        resolutionGeneration &+= 1
        let generation = resolutionGeneration
        currentStreamInfo = nil
        if !isRetry {
            pendingRetryPosition = nil
            errorManager.resetRetry()
        }
        state = .buffering

        // Check if track is downloaded locally
        if let localPath = MusicDownloader.shared.getDownloadedTrackPath(track.id) {
            let localUrl = URL(fileURLWithPath: localPath)
            playItemWithUrl(localUrl, track: track, autoplay: shouldAutoplay)
            return
        }

        // Check if track has direct URL
        if let urlStr = track.url,
           let url = URL(string: urlStr),
           !urlStr.isEmpty,
           !requiresYoutubeResolution(url) {
            playItemWithUrl(url, track: track, autoplay: shouldAutoplay)
            return
        }

        // Dynamic track resolution (via optional bridge/resolver)
        Task {
            do {
                let streamInfo = try await MusicPlayerBridge.shared.resolve(trackId: track.id)
                guard generation == self.resolutionGeneration,
                      self.getCurrentTrack()?.id == track.id else { return }
                guard let url = URL(string: streamInfo.streamURL) else {
                    throw MusicPlayerError.invalidUrl
                }
                self.currentStreamInfo = streamInfo
                self.playItemWithUrl(url, track: track, stream: streamInfo, autoplay: shouldAutoplay)
            } catch {
                guard generation == self.resolutionGeneration,
                      self.getCurrentTrack()?.id == track.id else { return }
                self.errorManager.handle(error)
            }
        }
    }

    func retryCurrentTrack(trackId: String, position: Double, autoplay: Bool) {
        guard getCurrentTrack()?.id == trackId, let track = getCurrentTrack() else { return }
        pendingRetryPosition = max(0, position)
        loadAndPlayTrack(track, autoplay: autoplay, isRetry: true)
    }

    func prefetchUpcomingTrack() {
        let nextIndex: Int32
        if hasNextMediaItem() {
            nextIndex = currentIndex + 1
        } else if repeatMode == .all && !queue.isEmpty {
            nextIndex = 0
        } else {
            return
        }
        let nextTrack = queue[Int(nextIndex)]
        guard MusicDownloader.shared.getDownloadedTrackPath(nextTrack.id) == nil else { return }
        MusicPlayerBridge.shared.prefetch(trackId: nextTrack.id)
    }

    func requiresYoutubeResolution(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com")
            || host == "googlevideo.com" || host.hasSuffix(".googlevideo.com")
    }

    func playItemWithUrl(
        _ url: URL,
        track: TrackMetadata,
        stream: MusicResolvedTrackStream? = nil,
        autoplay: Bool
    ) {
        let item = makePlayerItem(url: url, track: track, stream: stream)
        observeItem(item)
        player.replaceCurrentItem(with: item)

        if autoplay {
            play()
        } else {
            player.pause()
            isPlaying = false
        }

        updateNowPlayingInfo()
    }

    func replaceCurrentItem(
        with url: URL,
        track: TrackMetadata,
        stream: MusicResolvedTrackStream?
    ) {
        let item = makePlayerItem(url: url, track: track, stream: stream)
        observeItem(item)
        player.replaceCurrentItem(with: item)
    }

    func makePlayerItem(
        url: URL,
        track: TrackMetadata,
        stream: MusicResolvedTrackStream?
    ) -> AVPlayerItem {
        resourceLoader?.cancelAll()
        resourceLoader = nil

        let asset: AVURLAsset
        if url.isFileURL {
            asset = AVURLAsset(url: url)
        } else {
            let loader = AudioURLSessionResourceLoader(
                headers: stream?.headers ?? [:],
                isHLS: stream?.isHls ?? (url.pathExtension.lowercased() == "m3u8"),
                chunkSizeBytes: stream?.rangeChunkSizeBytes ?? 0
            )
            if let proxyURL = loader.proxyURL(for: url) {
                asset = AVURLAsset(url: proxyURL)
                asset.resourceLoader.setDelegate(loader, queue: .main)
                resourceLoader = loader
            } else {
                asset = AVURLAsset(url: url)
            }
        }

        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 30.0
        item.canUseNetworkResourcesForLiveStreamingWhilePaused = false

        // Audio normalization if configured
        if config.audioNormalization,
           let loudnessDb = track.extra?.loudnessDb ?? stream?.loudnessDb {
            applyLoudnessNormalization(item: item, loudnessDb: loudnessDb)
        }
        return item
    }

    func observeItem(_ item: AVPlayerItem) {
        currentItemObservers.removeAll()

        let statusObs = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                switch item.status {
                case .readyToPlay:
                    self.state = .ready
                    self.errorManager.resetRetry()
                    let d = item.duration.seconds
                    self.duration = d.isFinite ? d : 0.0
                    if let retryPosition = self.pendingRetryPosition {
                        self.pendingRetryPosition = nil
                        self.seek(retryPosition)
                    }
                    self.notifyTrackChanged(self.getCurrentTrack())
                    self.updateNowPlayingInfo()
                    if self.isPlaying { self.prefetchUpcomingTrack() }
                case .failed:
                    self.state = .idle
                    self.errorManager.handle(item.error ?? MusicPlayerError.playbackFailed(message: "Playback failed"))
                default:
                    break
                }
            }
        }
        currentItemObservers.append(statusObs)
    }

    public func dispose() {
        clearSleepTimer()
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        currentItemObservers.removeAll()
        volumeObservation?.invalidate()
        NotificationCenter.default.removeObserver(self)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
}
