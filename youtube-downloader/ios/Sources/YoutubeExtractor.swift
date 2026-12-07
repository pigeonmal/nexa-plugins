import CryptoKit
import Foundation

@MainActor
public final class YoutubeExtractor {
    public static let shared = YoutubeExtractor()

    private struct PlaybackCacheKey: Hashable {
        let videoId: String
        let playlistId: String?
        let audioQuality: AudioQuality
        let videoQuality: VideoQuality?
        let isMetered: Bool
        let cookieFingerprint: String
        let visitorDataFingerprint: String
        let authenticatedOnly: Bool
    }

    private struct ClientHealthKey: Hashable {
        let videoId: String
        let cookieFingerprint: String
        let visitorDataFingerprint: String
        let authenticatedOnly: Bool
    }

    private struct Cached<Value> {
        let value: Value
        let expiresAtUptime: TimeInterval
    }

    private var playbackCache: [PlaybackCacheKey: Cached<PlaybackData>] = [:]
    private var playbackCacheOrder: [PlaybackCacheKey] = []
    private var failedClients: [ClientHealthKey: [String: TimeInterval]] = [:]
    private var failedClientOrder: [ClientHealthKey] = []
    private var visitorDataCache: [String: Cached<String>] = [:]
    private var signatureTimestampCache: Cached<Int64>?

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
        let requestStart = ProcessInfo.processInfo.systemUptime
        let videoId = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidVideoID(videoId) else {
            throw NSError(domain: "YoutubeExtractor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid YouTube video ID"])
        }
        let normalizedCookie = Self.normalizeCookie(cookie)
        let normalizedVisitor = Self.nonEmpty(forceVisitorData?.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !authenticatedOnly || normalizedCookie != nil else {
            throw NSError(domain: "YoutubeExtractor", code: 2, userInfo: [NSLocalizedDescriptionKey: "Authenticated YouTube extraction requires a cookie"])
        }

        let cacheKey = PlaybackCacheKey(
            videoId: videoId,
            playlistId: playlistId,
            audioQuality: audioQuality,
            videoQuality: videoQuality,
            isMetered: isMetered,
            cookieFingerprint: Self.fingerprint(normalizedCookie),
            visitorDataFingerprint: Self.fingerprint(normalizedVisitor),
            authenticatedOnly: authenticatedOnly
        )

        if targetClientName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
           let cached = cachedPlayback(for: cacheKey) {
            return PlaybackData(
                audioConfig: cached.audioConfig,
                videoDetails: cached.videoDetails,
                playbackTracking: cached.playbackTracking,
                streamExpiresInSeconds: cached.streamExpiresInSeconds,
                audioStream: cached.audioStream,
                videoStream: cached.videoStream,
                clientName: cached.clientName,
                extractionDurationMs: (ProcessInfo.processInfo.systemUptime - requestStart) * 1_000,
                poTokenDurationMs: cached.poTokenDurationMs,
                sabrStreamingUrl: cached.sabrStreamingUrl
            )
        }

        let excluded = failedClientNames(for: cacheKey)
        let clients = if let target = targetClientName?.trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty {
            Self.clients(matching: target)
        } else {
            ClientCatalog.getClients(cookie: normalizedCookie, authenticatedOnly: authenticatedOnly, excludedClientNames: excluded)
        }
        guard !clients.isEmpty else {
            throw NSError(domain: "YoutubeExtractor", code: 3, userInfo: [NSLocalizedDescriptionKey: "No available YouTube clients"])
        }

        var lastError: Error?
        for client in clients {
            do {
                let visitorData: String?
                if let normalizedVisitor {
                    visitorData = normalizedVisitor
                } else {
                visitorData = try await resolveVisitorData(videoId: videoId, cookie: normalizedCookie)
                }

                var tokens: WebPoTokenResult?
                var poTokenDurationMs: Double?
                if client.useWebPoTokens, let visitorData, !visitorData.isEmpty {
                    let tokenStart = ProcessInfo.processInfo.systemUptime
                    do {
                        tokens = try await PoTokenGenerator.shared.getWebClientPoToken(
                            videoId: videoId,
                            visitorData: visitorData,
                            cookie: normalizedCookie,
                            poTokenBinding: client.poTokenBinding
                        )
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch let error as URLError where error.code == .cancelled {
                        throw CancellationError()
                    } catch {
                        if client.requirePoToken { throw error }
                    }
                    if tokens != nil {
                        poTokenDurationMs = (ProcessInfo.processInfo.systemUptime - tokenStart) * 1_000
                    }
                }
                guard !client.requirePoToken || tokens != nil else {
                    throw PoTokenError.invalidVisitorData
                }

                let signatureTimestamp = client.useSignatureTimestamp ? await resolveSignatureTimestamp() : nil
                let response = try await PlayerRequest.execute(
                    client: client,
                    videoId: videoId,
                    playlistId: playlistId,
                    cookie: client.loginSupported ? normalizedCookie : nil,
                    visitorData: visitorData,
                    poToken: tokens?.playerRequestPoToken,
                    signatureTimestamp: signatureTimestamp
                )
                if let receivedVisitorData = response.visitorData?.trimmingCharacters(in: .whitespacesAndNewlines), !receivedVisitorData.isEmpty {
                    cacheVisitorData(receivedVisitorData, cookie: normalizedCookie)
                }

                guard let audio = StreamSelector.selectAudio(candidates: response.candidates, quality: audioQuality) else {
                    throw NSError(domain: "YoutubeExtractor", code: 4, userInfo: [NSLocalizedDescriptionKey: "\(client.clientName) returned no playable audio stream"])
                }
                let video: StreamCandidate?
                if let videoQuality {
                    guard let selected = StreamSelector.selectVideo(candidates: response.candidates, quality: videoQuality, isMetered: isMetered) else {
                        throw NSError(domain: "YoutubeExtractor", code: 5, userInfo: [NSLocalizedDescriptionKey: "\(client.clientName) returned no video for requested quality"])
                    }
                    video = selected
                } else {
                    video = nil
                }

                let playback = PlaybackData(
                    audioConfig: response.audioConfig,
                    videoDetails: response.videoDetails,
                    playbackTracking: response.playbackTracking,
                    streamExpiresInSeconds: response.expiresInSeconds,
                    audioStream: makePlayback(candidate: audio, client: client, loudness: response.audioConfig?.loudnessDb, poToken: tokens?.streamingDataPoToken),
                    videoStream: video.map { makePlayback(candidate: $0, client: client, loudness: nil, poToken: tokens?.streamingDataPoToken) },
                    clientName: client.clientName,
                    extractionDurationMs: (ProcessInfo.processInfo.systemUptime - requestStart) * 1_000,
                    poTokenDurationMs: poTokenDurationMs,
                    sabrStreamingUrl: response.sabrBootstrap?.serverAbrStreamingUrl
                )

                if targetClientName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                    clearSuccessfulClient(cacheKey, clientName: client.clientName)
                    cachePlayback(playback, for: cacheKey)
                }
                return playback
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch {
                lastError = error
                recordFailure(client.clientName, for: cacheKey)
            }
        }
        throw lastError ?? NSError(domain: "YoutubeExtractor", code: 6, userInfo: [NSLocalizedDescriptionKey: "Failed to extract a YouTube stream from all available clients"])
    }

    public func generatePoToken(videoId: String, cookie: String? = nil, visitorData: String? = nil) async throws -> String {
        let normalizedID = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidVideoID(normalizedID) else {
            throw NSError(domain: "YoutubeExtractor", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid YouTube video ID"])
        }
        let normalizedCookie = Self.normalizeCookie(cookie)
        let resolvedVisitorData: String
        if let visitorData = Self.nonEmpty(visitorData?.trimmingCharacters(in: .whitespacesAndNewlines)) {
            resolvedVisitorData = visitorData
        } else if let fetched = try await resolveVisitorData(videoId: normalizedID, cookie: normalizedCookie) {
            resolvedVisitorData = fetched
        } else {
            throw PoTokenError.invalidVisitorData
        }
        let tokens = try await PoTokenGenerator.shared.getWebClientPoToken(
            videoId: normalizedID,
            visitorData: resolvedVisitorData,
            cookie: normalizedCookie
        )
        return tokens.playerRequestPoToken
    }

    public func recordPlaybackFailure(
        videoId: String,
        clientName: String,
        cookie: String? = nil,
        visitorData: String? = nil,
        authenticatedOnly: Bool = false
    ) {
        let key = ClientHealthKey(
            videoId: videoId.trimmingCharacters(in: .whitespacesAndNewlines),
            cookieFingerprint: Self.fingerprint(Self.normalizeCookie(cookie)),
            visitorDataFingerprint: Self.fingerprint(Self.nonEmpty(visitorData?.trimmingCharacters(in: .whitespacesAndNewlines))),
            authenticatedOnly: authenticatedOnly
        )
        recordFailure(clientName, for: key)
        clearCachedPlayback(videoId: key.videoId)
    }

    public func clearCachedPlayback(videoId: String? = nil) {
        if let videoId {
            playbackCache = playbackCache.filter { $0.key.videoId != videoId }
            playbackCacheOrder.removeAll { $0.videoId == videoId }
        } else {
            playbackCache.removeAll()
            playbackCacheOrder.removeAll()
            failedClients.removeAll()
            failedClientOrder.removeAll()
            visitorDataCache.removeAll()
        }
    }

    public func hasSupportedAuthCookie(_ cookie: String?) -> Bool {
        guard let cookie = Self.normalizeCookie(cookie) else { return false }
        return cookie.split(separator: ";").contains { pair in
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, !parts[1].trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            return ["SAPISID", "__Secure-3PAPISID"].contains(parts[0].trimmingCharacters(in: .whitespaces))
        }
    }

    public func isYoutubeBotChallenge(_ error: Error) -> Bool {
        var current: Error? = error
        while let value = current {
            let message = value.localizedDescription.lowercased()
            if message.contains("sign in to confirm") || message.contains("confirm you're not a bot") ||
                message.contains("confirm you’re not a bot") || message.contains("not a bot") {
                return true
            }
            current = (value as NSError).underlyingError
        }
        return false
    }

    private func makePlayback(candidate: StreamCandidate, client: YouTubeClient, loudness: Double?, poToken: String?) -> StreamPlayback {
        var headers: [String: String] = ["User-Agent": client.userAgent]
        if client.useMusicPlayerEndpoint {
            headers["Origin"] = "https://music.youtube.com"
            headers["Referer"] = "https://music.youtube.com/"
        } else {
            headers["Origin"] = "https://www.youtube.com"
            headers["Referer"] = "https://www.youtube.com/"
        }
        return StreamPlayback(
            format: StreamFormat(
                itag: candidate.itag,
                mimeType: candidate.mimeType,
                bitrate: candidate.bitrate,
                width: candidate.width,
                height: candidate.height,
                contentLength: candidate.contentLength,
                quality: candidate.quality,
                fps: candidate.fps,
                qualityLabel: candidate.qualityLabel,
                approxDurationMs: candidate.approxDurationMs,
                audioSampleRate: candidate.audioSampleRate,
                audioChannels: candidate.audioChannels,
                loudnessDb: loudness
            ),
            streamUrl: Self.addStreamingToken(poToken, to: candidate.url),
            requestHeaders: headers,
            rangeChunkSizeBytes: candidate.isHls ? 0 : Self.rangeChunkSizeBytes,
            isHls: candidate.isHls,
            isSabr: candidate.isSabr,
            sabrUstreamerConfig: candidate.sabrUstreamerConfig
        )
    }

    private func resolveVisitorData(videoId: String, cookie: String?) async throws -> String? {
        let cacheKey = Self.fingerprint(cookie)
        if let cached = visitorDataCache[cacheKey], cached.expiresAtUptime > Self.nowUptime { return cached.value }
        if let fetched = try await VisitorDataFetcher.fetchVisitorData(userAgent: WebClient.web.userAgent), !fetched.isEmpty {
            cacheVisitorData(fetched, cookie: cookie)
            return fetched
        }
        guard let fallbackClient = ClientCatalog.anonymousClients.first else { return nil }
        do {
            let response = try await PlayerRequest.execute(
                client: fallbackClient,
                videoId: videoId,
                cookie: nil,
                visitorData: nil,
                poToken: nil
            )
            if let fetched = Self.nonEmpty(response.visitorData) {
                cacheVisitorData(fetched, cookie: cookie)
                return fetched
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch { }
        return nil
    }

    private func cacheVisitorData(_ value: String, cookie: String?) {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        visitorDataCache[Self.fingerprint(cookie)] = Cached(value: value, expiresAtUptime: Self.nowUptime + Self.visitorDataCacheTTL)
    }

    private func resolveSignatureTimestamp() async -> Int64 {
        if let cached = signatureTimestampCache, cached.expiresAtUptime > Self.nowUptime { return cached.value }
        let headers = ["User-Agent": "Mozilla/5.0"]
        let resolved: Int64?
        do {
            guard let iframeURL = URL(string: "https://www.youtube.com/iframe_api") else { return Self.fallbackSignatureTimestamp }
            let iframe = try await YoutubeNetwork.text(
                iframeURL,
                headers: headers,
                maxResponseBytes: 2 * 1024 * 1024
            ).replacingOccurrences(of: "\\/", with: "/")
            let playerID = iframe.range(
                of: #"/s/player/([a-zA-Z0-9_-]+)/"#,
                options: .regularExpression
            ).map { String(iframe[$0]).split(separator: "/").dropFirst(2).first.map(String.init) }
                ?? nil
            if let playerID {
                guard let scriptURL = URL(string: "https://www.youtube.com/s/player/\(playerID)/player_ias.vflset/en_US/base.js") else {
                    return Self.fallbackSignatureTimestamp
                }
                let script = try await YoutubeNetwork.text(
                    scriptURL,
                    headers: headers,
                    maxResponseBytes: 16 * 1024 * 1024
                )
                if let range = script.range(of: #"signatureTimestamp:(\d+)"#, options: .regularExpression),
                   let digitsRange = script[range].range(of: #"\d+"#, options: .regularExpression) {
                    resolved = Int64(script[digitsRange])
                } else {
                    resolved = nil
                }
            } else {
                resolved = nil
            }
        } catch {
            resolved = nil
        }
        let value = resolved ?? signatureTimestampCache?.value ?? Self.fallbackSignatureTimestamp
        signatureTimestampCache = Cached(value: value, expiresAtUptime: Self.nowUptime + Self.signatureTimestampCacheTTL)
        return value
    }

    private func cachedPlayback(for key: PlaybackCacheKey) -> PlaybackData? {
        guard let cached = playbackCache[key] else { return nil }
        guard cached.expiresAtUptime - Self.nowUptime > Self.cacheExpiryMargin else {
            playbackCache.removeValue(forKey: key)
            playbackCacheOrder.removeAll { $0 == key }
            return nil
        }
        playbackCacheOrder.removeAll { $0 == key }
        playbackCacheOrder.append(key)
        return cached.value
    }

    private func cachePlayback(_ data: PlaybackData, for key: PlaybackCacheKey) {
        let lifetime = min(Self.playbackCacheTTL, max(0, Double(data.streamExpiresInSeconds)))
        guard lifetime > 0 else { return }
        playbackCache[key] = Cached(value: data, expiresAtUptime: Self.nowUptime + lifetime)
        playbackCacheOrder.removeAll { $0 == key }
        playbackCacheOrder.append(key)
        while playbackCacheOrder.count > Self.maxCachedPlaybacks {
            playbackCache.removeValue(forKey: playbackCacheOrder.removeFirst())
        }
    }

    private func failedClientNames(for key: PlaybackCacheKey) -> Set<String> {
        let healthKey = ClientHealthKey(
            videoId: key.videoId,
            cookieFingerprint: key.cookieFingerprint,
            visitorDataFingerprint: key.visitorDataFingerprint,
            authenticatedOnly: key.authenticatedOnly
        )
        guard var failures = failedClients[healthKey] else { return [] }
        let now = Self.nowUptime
        failures = failures.filter { $0.value > now }
        if failures.isEmpty {
            failedClients.removeValue(forKey: healthKey)
            failedClientOrder.removeAll { $0 == healthKey }
            return []
        }
        failedClients[healthKey] = failures
        return Set(failures.keys)
    }

    private func recordFailure(_ clientName: String, for key: PlaybackCacheKey) {
        let healthKey = ClientHealthKey(
            videoId: key.videoId,
            cookieFingerprint: key.cookieFingerprint,
            visitorDataFingerprint: key.visitorDataFingerprint,
            authenticatedOnly: key.authenticatedOnly
        )
        recordFailure(clientName, for: healthKey)
    }

    private func recordFailure(_ clientName: String, for key: ClientHealthKey) {
        var failures = failedClients[key] ?? [:]
        failures[clientName] = Self.nowUptime + Self.failedClientTTL
        failedClients[key] = failures
        failedClientOrder.removeAll { $0 == key }
        failedClientOrder.append(key)
        while failedClientOrder.count > Self.maxFailedClientScopes {
            failedClients.removeValue(forKey: failedClientOrder.removeFirst())
        }
    }

    private func clearSuccessfulClient(_ cacheKey: PlaybackCacheKey, clientName: String) {
        let key = ClientHealthKey(
            videoId: cacheKey.videoId,
            cookieFingerprint: cacheKey.cookieFingerprint,
            visitorDataFingerprint: cacheKey.visitorDataFingerprint,
            authenticatedOnly: cacheKey.authenticatedOnly
        )
        failedClients[key]?.removeValue(forKey: clientName)
        if failedClients[key]?.isEmpty == true {
            failedClients.removeValue(forKey: key)
            failedClientOrder.removeAll { $0 == key }
        }
    }

    private static func clients(matching target: String) -> [YouTubeClient] {
        let normalized = target.uppercased().replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: ".", with: "_")
        let known: [String: [YouTubeClient]] = [
            "VISIONOS": [VisionOsClient.visionOS],
            "VISIONOS_0_1": [VisionOsClient.visionOS_0_1],
            "ANDROID_VR_1_65_10": [AndroidVrClient.androidVR_1_65_10],
            "ANDROID_VR_1_61_48": [AndroidVrClient.androidVR_1_61_48],
            "ANDROID_VR_1_43_32": [AndroidVrClient.androidVR_1_43_32],
            "ANDROID_VR": [AndroidVrClient.androidVR_1_65_10, AndroidVrClient.androidVR_1_61_48, AndroidVrClient.androidVR_1_43_32],
            "ANDROID": [AndroidClient.android],
            "IPADOS": [IosClient.ipados],
            "IOS": [IosClient.ios],
            "TVHTML5_SIMPLY": [TvSimplyClient.tvhtml5Simply],
            "TVHTML5_EMBEDDED": [TvSimplyClient.tvhtml5Embedded],
            "TVHTML5": [TvHtml5Client.tvhtml5],
            "TVHTML5_DOWNGRADED": [TvDowngradedClient.tvhtml5Downgraded],
            "WEB_REMIX": [WebRemixClient.webRemix],
            "WEB": [WebClient.web],
            "MWEB": [MWebClient.mweb]
        ]
        if let clients = known[normalized] { return clients }
        return (ClientCatalog.anonymousClients + ClientCatalog.authenticatedClients).filter {
            $0.clientName.caseInsensitiveCompare(target) == .orderedSame ||
            $0.friendlyName?.replacingOccurrences(of: " ", with: "_").replacingOccurrences(of: ".", with: "_").caseInsensitiveCompare(target) == .orderedSame ||
            $0.friendlyName?.caseInsensitiveCompare(target) == .orderedSame
        }
    }

    private static func addStreamingToken(_ token: String?, to rawURL: String) -> String {
        guard let token, !token.isEmpty, var components = URLComponents(string: rawURL) else { return rawURL }
        if components.queryItems?.contains(where: { $0.name == "pot" }) == true { return rawURL }
        var items = components.queryItems ?? []
        items.append(URLQueryItem(name: "pot", value: token))
        components.queryItems = items
        return components.string ?? rawURL
    }

    private static func normalizeCookie(_ cookie: String?) -> String? {
        cookie?.split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.firstIndex(of: "=") != nil && $0.firstIndex(of: "=") != $0.startIndex }
            .joined(separator: "; ")
            .asOptionalNonEmpty
    }

    private static func fingerprint(_ value: String?) -> String {
        guard let value = nonEmpty(value) else { return "none" }
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func isValidVideoID(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil
    }

    private static var nowUptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private static let rangeChunkSizeBytes: Int64 = 10 * 1024 * 1024
    private static let cacheExpiryMargin: TimeInterval = 30
    private static let playbackCacheTTL: TimeInterval = 30 * 60
    private static let failedClientTTL: TimeInterval = 5 * 60
    private static let visitorDataCacheTTL: TimeInterval = 30 * 60
    private static let signatureTimestampCacheTTL: TimeInterval = 6 * 60 * 60
    private static let maxCachedPlaybacks = 32
    private static let maxFailedClientScopes = 64
    private static let fallbackSignatureTimestamp: Int64 = 20_697
}

private extension String {
    var asOptionalNonEmpty: String? { isEmpty ? nil : self }
}

private extension NSError {
    var underlyingError: Error? { userInfo[NSUnderlyingErrorKey] as? Error }
}
