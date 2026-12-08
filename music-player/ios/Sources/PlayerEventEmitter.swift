import Foundation
import AVFoundation

@MainActor
extension MusicPlaybackSession {
    func setupTimeObserver() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.currentTime = time.seconds.isFinite ? time.seconds : 0.0

                if self.config.skipSilence, self.isPlaying,
                   let skipTarget = self.silenceSkipAudioTap?.skipTarget(currentTime: self.currentTime) {
                    self.currentTime = skipTarget
                    self.player.seek(
                        to: CMTime(seconds: skipTarget, preferredTimescale: 600),
                        toleranceBefore: .zero,
                        toleranceAfter: .zero
                    )
                }

                if let currentItem = self.player.currentItem {
                    let d = currentItem.duration.seconds
                    self.duration = d.isFinite ? d : 0.0

                    if let timeRange = currentItem.loadedTimeRanges.first?.timeRangeValue {
                        let buffered = CMTimeGetSeconds(CMTimeAdd(timeRange.start, timeRange.duration))
                        self.bufferedTime = buffered.isFinite ? buffered : 0.0
                    }
                }

                self.onProgressChanged?(
                    self.currentTime * 1000.0,
                    self.duration * 1000.0,
                    self.bufferedTime * 1000.0
                )
            }
        }
    }

    func notifyQueueChanged() {
        onQueueChanged?(Double(queue.count), Double(currentIndex))
    }

    func notifyTrackChanged(_ track: TrackMetadata?) {
        onTrackChanged?(track, duration * 1000.0, currentTime * 1000.0)
    }

    func reportPlaybackError(code: Double, message: String, errorCount: Double, trackId: String?) {
        onPlaybackError?(code, message, errorCount, trackId)
    }
}
