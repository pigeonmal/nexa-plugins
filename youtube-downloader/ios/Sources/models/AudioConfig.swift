import Foundation

public struct AudioConfig: Sendable {
    public let loudnessDb: Double?
    public let perceptualLoudnessDb: Double?

    public init(loudnessDb: Double? = nil, perceptualLoudnessDb: Double? = nil) {
        self.loudnessDb = loudnessDb
        self.perceptualLoudnessDb = perceptualLoudnessDb
    }
}
