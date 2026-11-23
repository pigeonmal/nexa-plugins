import Foundation

@objc(NexaYoutubeStreamResolver)
public final class NexaYoutubeStreamResolver: NSObject {
    @objc public static func resolveStream(
        videoId: String,
        completion: @escaping (String?, NSDictionary?, Bool, NSNumber?, NSNumber?, String?) -> Void
    ) {
        Task { @MainActor in
            do {
                let playback = try await YoutubeExtractor.shared.extract(videoId: videoId)
                let audio = playback.audioStream
                let headers = NSDictionary(dictionary: audio.requestHeaders)
                let loudness = audio.format.loudnessDb.map { NSNumber(value: $0) }
                let duration: NSNumber? = {
                    if let secStr = playback.videoDetails?.lengthSeconds, let d = Double(secStr) {
                        return NSNumber(value: d)
                    }
                    return nil
                }()
                completion(audio.streamUrl, headers, audio.isHls, loudness, duration, nil)
            } catch {
                completion(nil, nil, false, nil, nil, error.localizedDescription)
            }
        }
    }

    @objc public static func setAuth(cookie: String?, visitorData: String?) {
        // Auth is passed dynamically during extraction if needed
    }
}
