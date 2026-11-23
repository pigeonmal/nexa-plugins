import Foundation

@MainActor
public final class YoutubeExtractor {
    public static let shared = YoutubeExtractor()

    private struct CachedPlayback {
        let data: PlaybackData
        let expiresAt: Date
    }

    private struct PlaybackCacheKey: Hashable {
        let videoId: String
        let playlistId: String?
        let audioQuality: AudioQuality
        let videoQuality: VideoQuality?
        let cookie: String?
        let visitorData: String?
        let authenticatedOnly: Bool
    }

    private var playbackCache: [PlaybackCacheKey: CachedPlayback] = [:]
    private var failedClients: [String: Date] = [:]
    private var visitorDataCache: (value: String, expiresAt: Date)?

    private init() {}

    public func extract(
        videoId: String,
        playlistId: String? = nil,
        audioQuality: AudioQuality = .high,
        videoQuality: VideoQuality? = nil,
        isMetered: Bool = false,
        cookie: String? = nil,
        forceVisitorData: String? = nil,
        authenticatedOnly: Bool = false,
        targetClientName: String? = nil
    ) async throws -> PlaybackData {
        let key = PlaybackCacheKey(
            videoId: videoId,
            playlistId: playlistId,
            audioQuality: audioQuality,
            videoQuality: videoQuality,
            cookie: cookie,
            visitorData: forceVisitorData,
            authenticatedOnly: authenticatedOnly
        )

        if let cached = playbackCache[key], cached.expiresAt > Date() {
            return cached.data
        }

        let clients: [YouTubeClient]
        if let target = targetClientName, !target.isEmpty {
            clients = (ClientCatalog.anonymousClients + ClientCatalog.authenticatedClients)
                .filter { $0.clientName.caseInsensitiveCompare(target) == .orderedSame }
        } else {
            let now = Date()
            let excluded = Set(failedClients.filter { $0.value > now }.keys)
            clients = ClientCatalog.getClients(cookie: cookie, authenticatedOnly: authenticatedOnly, excludedClientNames: excluded)
        }

        guard !clients.isEmpty else {
            throw NSError(domain: "YoutubeExtractor", code: 1, userInfo: [NSLocalizedDescriptionKey: "No available YouTube clients"])
        }

        var lastError: Error?
        let startTime = ProcessInfo.processInfo.systemUptime

        for client in clients {
            do {
                let visitorData: String?
                if let forced = forceVisitorData {
                    visitorData = forced
                } else {
                    visitorData = await resolveVisitorData(client: client)
                }
                var poToken: String?
                var poTokenDuration: Double?

                if client.requirePoToken || client.recommendPoToken || client.useWebPoTokens {
                    let poStart = ProcessInfo.processInfo.systemUptime
                    if let vd = visitorData, let result = try? await PoTokenGenerator.shared.getWebClientPoToken(videoId: videoId, visitorData: vd, cookie: cookie) {
                        poToken = client.useWebPoTokens ? result.playerRequestPoToken : result.streamingDataPoToken
                        poTokenDuration = (ProcessInfo.processInfo.systemUptime - poStart) * 1_000
                    }
                }

                let response = try await PlayerRequest.execute(
                    client: client,
                    videoId: videoId,
                    playlistId: playlistId,
                    cookie: cookie,
                    visitorData: visitorData,
                    poToken: poToken
                )

                guard let audioCandidate = StreamSelector.selectAudio(candidates: response.candidates, quality: audioQuality) else {
                    continue
                }

                let videoCandidate = videoQuality.flatMap {
                    StreamSelector.selectVideo(candidates: response.candidates, quality: $0, isMetered: isMetered)
                }

                var headers: [String: String] = [
                    "User-Agent": client.userAgent,
                    "Origin": "https://www.youtube.com",
                    "Referer": "https://www.youtube.com/"
                ]
                if let c = cookie, !c.isEmpty {
                    headers["Cookie"] = c
                }

                let audioPlayback = StreamPlayback(
                    format: StreamFormat(
                        itag: audioCandidate.itag,
                        mimeType: audioCandidate.mimeType,
                        bitrate: audioCandidate.bitrate,
                        width: audioCandidate.width,
                        height: audioCandidate.height,
                        contentLength: audioCandidate.contentLength,
                        quality: audioCandidate.quality,
                        fps: audioCandidate.fps,
                        qualityLabel: audioCandidate.qualityLabel,
                        audioSampleRate: audioCandidate.audioSampleRate,
                        audioChannels: audioCandidate.audioChannels
                    ),
                    streamUrl: audioCandidate.url,
                    requestHeaders: headers,
                    rangeChunkSizeBytes: audioCandidate.isHls ? 0 : 512 * 1024,
                    isHls: audioCandidate.isHls,
                    isSabr: audioCandidate.isSabr
                )

                let videoPlayback = videoCandidate.map { vc in
                    StreamPlayback(
                        format: StreamFormat(
                            itag: vc.itag,
                            mimeType: vc.mimeType,
                            bitrate: vc.bitrate,
                            width: vc.width,
                            height: vc.height,
                            contentLength: vc.contentLength,
                            quality: vc.quality,
                            fps: vc.fps,
                            qualityLabel: vc.qualityLabel
                        ),
                        streamUrl: vc.url,
                        requestHeaders: headers,
                        rangeChunkSizeBytes: vc.isHls ? 0 : 1024 * 1024,
                        isHls: vc.isHls,
                        isSabr: vc.isSabr
                    )
                }

                let durationMs = (ProcessInfo.processInfo.systemUptime - startTime) * 1_000
                let playback = PlaybackData(
                    audioConfig: response.audioConfig,
                    videoDetails: response.videoDetails,
                    playbackTracking: response.playbackTracking,
                    streamExpiresInSeconds: response.expiresInSeconds,
                    audioStream: audioPlayback,
                    videoStream: videoPlayback,
                    clientName: client.clientName,
                    extractionDurationMs: durationMs,
                    poTokenDurationMs: poTokenDuration,
                    sabrStreamingUrl: response.sabrBootstrap?.serverAbrStreamingUrl
                )

                playbackCache[key] = CachedPlayback(data: playback, expiresAt: Date().addingTimeInterval(TimeInterval(response.expiresInSeconds - 30)))
                return playback
            } catch {
                lastError = error
                failedClients[client.clientName] = Date().addingTimeInterval(300)
            }
        }

        throw lastError ?? NSError(domain: "YoutubeExtractor", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to extract stream from any client"])
    }

    public func generatePoToken(videoId: String, cookie: String? = nil, visitorData: String? = nil) async throws -> String {
        let vd: String
        if let passed = visitorData, !passed.isEmpty {
            vd = passed
        } else if let resolved = await resolveVisitorData(client: WebClient.web) {
            vd = resolved
        } else {
            vd = ""
        }
        let result = try await PoTokenGenerator.shared.getWebClientPoToken(videoId: videoId, visitorData: vd, cookie: cookie)
        return result.playerRequestPoToken
    }

    public func recordPlaybackFailure(videoId: String, clientName: String, cookie: String? = nil, visitorData: String? = nil) {
        failedClients[clientName] = Date().addingTimeInterval(300)
    }

    public func clearCachedPlayback(videoId: String? = nil) {
        if let vid = videoId {
            playbackCache = playbackCache.filter { $0.key.videoId != vid }
        } else {
            playbackCache.removeAll()
            failedClients.removeAll()
        }
    }

    private func resolveVisitorData(client: YouTubeClient) async -> String? {
        if let cached = visitorDataCache, cached.expiresAt > Date() {
            return cached.value
        }

        if let fetched = await VisitorDataFetcher.fetchVisitorData(userAgent: client.userAgent) {
            visitorDataCache = (fetched, Date().addingTimeInterval(24 * 3600))
            return fetched
        }
        return nil
    }
}
