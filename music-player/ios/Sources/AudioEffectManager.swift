import Foundation
import AVFoundation

@MainActor
extension MusicPlaybackSession {
    func applyLoudnessNormalization(item: AVPlayerItem, loudnessDb: Double) {
        let gainDb = -loudnessDb
        let linearGain = Float(pow(10.0, gainDb / 20.0))
        let clampedGain = max(Float(pow(10.0, -15.0 / 20.0)), min(Float(pow(10.0, 3.0 / 20.0)), linearGain))

        let params = AVMutableAudioMixInputParameters()
        params.setVolume(clampedGain, at: .zero)
        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = [params]
        item.audioMix = audioMix
    }

    func refreshCurrentAudioNormalization() {
        guard let item = player.currentItem, let track = getCurrentTrack() else { return }
        guard config.audioNormalization,
              let loudnessDb = track.extra?.loudnessDb ?? currentStreamInfo?.loudnessDb else {
            item.audioMix = nil
            return
        }
        applyLoudnessNormalization(item: item, loudnessDb: loudnessDb)
    }
}
