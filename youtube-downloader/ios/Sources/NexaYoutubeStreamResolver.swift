import Foundation

@objc(NexaYoutubeStreamResolver)
@MainActor
public final class NexaYoutubeStreamResolver: NSObject {
    private static var authCookie: String?
    private static var authVisitorData: String?

    @objc(resolveStream:completion:)
    public func resolveStream(
        _ videoId: String,
        completion: @escaping (
            String?, NSDictionary?, Bool, NSNumber?, NSNumber?, NSNumber?, Bool,
            String?, NSNumber?, String?, NSNumber?, String?
        ) -> Void
    ) {
        Task { @MainActor in
            do {
                let playback = try await YoutubeExtractor.shared.extract(
                    videoId: videoId,
                    cookie: Self.authCookie,
                    forceVisitorData: Self.authVisitorData
                )
                let audio = playback.audioStream
                let headers = NSDictionary(dictionary: audio.requestHeaders)
                let loudness = audio.format.loudnessDb.map { NSNumber(value: $0) }
                let duration: NSNumber? = {
                    if let secStr = playback.videoDetails?.lengthSeconds, let d = Double(secStr) {
                        return NSNumber(value: d)
                    }
                    return nil
                }()
                completion(
                    audio.streamUrl,
                    headers,
                    audio.isHls,
                    loudness,
                    duration,
                    NSNumber(value: audio.rangeChunkSizeBytes),
                    audio.isSabr,
                    audio.sabrUstreamerConfig,
                    NSNumber(value: audio.format.itag),
                    playback.clientName,
                    NSNumber(value: playback.streamExpiresInSeconds),
                    nil
                )
            } catch {
                completion(nil, nil, false, nil, nil, nil, false, nil, nil, nil, nil, error.localizedDescription)
            }
        }
    }

    @objc(setAuth:)
    public func setAuth(_ auth: NSDictionary) {
        Self.authCookie = auth["cookie"] as? String
        Self.authVisitorData = auth["visitorData"] as? String
    }

    @objc(clearCache:)
    public func clearCache(_ options: NSDictionary) {
        YoutubeExtractor.shared.clearCachedPlayback(videoId: options["videoId"] as? String)
    }

    @objc(reportPlaybackFailure:)
    public func reportPlaybackFailure(_ failure: NSDictionary) {
        guard let videoId = failure["videoId"] as? String,
              let clientName = failure["clientName"] as? String else { return }
        YoutubeExtractor.shared.recordPlaybackFailure(
            videoId: videoId,
            clientName: clientName,
            cookie: failure["cookie"] as? String,
            visitorData: failure["visitorData"] as? String
        )
    }
}
