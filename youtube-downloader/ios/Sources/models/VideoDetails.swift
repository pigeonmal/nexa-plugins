import Foundation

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
