import Foundation

public struct SabrPart: Sendable {
    public static let typeMediaHeader = 20
    public static let typeMedia = 21
    public static let typeMediaEnd = 22

    public let type: Int
    public let payload: Data

    public init(type: Int, payload: Data) {
        self.type = type
        self.payload = payload
    }
}

public struct SabrMediaHeader: Sendable {
    public let itag: Int32
    public let videoId: String?
    public let sequenceNumber: Int64
    public let isInitSegment: Bool
    public let contentLength: Int64
    public let startDataRange: Int64

    public init(
        itag: Int32,
        videoId: String?,
        sequenceNumber: Int64,
        isInitSegment: Bool,
        contentLength: Int64,
        startDataRange: Int64
    ) {
        self.itag = itag
        self.videoId = videoId
        self.sequenceNumber = sequenceNumber
        self.isInitSegment = isInitSegment
        self.contentLength = contentLength
        self.startDataRange = startDataRange
    }
}

public struct SabrChunk: Sendable {
    public let header: SabrMediaHeader?
    public let data: Data
    public let isEnd: Bool

    public init(header: SabrMediaHeader?, data: Data, isEnd: Bool) {
        self.header = header
        self.data = data
        self.isEnd = isEnd
    }
}

public struct SabrBootstrap: Sendable {
    public let serverAbrStreamingUrl: String
    public let videoPlaybackUstreamerConfig: String?

    public init(serverAbrStreamingUrl: String, videoPlaybackUstreamerConfig: String?) {
        self.serverAbrStreamingUrl = serverAbrStreamingUrl
        self.videoPlaybackUstreamerConfig = videoPlaybackUstreamerConfig
    }
}
