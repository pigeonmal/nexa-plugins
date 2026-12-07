import Foundation

public enum SabrBootstrapFactory {
    public static func createFromRoot(root: [String: Any]) -> SabrBootstrap? {
        guard let streamingData = root["streamingData"] as? [String: Any],
              let url = streamingData["serverAbrStreamingUrl"] as? String, !url.isEmpty else {
            return nil
        }
        let ustreamer = streamingData["videoPlaybackUstreamerConfig"] as? String
        return SabrBootstrap(serverAbrStreamingUrl: url, videoPlaybackUstreamerConfig: ustreamer)
    }
}
