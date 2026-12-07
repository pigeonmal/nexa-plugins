import Foundation
#if canImport(UIKit)
import UIKit
#endif

public struct MusicResolvedTrackStream: Sendable {
    public let streamURL: String
    public let headers: [String: String]
    public let isHls: Bool
    public let loudnessDb: Double?
    public let durationSeconds: Double?
    public let rangeChunkSizeBytes: Int64
    public let isSabr: Bool
    public let sabrUstreamerConfig: String?
    public let itag: Int32?
    public let clientName: String?
    public let streamExpiresInSeconds: Int32?

    public init(
        streamURL: String,
        headers: [String: String] = [:],
        isHls: Bool = false,
        loudnessDb: Double? = nil,
        durationSeconds: Double? = nil,
        rangeChunkSizeBytes: Int64 = 0,
        isSabr: Bool = false,
        sabrUstreamerConfig: String? = nil,
        itag: Int32? = nil,
        clientName: String? = nil,
        streamExpiresInSeconds: Int32? = nil
    ) {
        self.streamURL = streamURL
        self.headers = headers
        self.isHls = isHls
        self.loudnessDb = loudnessDb
        self.durationSeconds = durationSeconds
        self.rangeChunkSizeBytes = rangeChunkSizeBytes
        self.isSabr = isSabr
        self.sabrUstreamerConfig = sabrUstreamerConfig
        self.itag = itag
        self.clientName = clientName
        self.streamExpiresInSeconds = streamExpiresInSeconds
    }
}

public protocol MusicStreamResolver: Sendable {
    func resolve(trackId: String) async throws -> MusicResolvedTrackStream
}

@MainActor
public final class MusicPlayerBridge {
    public static let shared = MusicPlayerBridge()

    public var customResolver: (any MusicStreamResolver)?
    public var onResolveStream: (@Sendable (String) async -> String?)?
    public private(set) var youtubeCookie: String?
    public private(set) var youtubeVisitorData: String?
    private let dataSourceManager = DataSourceManager()

    public func setYoutubeAuth(cookie: String?, visitorData: String?) {
        guard youtubeCookie != cookie || youtubeVisitorData != visitorData else { return }
        self.youtubeCookie = cookie
        self.youtubeVisitorData = visitorData
        dataSourceManager.clear()

        if let resolver = youtubeResolver(), resolver.responds(to: NSSelectorFromString("setAuth:")) {
            let auth = NSDictionary(dictionary: [
                "cookie": cookie as Any? ?? NSNull(),
                "visitorData": visitorData as Any? ?? NSNull()
            ])
            resolver.perform(NSSelectorFromString("setAuth:"), with: auth)
        }
    }

    public func clearCachedPlayback(trackId: String) {
        dataSourceManager.invalidate(trackId: trackId)
        guard let resolver = youtubeResolver(), resolver.responds(to: NSSelectorFromString("clearCache:")) else { return }
        resolver.perform(NSSelectorFromString("clearCache:"), with: NSDictionary(dictionary: ["videoId": trackId]))
    }

    public func reportPlaybackFailure(trackId: String, clientName: String?) {
        dataSourceManager.invalidate(trackId: trackId)
        clearCachedMedia(trackId: trackId)
        guard let clientName,
              let resolver = youtubeResolver(),
              resolver.responds(to: NSSelectorFromString("reportPlaybackFailure:")) else { return }
        resolver.perform(NSSelectorFromString("reportPlaybackFailure:"), with: NSDictionary(dictionary: [
            "videoId": trackId,
            "clientName": clientName,
            "cookie": youtubeCookie as Any? ?? NSNull(),
            "visitorData": youtubeVisitorData as Any? ?? NSNull()
        ]))
    }

    public func prefetch(trackId: String) {
        dataSourceManager.prefetch(
            trackId: trackId,
            cookie: youtubeCookie,
            visitorData: youtubeVisitorData,
            isMetered: NetworkConnectivityObserver.shared.isMetered
        ) { [weak self] in
            guard let self else { throw MusicPlayerError.playbackFailed(message: "Music player was released") }
            return try await self.resolveUncached(trackId: trackId)
        }
    }

    public func resolve(trackId: String) async throws -> MusicResolvedTrackStream {
        return try await dataSourceManager.resolve(
            trackId: trackId,
            cookie: youtubeCookie,
            visitorData: youtubeVisitorData,
            isMetered: NetworkConnectivityObserver.shared.isMetered
        ) { [weak self] in
            guard let self else { throw MusicPlayerError.playbackFailed(message: "Music player was released") }
            return try await self.resolveUncached(trackId: trackId)
        }
    }

    private func resolveUncached(trackId: String) async throws -> MusicResolvedTrackStream {
        let resolved: MusicResolvedTrackStream
        if let customResolver {
            resolved = try await customResolver.resolve(trackId: trackId)
        } else if let onResolveStream = self.onResolveStream {
            #if canImport(UIKit)
            var bgTaskId: UIBackgroundTaskIdentifier = .invalid
            bgTaskId = UIApplication.shared.beginBackgroundTask(withName: "MusicResolveStream") {
                if bgTaskId != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTaskId)
                    bgTaskId = .invalid
                }
            }
            defer {
                if bgTaskId != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTaskId)
                    bgTaskId = .invalid
                }
            }
            #endif

            if let streamUrl = await onResolveStream(trackId), !streamUrl.isEmpty {
                let isHls = URL(string: streamUrl)?.isHLSPlaylist ?? false
                resolved = MusicResolvedTrackStream(
                    streamURL: streamUrl,
                    isHls: isHls
                )
            } else {
                resolved = try await LazyYoutubeMediaSource.resolve(trackId: trackId)
            }
        } else {
            resolved = try await LazyYoutubeMediaSource.resolve(trackId: trackId)
        }

        if let loudnessDb = resolved.loudnessDb {
            if loudnessDb != 0 {
                try? await MediaStreamCache.shared.storeLoudnessDb(trackId: trackId, loudnessDb: loudnessDb)
            }
            return resolved
        }

        guard let loudnessDb = await MediaStreamCache.shared.loudnessDb(trackId: trackId) else {
            return resolved
        }
        return MusicResolvedTrackStream(
            streamURL: resolved.streamURL,
            headers: resolved.headers,
            isHls: resolved.isHls,
            loudnessDb: loudnessDb,
            durationSeconds: resolved.durationSeconds,
            rangeChunkSizeBytes: resolved.rangeChunkSizeBytes,
            isSabr: resolved.isSabr,
            sabrUstreamerConfig: resolved.sabrUstreamerConfig,
            itag: resolved.itag,
            clientName: resolved.clientName,
            streamExpiresInSeconds: resolved.streamExpiresInSeconds
        )
    }

    public func clearCachedMedia(trackId: String) {
        Task { await MediaStreamCache.shared.remove(trackId: trackId) }
    }

    private func youtubeResolver() -> NSObject? {
        guard let resolverClass = NSClassFromString("NexaYoutubeStreamResolver") as? NSObject.Type else { return nil }
        return resolverClass.init()
    }
}
