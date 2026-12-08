import Foundation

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
