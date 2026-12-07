import Foundation
import CommonCrypto

public struct ParsedPlayerResponse: @unchecked Sendable {
    public let root: [String: Any]
    public let visitorData: String?
    public let expiresInSeconds: Int32
    public let candidates: [StreamCandidate]
    public let audioConfig: AudioConfig?
    public let videoDetails: VideoDetails?
    public let playbackTracking: PlaybackTracking?
    public let hlsManifestUrl: String?
    public let sabrBootstrap: SabrBootstrap?

    public init(
        root: [String: Any],
        visitorData: String?,
        expiresInSeconds: Int32,
        candidates: [StreamCandidate],
        audioConfig: AudioConfig?,
        videoDetails: VideoDetails?,
        playbackTracking: PlaybackTracking?,
        hlsManifestUrl: String? = nil,
        sabrBootstrap: SabrBootstrap? = nil
    ) {
        self.root = root
        self.visitorData = visitorData
        self.expiresInSeconds = expiresInSeconds
        self.candidates = candidates
        self.audioConfig = audioConfig
        self.videoDetails = videoDetails
        self.playbackTracking = playbackTracking
        self.hlsManifestUrl = hlsManifestUrl
        self.sabrBootstrap = sabrBootstrap
    }
}

public enum PlayerRequest {
    public static func execute(
        client: YouTubeClient,
        videoId: String,
        playlistId: String? = nil,
        cookie: String? = nil,
        visitorData: String? = nil,
        poToken: String? = nil,
        signatureTimestamp: Int64? = nil
    ) async throws -> ParsedPlayerResponse {
        var bodyDict: [String: Any] = [
            "videoId": videoId,
            "context": client.buildContext(visitorData: visitorData),
            "contentCheckOk": true,
            "racyCheckOk": true
        ]

        if !client.useMusicPlayerEndpoint {
            bodyDict["videoCheckOk"] = true
        }

        if let pl = playlistId, !pl.isEmpty {
            bodyDict["playlistId"] = pl
        }

        if client.useSignatureTimestamp || client.isEmbedded || signatureTimestamp != nil {
            var contentPlaybackContext: [String: Any] = [:]
            if !client.useMusicPlayerEndpoint {
                contentPlaybackContext["html5Preference"] = "HTML5_PREF_WANTS"
            }
            if client.useSignatureTimestamp, let st = signatureTimestamp {
                contentPlaybackContext["signatureTimestamp"] = st
            }
            bodyDict["playbackContext"] = ["contentPlaybackContext": contentPlaybackContext]
        }

        if client.isEmbedded {
            bodyDict["thirdParty"] = ["embedUrl": "https://www.youtube.com/embed/\(videoId)"]
        }

        if let token = poToken, !token.isEmpty {
            bodyDict["serviceIntegrityDimensions"] = ["poToken": token]
        }

        let origin: String
        let referer: String
        if client.useMusicPlayerEndpoint || client.clientName == "WEB_REMIX" {
            origin = "https://music.youtube.com"
            referer = "https://music.youtube.com/"
        } else if client.clientName == "MWEB" {
            origin = "https://m.youtube.com"
            referer = "https://m.youtube.com/"
        } else {
            origin = "https://www.youtube.com"
            referer = "https://www.youtube.com/"
        }
        let requestReferer = client.isEmbedded ? "https://www.reddit.com/" : referer

        guard let endpointUrl = URL(string: client.playerEndpoint()) else {
            throw NSError(domain: "PlayerRequest", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid player endpoint"])
        }

        var request = URLRequest(url: endpointUrl)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: bodyDict)
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("1", forHTTPHeaderField: "X-Goog-Api-Format-Version")
        request.setValue(client.clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(client.clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue(origin, forHTTPHeaderField: "X-Origin")
        request.setValue(requestReferer, forHTTPHeaderField: "Referer")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

        if let vd = visitorData, !vd.isEmpty {
            request.setValue(vd, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }

        if client.loginSupported, let c = cookie, !c.isEmpty {
            request.setValue(c, forHTTPHeaderField: "Cookie")
            request.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
            if let sapisid = extractSapisid(cookie: c) {
                let currentTime = Int64(Date().timeIntervalSince1970)
                let hash = sha1("\(currentTime) \(sapisid) \(origin)")
                request.setValue("SAPISIDHASH \(currentTime)_\(hash)", forHTTPHeaderField: "Authorization")
            }
        }

        let (data, response) = try await NexaNetwork.sharedURLSession.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw NSError(domain: "PlayerRequest", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "YouTube \(client.clientName) HTTP \(http.statusCode)"])
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "PlayerRequest", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid JSON response"])
        }

        return try await PlayerResponseParser.parse(client: client, root: json)
    }

    private static func extractSapisid(cookie: String) -> String? {
        let pattern = #"(?:^|;\s*)(?:__Secure-3PAPISID|SAPISID)=([^;]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: cookie, range: NSRange(cookie.startIndex..., in: cookie)),
              let range = Range(match.range(at: 1), in: cookie) else {
            return nil
        }
        return String(cookie[range])
    }

    private static func sha1(_ input: String) -> String {
        let data = Data(input.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        data.withUnsafeBytes {
            _ = CC_SHA1($0.baseAddress, CC_LONG(data.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

public enum PlayerResponseParser {
    private static let defaultStreamTtlSeconds: Int32 = 5 * 60

    public static func parse(client: YouTubeClient, root: [String: Any]) async throws -> ParsedPlayerResponse {
        let playability = root["playabilityStatus"] as? [String: Any]
        let status = playability?["status"] as? String ?? ""

        if status != "OK" && !client.skipPlayerResponseValidation {
            let reason = playability?["reason"] as? String ?? "Video is unavailable"
            throw NSError(domain: "PlayerResponseParser", code: 1, userInfo: [NSLocalizedDescriptionKey: "YouTube \(client.clientName): \(reason)"])
        }

        guard let streaming = root["streamingData"] as? [String: Any] else {
            throw NSError(domain: "PlayerResponseParser", code: 2, userInfo: [NSLocalizedDescriptionKey: "No streaming data returned"])
        }

        let expiresIn = (streaming["expiresInSeconds"] as? NSNumber)?.int32Value ?? defaultStreamTtlSeconds

        var directCandidates: [StreamCandidate] = []
        if let formats = streaming["formats"] as? [[String: Any]] {
            for f in formats {
                if let c = await parseStreamCandidate(format: f, root: root) { directCandidates.append(c) }
            }
        }
        if let adaptive = streaming["adaptiveFormats"] as? [[String: Any]] {
            for f in adaptive {
                if let c = await parseStreamCandidate(format: f, root: root) { directCandidates.append(c) }
            }
        }
        directCandidates.removeAll { $0.url.isEmpty }

        let hlsUrl = streaming["hlsManifestUrl"] as? String
        let sabrBootstrap = SabrBootstrapFactory.createFromRoot(root: root)

        let candidates: [StreamCandidate]
        if !directCandidates.isEmpty {
            candidates = directCandidates
        } else if let hls = hlsUrl, !hls.isEmpty {
            var hlsCandidates: [StreamCandidate] = []
            hlsCandidates += await parseStreamCandidates(
                streaming["formats"] as? [[String: Any]],
                root: root,
                fallbackURL: hls,
                isHls: true
            )
            hlsCandidates += await parseStreamCandidates(
                streaming["adaptiveFormats"] as? [[String: Any]],
                root: root,
                fallbackURL: hls,
                isHls: true
            )
            candidates = hlsCandidates.isEmpty ? [
                StreamCandidate(
                    url: hls,
                    itag: 234,
                    mimeType: "application/x-mpegURL",
                    codecs: "mp4a.40.2",
                    bitrate: 128000,
                    averageBitrate: 128000,
                    quality: "medium",
                    audioSampleRate: 44100,
                    audioChannels: 2,
                    isAudio: true,
                    isVideo: false,
                    isHls: true
                )
            ] : hlsCandidates
        } else if let sabrBootstrap {
            var sabrCandidates: [StreamCandidate] = []
            sabrCandidates += await parseStreamCandidates(
                streaming["formats"] as? [[String: Any]],
                root: root,
                fallbackURL: sabrBootstrap.serverAbrStreamingUrl,
                isSabr: true,
                sabrUstreamerConfig: sabrBootstrap.videoPlaybackUstreamerConfig
            )
            sabrCandidates += await parseStreamCandidates(
                streaming["adaptiveFormats"] as? [[String: Any]],
                root: root,
                fallbackURL: sabrBootstrap.serverAbrStreamingUrl,
                isSabr: true,
                sabrUstreamerConfig: sabrBootstrap.videoPlaybackUstreamerConfig
            )
            candidates = sabrCandidates
        } else {
            candidates = []
        }

        guard !candidates.isEmpty else {
            throw NSError(domain: "PlayerResponseParser", code: 3, userInfo: [NSLocalizedDescriptionKey: "No playable media found"])
        }

        let responseContext = root["responseContext"] as? [String: Any]
        let visitorData = responseContext?["visitorData"] as? String

        var audioConfig: AudioConfig?
        if let playerConfig = root["playerConfig"] as? [String: Any],
           let ac = playerConfig["audioConfig"] as? [String: Any] {
            let loudness = ac["loudnessDb"] as? Double
            let perc = ac["perceptualLoudnessDb"] as? Double
            audioConfig = AudioConfig(loudnessDb: loudness, perceptualLoudnessDb: perc)
        }

        var videoDetails: VideoDetails?
        if let vd = root["videoDetails"] as? [String: Any] {
            videoDetails = VideoDetails(
                videoId: vd["videoId"] as? String ?? "",
                title: vd["title"] as? String,
                author: vd["author"] as? String,
                channelId: vd["channelId"] as? String ?? "",
                lengthSeconds: vd["lengthSeconds"] as? String ?? "0",
                musicVideoType: vd["musicVideoType"] as? String,
                viewCount: vd["viewCount"] as? String
            )
        }

        var tracking: PlaybackTracking?
        if let pt = root["playbackTracking"] as? [String: Any] {
            let pbUrl = (pt["videostatsPlaybackUrl"] as? [String: Any])?["baseUrl"] as? String
            let wtUrl = (pt["videostatsWatchtimeUrl"] as? [String: Any])?["baseUrl"] as? String
            let atr = (pt["atrUrl"] as? [String: Any])?["baseUrl"] as? String
            tracking = PlaybackTracking(videostatsPlaybackUrl: pbUrl, videostatsWatchtimeUrl: wtUrl, atrUrl: atr)
        }

        return ParsedPlayerResponse(
            root: root,
            visitorData: visitorData,
            expiresInSeconds: expiresIn,
            candidates: candidates,
            audioConfig: audioConfig,
            videoDetails: videoDetails,
            playbackTracking: tracking,
            hlsManifestUrl: hlsUrl,
            sabrBootstrap: sabrBootstrap
        )
    }

    private static func parseStreamCandidates(
        _ formats: [[String: Any]]?,
        root: [String: Any],
        fallbackURL: String,
        isHls: Bool = false,
        isSabr: Bool = false,
        sabrUstreamerConfig: String? = nil
    ) async -> [StreamCandidate] {
        guard let formats else { return [] }
        var parsed: [StreamCandidate] = []
        parsed.reserveCapacity(formats.count)
        for format in formats {
            if let candidate = await parseStreamCandidate(
                format: format,
                root: root,
                fallbackURL: fallbackURL,
                isHls: isHls,
                isSabr: isSabr,
                sabrUstreamerConfig: sabrUstreamerConfig
            ) {
                parsed.append(candidate)
            }
        }
        return parsed
    }

    private static func parseStreamCandidate(
        format: [String: Any],
        root: [String: Any],
        fallbackURL: String? = nil,
        isHls: Bool = false,
        isSabr: Bool = false,
        sabrUstreamerConfig: String? = nil
    ) async -> StreamCandidate? {
        var directUrl = format["url"] as? String
        let cipherPayload = (format["signatureCipher"] as? String) ?? (format["cipher"] as? String)

        if directUrl == nil, let cipher = cipherPayload, !cipher.isEmpty {
            directUrl = await YoutubeCipher.shared.resolveUrl(cipher: cipher, root: root)
        }

        guard let url = directUrl ?? fallbackURL, !url.isEmpty else { return nil }

        let mimeTypeRaw = format["mimeType"] as? String ?? ""
        let parsedMimeType = mimeTypeRaw.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        let mimeType = isHls && parsedMimeType.isEmpty ? "application/x-mpegURL" : parsedMimeType
        var codecs: String?
        if let range1 = mimeTypeRaw.range(of: "codecs=\""), let range2 = mimeTypeRaw[range1.upperBound...].range(of: "\"") {
            codecs = String(mimeTypeRaw[range1.upperBound..<range2.lowerBound])
        }

        let isAudio = mimeType.hasPrefix("audio/") || (isHls && !mimeType.hasPrefix("video/"))
            || format["audioQuality"] != nil || format["audioSampleRate"] != nil
        let isVideo = mimeType.hasPrefix("video/")
        let itag = (format["itag"] as? NSNumber)?.int32Value ?? 0
        let bitrate = (format["bitrate"] as? NSNumber)?.int64Value ?? 0
        let avgBitrate = (format["averageBitrate"] as? NSNumber)?.int64Value ?? bitrate
        let width = (format["width"] as? NSNumber)?.int32Value
        let height = (format["height"] as? NSNumber)?.int32Value
        let contentLength = (format["contentLength"] as? NSNumber)?.int64Value
        let quality = format["quality"] as? String ?? ""
        let qualityLabel = format["qualityLabel"] as? String
        let fps = (format["fps"] as? NSNumber)?.int32Value
        let approxDuration = format["approxDurationMs"] as? String
        let sampleRate = (format["audioSampleRate"] as? NSNumber)?.int32Value
        let channels = (format["audioChannels"] as? NSNumber)?.int32Value

        return StreamCandidate(
            url: url,
            itag: itag,
            mimeType: mimeType,
            codecs: codecs,
            bitrate: bitrate,
            averageBitrate: avgBitrate > 0 ? avgBitrate : bitrate,
            width: width,
            height: height,
            contentLength: contentLength,
            quality: quality,
            qualityLabel: qualityLabel,
            fps: fps,
            approxDurationMs: approxDuration,
            audioSampleRate: sampleRate,
            audioChannels: channels,
            isAudio: isAudio,
            isVideo: isVideo,
            isHls: isHls,
            isSabr: isSabr,
            sabrUstreamerConfig: sabrUstreamerConfig
        )
    }
}
