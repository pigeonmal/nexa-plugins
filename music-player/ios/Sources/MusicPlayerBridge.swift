import Foundation
#if canImport(UIKit)
import UIKit
#endif

@objc public protocol NexaDynamicStreamResolver: AnyObject {
    @objc static func resolveStream(
        videoId: String,
        completion: @escaping (String?, NSDictionary?, Bool, NSNumber?, NSNumber?, String?) -> Void
    )
    @objc optional static func setAuth(cookie: String?, visitorData: String?)
}

public struct MusicResolvedTrackStream: Sendable {
    public let streamURL: String
    public let headers: [String: String]
    public let isHls: Bool
    public let loudnessDb: Double?
    public let durationSeconds: Double?

    public init(
        streamURL: String,
        headers: [String: String] = [:],
        isHls: Bool = false,
        loudnessDb: Double? = nil,
        durationSeconds: Double? = nil
    ) {
        self.streamURL = streamURL
        self.headers = headers
        self.isHls = isHls
        self.loudnessDb = loudnessDb
        self.durationSeconds = durationSeconds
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

    public func setYoutubeAuth(cookie: String?, visitorData: String?) {
        self.youtubeCookie = cookie
        self.youtubeVisitorData = visitorData

        if let resolverClass = NSClassFromString("NexaYoutubeStreamResolver") as? NexaDynamicStreamResolver.Type {
            resolverClass.setAuth?(cookie: cookie, visitorData: visitorData)
        }
    }

    public func resolve(trackId: String) async throws -> MusicResolvedTrackStream {
        if let customResolver {
            return try await customResolver.resolve(trackId: trackId)
        }

        if let onResolveStream = self.onResolveStream {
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
                let isHls = streamUrl.contains(".m3u8") || streamUrl.contains("manifest/hls")
                return MusicResolvedTrackStream(
                    streamURL: streamUrl,
                    isHls: isHls
                )
            }
        }

        if let resolverClass = NSClassFromString("NexaYoutubeStreamResolver") as? NexaDynamicStreamResolver.Type {
            return try await withCheckedThrowingContinuation { continuation in
                var didResume = false
                resolverClass.resolveStream(videoId: trackId) { streamUrl, headers, isHls, loudness, duration, errorMsg in
                    guard !didResume else { return }
                    didResume = true
                    if let streamUrl {
                        let swiftHeaders = (headers as? [String: String]) ?? [:]
                        let stream = MusicResolvedTrackStream(
                            streamURL: streamUrl,
                            headers: swiftHeaders,
                            isHls: isHls,
                            loudnessDb: loudness?.doubleValue,
                            durationSeconds: duration?.doubleValue
                        )
                        continuation.resume(returning: stream)
                    } else {
                        let msg = errorMsg ?? "Unknown stream resolution error"
                        continuation.resume(throwing: MusicPlayerError.playbackFailed(message: msg))
                    }
                }
            }
        }

        throw MusicPlayerError.playbackFailed(
            message: "Track URL is missing. Provide track.url or install dev.nexa.youtube-downloader to resolve '\(trackId)' by ID."
        )
    }
}
