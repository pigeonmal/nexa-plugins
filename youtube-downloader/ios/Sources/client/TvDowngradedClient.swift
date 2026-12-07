import Foundation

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
