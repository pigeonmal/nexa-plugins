import Foundation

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
