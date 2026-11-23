import Foundation

public struct StreamCandidate: Sendable {
    public let url: String
    public let itag: Int32
    public let mimeType: String
    public let codecs: String?
    public let bitrate: Int64
    public let averageBitrate: Int64
    public let width: Int32?
    public let height: Int32?
    public let contentLength: Int64?
    public let quality: String
    public let qualityLabel: String?
    public let fps: Int32?
    public let approxDurationMs: String?
    public let audioSampleRate: Int32?
    public let audioChannels: Int32?
    public let isAudio: Bool
    public let isVideo: Bool
    public let isHls: Bool
    public let isSabr: Bool

    public init(
        url: String,
        itag: Int32,
        mimeType: String,
        codecs: String? = nil,
        bitrate: Int64,
        averageBitrate: Int64,
        width: Int32? = nil,
        height: Int32? = nil,
        contentLength: Int64? = nil,
        quality: String = "",
        qualityLabel: String? = nil,
        fps: Int32? = nil,
        approxDurationMs: String? = nil,
        audioSampleRate: Int32? = nil,
        audioChannels: Int32? = nil,
        isAudio: Bool,
        isVideo: Bool,
        isHls: Bool = false,
        isSabr: Bool = false
    ) {
        self.url = url
        self.itag = itag
        self.mimeType = mimeType
        self.codecs = codecs
        self.bitrate = bitrate
        self.averageBitrate = averageBitrate
        self.width = width
        self.height = height
        self.contentLength = contentLength
        self.quality = quality
        self.qualityLabel = qualityLabel
        self.fps = fps
        self.approxDurationMs = approxDurationMs
        self.audioSampleRate = audioSampleRate
        self.audioChannels = audioChannels
        self.isAudio = isAudio
        self.isVideo = isVideo
        self.isHls = isHls
        self.isSabr = isSabr
    }
}

public enum StreamSelector {
    public static func selectAudio(candidates: [StreamCandidate], quality: AudioQuality) -> StreamCandidate? {
        let audioOnly = candidates.filter { $0.isAudio && !$0.isVideo }
        let pool = !audioOnly.isEmpty ? audioOnly : candidates.filter { $0.isAudio }
        guard !pool.isEmpty else { return nil }

        switch quality {
        case .low:
            return pool.min { a, b in
                let bA = a.averageBitrate > 0 ? a.averageBitrate : a.bitrate
                let bB = b.averageBitrate > 0 ? b.averageBitrate : b.bitrate
                return bA < bB
            }
        case .high, .auto:
            return pool.max { a, b in audioScore(a) < audioScore(b) }
        }
    }

    public static func selectVideo(
        candidates: [StreamCandidate],
        quality: VideoQuality,
        isMetered: Bool
    ) -> StreamCandidate? {
        let videoPool = candidates.filter { $0.isVideo && ($0.height ?? 0) > 0 }
        guard !videoPool.isEmpty else { return nil }

        let targetHeight = quality.height > 0 ? quality.height : (isMetered ? 720 : 1080)
        let bounded = videoPool.filter { ($0.height ?? 0) <= targetHeight }
        let pool = !bounded.isEmpty ? bounded : videoPool

        return pool.max { a, b in
            let hA = a.height ?? 0
            let hB = b.height ?? 0
            if hA != hB { return hA < hB }
            let mp4A = a.mimeType.localizedCaseInsensitiveContains("mp4") ? 1 : 0
            let mp4B = b.mimeType.localizedCaseInsensitiveContains("mp4") ? 1 : 0
            if mp4A != mp4B { return mp4A < mp4B }
            return a.bitrate < b.bitrate
        }
    }

    private static func audioScore(_ candidate: StreamCandidate) -> Int64 {
        let bitrate = candidate.averageBitrate > 0 ? candidate.averageBitrate : candidate.bitrate
        var bonus: Int64 = 0
        if candidate.mimeType.localizedCaseInsensitiveContains("webm") || (candidate.codecs?.lowercased().contains("opus") == true) {
            bonus += 25_000
        } else if candidate.mimeType.localizedCaseInsensitiveContains("mp4") || (candidate.codecs?.lowercased().contains("mp4a") == true) {
            bonus += 10_000
        }
        let sampleRateBonus = Int64((candidate.audioSampleRate ?? 44100) / 1000) * 100
        return bitrate + bonus + sampleRateBonus
    }
}
