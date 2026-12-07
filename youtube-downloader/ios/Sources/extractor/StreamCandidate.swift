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
    public let sabrUstreamerConfig: String?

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
        isSabr: Bool = false,
        sabrUstreamerConfig: String? = nil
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
        self.sabrUstreamerConfig = sabrUstreamerConfig
    }
}
