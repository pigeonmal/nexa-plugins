import Foundation

public struct VideoQuality: Sendable, Hashable, Equatable {
    public let height: Int32

    public init(height: Int32) {
        self.height = height
    }

    public static let auto = VideoQuality(height: -1)
    public static let quality144p = VideoQuality(height: 144)
    public static let quality240p = VideoQuality(height: 240)
    public static let quality360p = VideoQuality(height: 360)
    public static let quality480p = VideoQuality(height: 480)
    public static let quality720p = VideoQuality(height: 720)
    public static let quality1080p = VideoQuality(height: 1080)
    public static let quality1440p = VideoQuality(height: 1440)
    public static let quality2160p = VideoQuality(height: 2160)

    public static func fromHeight(_ height: Int32) -> VideoQuality {
        switch height {
        case 144: return .quality144p
        case 240: return .quality240p
        case 360: return .quality360p
        case 480: return .quality480p
        case 720: return .quality720p
        case 1080: return .quality1080p
        case 1440: return .quality1440p
        case 2160: return .quality2160p
        default: return VideoQuality(height: height)
        }
    }
}
