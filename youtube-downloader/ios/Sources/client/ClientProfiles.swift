import Foundation

public enum IosClient {
    private static let iosUserAgent = "com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 17_5_1 like Mac OS X; en_US)"
    private static let ipadUserAgent = "com.google.ios.youtube/21.26.4 (iPad7,6; U; CPU iPadOS 17_7_10 like Mac OS X; en-US)"

    public static let ios = YouTubeClient(
        clientName: "IOS",
        clientVersion: "21.26.4",
        clientId: "5",
        userAgent: iosUserAgent,
        osName: "iOS",
        osVersion: "17.5.1.21F90",
        deviceMake: "Apple",
        deviceModel: "iPhone16,2",
        platform: "MOBILE",
        friendlyName: "iOS",
        loginSupported: true,
        useSignatureTimestamp: false,
        recommendPoToken: true,
        useMusicPlayerEndpoint: false
    )

    public static let ipados = YouTubeClient(
        clientName: "IOS",
        clientVersion: "21.26.4",
        clientId: "5",
        userAgent: ipadUserAgent,
        osName: "iPadOS",
        osVersion: "17.7.10.21H450",
        deviceMake: "Apple",
        deviceModel: "iPad7,6",
        platform: "TABLET",
        friendlyName: "iPadOS",
        loginSupported: true,
        useSignatureTimestamp: false,
        recommendPoToken: true,
        includeUserAgentInContext: true,
        useMusicPlayerEndpoint: false
    )
}

public enum AndroidClient {
    private static let androidUserAgent = "com.google.android.youtube/21.26.364 (Linux; U; Android 11) gzip"

    public static let android = YouTubeClient(
        clientName: "ANDROID",
        clientVersion: "21.26.364",
        clientId: "3",
        userAgent: androidUserAgent,
        osName: "Android",
        osVersion: "11",
        androidSdkVersion: "30",
        friendlyName: "Android 21.26.364",
        loginSupported: false,
        useSignatureTimestamp: false,
        recommendPoToken: true,
        includeUserAgentInContext: true
    )
}

public enum TvSimplyClient {
    private static let tvUserAgent = "Mozilla/5.0 (Linux armv7l; Android 12) Cobalt/25.lts.30.1034943-gold (unlike Gecko) v8/8.8.278.8-bstar gles Starboard/15, sabrina_TV_cord_release/STTE.231215.005 (Google, Chromecast HD, Wireless)"

    public static let tvhtml5Simply = YouTubeClient(
        clientName: "TVHTML5_SIMPLY",
        clientVersion: "1.0",
        clientId: "75",
        userAgent: tvUserAgent,
        osName: "Android",
        osVersion: "12",
        deviceMake: "Google",
        deviceModel: "Chromecast HD",
        platform: "TV",
        friendlyName: "TV HTML5 Simply",
        loginSupported: false,
        useSignatureTimestamp: true,
        useWebPoTokens: true,
        requirePoToken: false,
        recommendPoToken: true,
        includeUserAgentInContext: true,
        useMusicPlayerEndpoint: false
    )

    public static let tvhtml5Embedded = YouTubeClient(
        clientName: "TVHTML5_SIMPLY",
        clientVersion: "1.0",
        clientId: "75",
        userAgent: tvUserAgent,
        osName: "Android",
        osVersion: "12",
        deviceMake: "Google",
        deviceModel: "Chromecast HD",
        platform: "TV",
        friendlyName: "TV HTML5 Embedded",
        loginSupported: false,
        useSignatureTimestamp: true,
        isEmbedded: true,
        useWebPoTokens: true,
        requirePoToken: false,
        recommendPoToken: true,
        includeUserAgentInContext: true,
        useMusicPlayerEndpoint: false
    )
}

public enum TvHtml5Client {
    private static let tvUserAgent = "Mozilla/5.0 (Linux arm64-v8a; Android 12) Cobalt/25.lts.30.1034943-gold (unlike Gecko) v8/8.8.278.8-bstar gles Starboard/15, Sony_ATV3_EU/UR2_4K (Sony, BRAVIA 4K UR2, Wired)"

    public static let tvhtml5 = YouTubeClient(
        clientName: "TVHTML5",
        clientVersion: "7.20260707.07.00",
        clientId: "7",
        userAgent: tvUserAgent,
        osName: "Android",
        osVersion: "12",
        deviceMake: "Sony",
        deviceModel: "BRAVIA 4K UR2",
        platform: "TV",
        friendlyName: "TV HTML5",
        loginSupported: true,
        useSignatureTimestamp: true,
        useWebPoTokens: true,
        requirePoToken: true,
        includeUserAgentInContext: true
    )
}

public enum TvDowngradedClient {
    private static let tvUserAgent = "Mozilla/5.0 (SMART-TV; LINUX; Tizen 7.0) Cobalt/25.lts.30.1034943-gold (unlike Gecko), PONTUSM_TV_PONTUSM_2024/1120.6 (Samsung, QA65LS03DAWXXY, Wired)"

    public static let tvhtml5Downgraded = YouTubeClient(
        clientName: "TVHTML5",
        clientVersion: "5.20260707",
        clientId: "7",
        userAgent: tvUserAgent,
        osName: "Tizen",
        osVersion: "7.0",
        deviceMake: "Samsung",
        deviceModel: "QA65LS03DAWXXY",
        platform: "TV",
        friendlyName: "TV HTML5 Downgraded",
        loginSupported: true,
        useSignatureTimestamp: true,
        useWebPoTokens: true,
        requirePoToken: true,
        includeUserAgentInContext: true
    )
}

public enum WebClient {
    private static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    public static let web = YouTubeClient(
        clientName: "WEB",
        clientVersion: "2.20260708.00.00",
        clientId: "1",
        userAgent: userAgent,
        friendlyName: "Web",
        loginSupported: true,
        useSignatureTimestamp: true,
        useWebPoTokens: true,
        recommendPoToken: true
    )

    public static let webEmbedded = YouTubeClient(
        clientName: "WEB_EMBEDDED_PLAYER",
        clientVersion: "2.20260708.00.00",
        clientId: "56",
        userAgent: userAgent,
        friendlyName: "Web Embedded",
        loginSupported: true,
        useSignatureTimestamp: true,
        isEmbedded: true,
        useWebPoTokens: true,
        recommendPoToken: true
    )
}

public enum MWebClient {
    private static let userAgent = "Mozilla/5.0 (iPad; CPU OS 16_7_10 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1,gzip(gfe)"

    public static let mweb = YouTubeClient(
        clientName: "MWEB",
        clientVersion: "2.20260708.05.00",
        clientId: "2",
        userAgent: userAgent,
        friendlyName: "Mobile Web",
        loginSupported: true,
        useSignatureTimestamp: true,
        useWebPoTokens: true,
        recommendPoToken: true,
        includeUserAgentInContext: true
    )
}

public enum WebRemixClient {
    private static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    public static let webRemix = YouTubeClient(
        clientName: "WEB_REMIX",
        clientVersion: "1.20260707.12.00",
        clientId: "67",
        userAgent: userAgent,
        friendlyName: "Web Remix",
        loginSupported: true,
        useSignatureTimestamp: true,
        useWebPoTokens: true,
        recommendPoToken: true,
        useMusicPlayerEndpoint: false
    )
}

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
