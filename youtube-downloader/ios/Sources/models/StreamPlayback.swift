import Foundation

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
