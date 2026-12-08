import Foundation
import AVFoundation
import MediaPlayer
#if canImport(UIKit)
import UIKit
#endif

@MainActor
extension MusicPlaybackSession {
    func setupAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            try session.setActive(true)
        } catch {
            // Audio session configuration warning
        }

        // Monitor volume changes
        volumeObservation = session.observe(\.outputVolume, options: [.new]) { [weak self] session, _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let vol = Double(session.outputVolume) * 100.0
                self.handleDeviceVolumeChanged(vol)
                self.onDeviceVolumeChanged?(vol <= 0.001, vol)
            }
        }
    }

    func handleDeviceVolumeChanged(_ volume: Double) {
        guard config.pauseOnMute else { return }
        if volume <= 0.001 {
            guard isPlaying else { return }
            wasPlayingBeforeDeviceMute = true
            isPausedByDeviceMute = true
            pauseForDeviceMute()
        } else if wasPlayingBeforeDeviceMute && isPausedByDeviceMute {
            wasPlayingBeforeDeviceMute = false
            isPausedByDeviceMute = false
            play()
        }
    }

    func pauseForDeviceMute() {
        player.pause()
        isPlaying = false
        onPlaybackStateChanged?(state, isPlaying)
        updateNowPlayingProgress()
    }

    func clearDeviceMuteResume() {
        wasPlayingBeforeDeviceMute = false
        isPausedByDeviceMute = false
    }

    func setupNotifications() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance()
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance()
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleItemDidPlayToEnd(_:)),
            name: .AVPlayerItemDidPlayToEndTime,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleItemFailedToPlayToEnd(_:)),
            name: .AVPlayerItemFailedToPlayToEndTime,
            object: nil
        )
    }

    @objc func handleAudioInterruption(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
            return
        }

        switch type {
        case .began:
            wasPlayingBeforeInterruption = isPlaying
            onAudioFocusChanged?("loss_transient")
            pause()
        case .ended:
            if let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt {
                let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
                if options.contains(.shouldResume) && wasPlayingBeforeInterruption {
                    onAudioFocusChanged?("gain")
                    play()
                } else {
                    onAudioFocusChanged?("loss")
                }
            }
            wasPlayingBeforeInterruption = false
        @unknown default:
            break
        }
    }

    @objc func handleRouteChange(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else {
            return
        }

        if reason == .oldDeviceUnavailable {
            // Headphones unplugged
            if config.pauseOnMute {
                pause()
            }
            onAudioFocusChanged?("loss_transient")
        }
    }
}
