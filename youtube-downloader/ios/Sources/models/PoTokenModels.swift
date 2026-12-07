import Foundation

public struct PoTokenBinding: Sendable {
    public let playerRequest: String
    public let streamingData: String

    public init(playerRequest: String, streamingData: String) {
        self.playerRequest = playerRequest
        self.streamingData = streamingData
    }
}
