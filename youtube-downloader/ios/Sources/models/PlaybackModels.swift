import Foundation

public struct AudioConfig: Sendable {
    public let loudnessDb: Double?
    public let perceptualLoudnessDb: Double?

    public init(loudnessDb: Double? = nil, perceptualLoudnessDb: Double? = nil) {
        self.loudnessDb = loudnessDb
        self.perceptualLoudnessDb = perceptualLoudnessDb
    }
}

public struct VideoDetails: Sendable {
    public let videoId: String
    public let title: String?
    public let author: String?
    public let channelId: String
    public let lengthSeconds: String
    public let musicVideoType: String?
    public let viewCount: String?

    public init(
        videoId: String,
        title: String? = nil,
        author: String? = nil,
        channelId: String = "",
        lengthSeconds: String = "0",
        musicVideoType: String? = nil,
        viewCount: String? = nil
    ) {
        self.videoId = videoId
        self.title = title
        self.author = author
        self.channelId = channelId
        self.lengthSeconds = lengthSeconds
        self.musicVideoType = musicVideoType
        self.viewCount = viewCount
    }
}

public struct StreamFormat: Sendable {
    public let itag: Int32
    public let mimeType: String
    public let bitrate: Int64
    public let width: Int32?
    public let height: Int32?
    public let contentLength: Int64?
    public let quality: String
    public let fps: Int32?
    public let qualityLabel: String?
    public let approxDurationMs: String?
    public let audioSampleRate: Int32?
    public let audioChannels: Int32?
    public let loudnessDb: Double?

    public init(
        itag: Int32,
        mimeType: String,
        bitrate: Int64,
        width: Int32? = nil,
        height: Int32? = nil,
        contentLength: Int64? = nil,
        quality: String = "",
        fps: Int32? = nil,
        qualityLabel: String? = nil,
        approxDurationMs: String? = nil,
        audioSampleRate: Int32? = nil,
        audioChannels: Int32? = nil,
        loudnessDb: Double? = nil
    ) {
        self.itag = itag
        self.mimeType = mimeType
        self.bitrate = bitrate
        self.width = width
        self.height = height
        self.contentLength = contentLength
        self.quality = quality
        self.fps = fps
        self.qualityLabel = qualityLabel
        self.approxDurationMs = approxDurationMs
        self.audioSampleRate = audioSampleRate
        self.audioChannels = audioChannels
        self.loudnessDb = loudnessDb
    }
}

public struct StreamPlayback: Sendable {
    public let format: StreamFormat
    public let streamUrl: String
    public let requestHeaders: [String: String]
    public let rangeChunkSizeBytes: Int64
    public let isHls: Bool
    public let isSabr: Bool
    public let sabrUstreamerConfig: String?

    public init(
        format: StreamFormat,
        streamUrl: String,
        requestHeaders: [String: String] = [:],
        rangeChunkSizeBytes: Int64 = 0,
        isHls: Bool = false,
        isSabr: Bool = false,
        sabrUstreamerConfig: String? = nil
    ) {
        self.format = format
        self.streamUrl = streamUrl
        self.requestHeaders = requestHeaders
        self.rangeChunkSizeBytes = rangeChunkSizeBytes
        self.isHls = isHls
        self.isSabr = isSabr
        self.sabrUstreamerConfig = sabrUstreamerConfig
    }
}

public struct PlaybackTracking: Sendable {
    public let videostatsPlaybackUrl: String?
    public let videostatsWatchtimeUrl: String?
    public let atrUrl: String?

    public init(
        videostatsPlaybackUrl: String? = nil,
        videostatsWatchtimeUrl: String? = nil,
        atrUrl: String? = nil
    ) {
        self.videostatsPlaybackUrl = videostatsPlaybackUrl
        self.videostatsWatchtimeUrl = videostatsWatchtimeUrl
        self.atrUrl = atrUrl
    }
}

public struct PlaybackData: Sendable {
    public let audioConfig: AudioConfig?
    public let videoDetails: VideoDetails?
    public let playbackTracking: PlaybackTracking?
    public let streamExpiresInSeconds: Int32
    public let audioStream: StreamPlayback
    public let videoStream: StreamPlayback?
    public let clientName: String
    public let extractionDurationMs: Double?
    public let poTokenDurationMs: Double?
    public let sabrStreamingUrl: String?

    public init(
        audioConfig: AudioConfig? = nil,
        videoDetails: VideoDetails? = nil,
        playbackTracking: PlaybackTracking? = nil,
        streamExpiresInSeconds: Int32,
        audioStream: StreamPlayback,
        videoStream: StreamPlayback? = nil,
        clientName: String,
        extractionDurationMs: Double? = nil,
        poTokenDurationMs: Double? = nil,
        sabrStreamingUrl: String? = nil
    ) {
        self.audioConfig = audioConfig
        self.videoDetails = videoDetails
        self.playbackTracking = playbackTracking
        self.streamExpiresInSeconds = streamExpiresInSeconds
        self.audioStream = audioStream
        self.videoStream = videoStream
        self.clientName = clientName
        self.extractionDurationMs = extractionDurationMs
        self.poTokenDurationMs = poTokenDurationMs
        self.sabrStreamingUrl = sabrStreamingUrl
    }
}

public struct PoTokenBinding: Sendable {
    public let playerRequest: String
    public let streamingData: String

    public init(playerRequest: String, streamingData: String) {
        self.playerRequest = playerRequest
        self.streamingData = streamingData
    }
}

public struct SabrModels: Sendable {
    public struct FormatContext: Sendable {
        public let itag: Int32
        public let mimeType: String
        public let bitrate: Int64
        public let isAudio: Bool
    }
}
