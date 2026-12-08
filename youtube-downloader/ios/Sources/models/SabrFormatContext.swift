import Foundation

public struct SabrModels: Sendable {
    public struct FormatContext: Sendable {
        public let itag: Int32
        public let mimeType: String
        public let bitrate: Int64
        public let isAudio: Bool
    }
}
