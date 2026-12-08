import Foundation
import AVFoundation
import MediaToolbox

@MainActor
extension MusicPlaybackSession {
    func refreshCurrentAudioNormalization() {
        guard let item = player.currentItem, let track = getCurrentTrack() else { return }
        configureAudioEffects(item: item, track: track)
    }

    func configureAudioEffects(item: AVPlayerItem, track: TrackMetadata) {
        audioEffectsGeneration &+= 1
        let generation = audioEffectsGeneration
        silenceSkipAudioTap = nil
        let shouldSkipSilence = config.skipSilence
        let loudnessDb = config.audioNormalization
            ? track.extra?.loudnessDb ?? currentStreamInfo?.loudnessDb
            : nil

        guard shouldSkipSilence || loudnessDb != nil else {
            item.audioMix = nil
            silenceSkipAudioTap = nil
            return
        }

        Task { [weak self, weak item] in
            guard let self, let item,
                  let audioTrack = try? await item.asset.loadTracks(withMediaType: .audio).first,
                  self.audioEffectsGeneration == generation,
                  self.player.currentItem === item else { return }

            let parameters = AVMutableAudioMixInputParameters(track: audioTrack)
            if let loudnessDb {
                let gainDb = -loudnessDb
                let linearGain = Float(pow(10.0, gainDb / 20.0))
                let clampedGain = max(
                    Float(pow(10.0, -15.0 / 20.0)),
                    min(Float(pow(10.0, 3.0 / 20.0)), linearGain)
                )
                parameters.setVolume(clampedGain, at: .zero)
            }

            if shouldSkipSilence {
                let detector = SilenceSkipAudioTap()
                if let tap = SilenceSkipAudioTap.makeTap(for: detector) {
                    parameters.audioTapProcessor = tap
                    self.silenceSkipAudioTap = detector
                } else {
                    self.silenceSkipAudioTap = nil
                }
            } else {
                self.silenceSkipAudioTap = nil
            }

            let audioMix = AVMutableAudioMix()
            audioMix.inputParameters = [parameters]
            item.audioMix = audioMix
        }
    }
}
