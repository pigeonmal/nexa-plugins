import Foundation

@MainActor
enum LazyYoutubeMediaSource {
    static func resolve(trackId: String) async throws -> MusicResolvedTrackStream {
        guard let resolver = resolverInstance(), resolver.responds(to: NSSelectorFromString("resolveStream:completion:")) else {
            throw MusicPlayerError.playbackFailed(
                message: "Track URL is missing. Provide track.url or install dev.nexa.youtube-downloader to resolve '\(trackId)' by ID."
            )
        }
        return try await withCheckedThrowingContinuation { continuation in
            var didResume = false
            let completion: @convention(block) (
                String?, NSDictionary?, Bool, NSNumber?, NSNumber?, NSNumber?, Bool,
                String?, NSNumber?, String?, NSNumber?, String?
            ) -> Void = { streamURL, headers, isHLS, loudness, duration, chunkSize, isSABR, sabrConfig, itag, client, expires, error in
                guard !didResume else { return }
                didResume = true
                if let streamURL {
                    continuation.resume(returning: MusicResolvedTrackStream(
                        streamURL: streamURL,
                        headers: headers as? [String: String] ?? [:],
                        isHls: isHLS,
                        loudnessDb: loudness?.doubleValue,
                        durationSeconds: duration?.doubleValue,
                        rangeChunkSizeBytes: chunkSize?.int64Value ?? 0,
                        isSabr: isSABR,
                        sabrUstreamerConfig: sabrConfig,
                        itag: itag?.int32Value,
                        clientName: client,
                        streamExpiresInSeconds: expires?.int32Value
                    ))
                } else {
                    continuation.resume(throwing: MusicPlayerError.playbackFailed(message: error ?? "Unknown stream resolution error"))
                }
            }
            resolver.perform(NSSelectorFromString("resolveStream:completion:"), with: trackId as NSString, with: completion)
        }
    }

    private static func resolverInstance() -> NSObject? {
        guard let resolverClass = NSClassFromString("NexaYoutubeStreamResolver") as? NSObject.Type else { return nil }
        return resolverClass.init()
    }
}
