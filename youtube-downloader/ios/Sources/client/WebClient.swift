import Foundation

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
