import Foundation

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
