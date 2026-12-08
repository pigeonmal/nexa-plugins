import Foundation

@MainActor
public final class YoutubeDownloaderImpl: YoutubeDownloaderSpec {
    private var disposed = false

    public init() {}

    public func extractYoutubeStream(_ options: YoutubeExtractStreamOptions) async throws(YoutubeDownloaderError) -> YoutubePlaybackData {
        guard !disposed else {
            throw YoutubeDownloaderError.invalidResponse(message: "YoutubeDownloader is disposed")
        }
        let videoID = options.videoID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidVideoID(videoID) else {
            throw YoutubeDownloaderError.invalidVideoID
        }
        if options.authenticatedOnly && (options.cookie ?? "").isEmpty {
            throw YoutubeDownloaderError.cookieRequired
        }

        let audioQuality: AudioQuality
        switch options.audioQuality {
        case .high: audioQuality = .high
        case .low: audioQuality = .low
        case .auto: audioQuality = .auto
        }

        let videoQuality = options.videoQuality.map { VideoQuality.fromHeight($0) }

        do {
            let playback = try await YoutubeExtractor.shared.extract(
                videoId: videoID,
                playlistId: options.playlistID,
                audioQuality: audioQuality,
                videoQuality: videoQuality,
                isMetered: false,
                cookie: options.cookie,
                forceVisitorData: options.visitorData,
                authenticatedOnly: options.authenticatedOnly,
                targetClientName: options.clientName
            )
            return Self.toNexaPlaybackData(playback)
        } catch let err as YoutubeDownloaderError {
            throw err
        } catch is CancellationError {
            throw YoutubeDownloaderError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw YoutubeDownloaderError.cancelled
        } catch {
            let msg = error.localizedDescription
            if msg.localizedCaseInsensitiveContains("no playable audio") {
                throw YoutubeDownloaderError.noPlayableAudio(clientName: options.clientName ?? "automatic")
            }
            throw YoutubeDownloaderError.invalidResponse(message: msg)
        }
    }

    public func generatePoToken(_ videoID: String, _ cookie: String?, _ visitorData: String?) async throws(YoutubeDownloaderError) -> String {
        guard !disposed else {
            throw YoutubeDownloaderError.invalidResponse(message: "YoutubeDownloader is disposed")
        }
        let normalizedID = videoID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidVideoID(normalizedID) else {
            throw YoutubeDownloaderError.invalidVideoID
        }
        do {
            return try await YoutubeExtractor.shared.generatePoToken(videoId: normalizedID, cookie: cookie, visitorData: visitorData)
        } catch is CancellationError {
            throw YoutubeDownloaderError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw YoutubeDownloaderError.cancelled
        } catch {
            throw YoutubeDownloaderError.tokenUnavailable(message: error.localizedDescription)
        }
    }

    public func reportPlaybackFailure(_ videoID: String, _ clientName: String, _ cookie: String?, _ visitorData: String?) {
        if !disposed {
            YoutubeExtractor.shared.recordPlaybackFailure(videoId: videoID, clientName: clientName, cookie: cookie, visitorData: visitorData)
        }
    }

    public func clearCache(_ videoID: String?) {
        if !disposed {
            YoutubeExtractor.shared.clearCachedPlayback(videoId: videoID)
        }
    }

    public func dispose() {
        disposed = true
    }

    private static func isValidVideoID(_ id: String) -> Bool {
        let pattern = "^[A-Za-z0-9_-]{11}$"
        return id.range(of: pattern, options: .regularExpression) != nil
    }

    private static func toNexaPlaybackData(_ p: PlaybackData) -> YoutubePlaybackData {
        let audioConfig = p.audioConfig.map { YoutubeAudioConfig(loudnessDb: $0.loudnessDb, perceptualLoudnessDb: $0.perceptualLoudnessDb) }
        let videoDetails = p.videoDetails.map {
            YoutubeVideoDetails(videoID: $0.videoId, title: $0.title, author: $0.author, channelID: $0.channelId, lengthSeconds: $0.lengthSeconds, musicVideoType: $0.musicVideoType, viewCount: $0.viewCount)
        }
        let tracking = p.playbackTracking.map {
            YoutubePlaybackTracking(videostatsPlaybackURL: $0.videostatsPlaybackUrl, videostatsWatchtimeURL: $0.videostatsWatchtimeUrl, atrURL: $0.atrUrl)
        }

        let audioStream = toNexaStreamPlayback(p.audioStream)
        let videoStream = p.videoStream.map { toNexaStreamPlayback($0) }

        return YoutubePlaybackData(
            audioConfig: audioConfig,
            videoDetails: videoDetails,
            playbackTracking: tracking,
            streamExpiresInSeconds: p.streamExpiresInSeconds,
            audioStream: audioStream,
            videoStream: videoStream,
            clientName: p.clientName,
            extractionDurationMs: p.extractionDurationMs ?? 0.0,
            poTokenDurationMs: p.poTokenDurationMs,
            sabrStreamingURL: p.sabrStreamingUrl
        )
    }

    private static func toNexaStreamPlayback(_ s: StreamPlayback) -> YoutubeStreamPlayback {
        let format = YoutubeStreamFormat(
            itag: s.format.itag,
            mimeType: s.format.mimeType,
            bitrate: s.format.bitrate,
            width: s.format.width,
            height: s.format.height,
            contentLength: s.format.contentLength,
            quality: s.format.quality,
            fps: s.format.fps,
            qualityLabel: s.format.qualityLabel,
            audioSampleRate: s.format.audioSampleRate,
            audioChannels: s.format.audioChannels,
            loudnessDb: s.format.loudnessDb
        )
        return YoutubeStreamPlayback(
            format: format,
            streamURL: s.streamUrl,
            requestHeaders: s.requestHeaders,
            rangeChunkSizeBytes: s.rangeChunkSizeBytes,
            isHLS: s.isHls,
            isSABR: s.isSabr,
            sabrUstreamerConfig: s.sabrUstreamerConfig
        )
    }
}
