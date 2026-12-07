import Foundation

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
