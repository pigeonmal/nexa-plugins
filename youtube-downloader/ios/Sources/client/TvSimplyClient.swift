import Foundation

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
        poTokenBinding: .visitorData,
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
        poTokenBinding: .visitorData,
        includeUserAgentInContext: true,
        useMusicPlayerEndpoint: false
    )
}
