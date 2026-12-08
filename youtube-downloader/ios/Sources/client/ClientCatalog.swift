import Foundation

public enum ClientCatalog {
    public static let anonymousClients: [YouTubeClient] = [
        VisionOsClient.visionOS,
        VisionOsClient.visionOS_0_1,
        AndroidVrClient.androidVR_1_65_10,
        AndroidVrClient.androidVR_1_61_48,
        AndroidVrClient.androidVR_1_43_32,
        AndroidClient.android,
        IosClient.ios,
        IosClient.ipados,
        TvSimplyClient.tvhtml5Simply,
        TvSimplyClient.tvhtml5Embedded,
        WebClient.web,
        MWebClient.mweb
    ]

    public static let authenticatedClients: [YouTubeClient] = [
        WebRemixClient.webRemix,
        TvSimplyClient.tvhtml5Embedded,
        TvSimplyClient.tvhtml5Simply,
        AndroidClient.android,
        MWebClient.mweb,
        WebClient.web
    ]

    public static func getClients(cookie: String?, authenticatedOnly: Bool, excludedClientNames: Set<String>) -> [YouTubeClient] {
        let list: [YouTubeClient]
        if authenticatedOnly {
            list = authenticatedClients
        } else {
            let hasCookie = !(cookie ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            list = anonymousClients + (hasCookie ? authenticatedClients : [])
        }
        return list.filter { !excludedClientNames.contains($0.clientName) }
    }
}
