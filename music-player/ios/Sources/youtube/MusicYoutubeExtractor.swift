import CryptoKit
import Foundation

struct MusicYoutubeStreamInfo: Sendable {
    let streamURL: String
    let loudnessDb: Double?
    let headers: [String: String]
    let isHLS: Bool
    let durationSeconds: Double?
}

@MainActor
final class MusicYoutubeExtractor {
    static let shared = MusicYoutubeExtractor()

    private struct CacheEntry {
        let info: MusicYoutubeStreamInfo
        let expiresAt: Date
    }

    private let session: URLSession
    private var cache: [String: CacheEntry] = [:]
    private var cookie: String?
    private var visitorData: String?

    private init() {
        session = NexaNetwork.sharedURLSession
    }

    func setAuth(cookie: String?, visitorData: String?) {
        self.cookie = cookie?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        self.visitorData = visitorData?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        cache.removeAll()
    }

    func resolve(videoId: String) async throws -> MusicYoutubeStreamInfo {
        if let cached = cache[videoId], cached.expiresAt > Date() {
            return cached.info
        }

        let info = try await extractFromApi(videoId: videoId)
        cache[videoId] = CacheEntry(info: info, expiresAt: Date().addingTimeInterval(3600))
        return info
    }

    private func extractFromApi(videoId: String) async throws -> MusicYoutubeStreamInfo {
        let endpoint = "https://www.youtube.com/youtubei/v1/player?prettyPrint=false"
        guard let url = URL(string: endpoint) else {
            throw ExtractionError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        if let cookie {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }

        var clientContext: [String: Any] = [
            "clientName": "WEB",
            "clientVersion": "2.20240101.00.00",
            "hl": "en",
            "gl": "US",
        ]
        if let visitorData {
            clientContext["visitorData"] = visitorData
        }

        let body: [String: Any] = [
            "videoId": videoId,
            "context": ["client": clientContext],
            "playbackContext": [
                "contentPlaybackContext": [
                    "html5Preference": "HTML5_PREF_WANTS",
                ],
            ],
        ]

        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200..<300).contains(httpResponse.statusCode) else {
            throw ExtractionError.httpFailed
        }

        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ExtractionError.invalidResponse
        }

        var loudnessDb: Double?
        if let audioConfig = json["audioConfig"] as? [String: Any] {
            loudnessDb = audioConfig["loudnessDb"] as? Double
        }

        var durationSec: Double?
        if let videoDetails = json["videoDetails"] as? [String: Any] {
            if let lenStr = videoDetails["lengthSeconds"] as? String {
                durationSec = Double(lenStr)
            }
        }

        guard let streamingData = json["streamingData"] as? [String: Any] else {
            throw ExtractionError.noStreamingData
        }

        var candidates: [[String: Any]] = []
        if let adaptiveFormats = streamingData["adaptiveFormats"] as? [[String: Any]] {
            candidates.append(contentsOf: adaptiveFormats.filter {
                ($0["mimeType"] as? String)?.contains("audio") == true
            })
        }
        if candidates.isEmpty, let formats = streamingData["formats"] as? [[String: Any]] {
            candidates.append(contentsOf: formats)
        }

        let sorted = candidates.sorted {
            let b1 = ($0["bitrate"] as? Int64) ?? 0
            let b2 = ($1["bitrate"] as? Int64) ?? 0
            return b1 > b2
        }

        guard let chosen = sorted.first, let streamURL = chosen["url"] as? String else {
            if let hlsUrl = streamingData["hlsManifestUrl"] as? String {
                return MusicYoutubeStreamInfo(
                    streamURL: hlsUrl,
                    loudnessDb: loudnessDb,
                    headers: [:],
                    isHLS: true,
                    durationSeconds: durationSec
                )
            }
            throw ExtractionError.noStreamUrl
        }

        return MusicYoutubeStreamInfo(
            streamURL: streamURL,
            loudnessDb: loudnessDb,
            headers: ["User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)"],
            isHLS: false,
            durationSeconds: durationSec
        )
    }

    private enum ExtractionError: Error {
        case invalidURL
        case httpFailed
        case invalidResponse
        case noStreamingData
        case noStreamUrl
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
