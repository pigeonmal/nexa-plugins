import Foundation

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
