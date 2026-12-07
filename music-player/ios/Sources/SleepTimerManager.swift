import Foundation
import AVFoundation

@MainActor
extension MusicPlaybackSession {
    public func startSleepTimer(_ minutes: Double) {
        clearSleepTimer()
        guard minutes.isFinite, minutes > 0 else { return }
        let seconds = minutes * 60.0
        sleepTimerEndTime = Date().addingTimeInterval(seconds)
        sleepTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.pause()
                self.clearSleepTimer()
                self.onSleepTimerEnded?()
            }
        }
    }

    public func startSleepTimerAtTrackEnd() {
        clearSleepTimer()
        sleepTimerPauseAtTrackEnd = true
    }

    public func clearSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTimerEndTime = nil
        sleepTimerPauseAtTrackEnd = false
    }

    public func getSleepTimerStatus() -> SleepTimerStatus {
        let triggerTime = sleepTimerEndTime.map { $0.timeIntervalSince1970 * 1000.0 } ?? -1.0
        return SleepTimerStatus(
            isActive: isSleepTimerActive,
            triggerTime: triggerTime,
            pauseWhenSongEnd: sleepTimerPauseAtTrackEnd
        )
    }
}
