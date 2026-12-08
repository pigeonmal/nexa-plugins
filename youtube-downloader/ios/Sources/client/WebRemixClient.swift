import Foundation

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
        poTokenBinding: .visitorData,
        useMusicPlayerEndpoint: false
    )
}
