import Foundation

enum PoTokenException: Error, LocalizedError {
    case invalidChallenge
    case invalidIntegrityResponse
    case requestFailed
    case webViewUnavailable
    case timedOut
    case javascriptFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidChallenge: return "YouTube returned an invalid BotGuard challenge"
        case .invalidIntegrityResponse: return "YouTube returned an invalid BotGuard integrity response"
        case .requestFailed: return "The BotGuard request failed"
        case .webViewUnavailable: return "The BotGuard WebView is unavailable"
        case .timedOut: return "BotGuard token generation timed out"
        case let .javascriptFailed(message): return "BotGuard JavaScript failed: \(message)"
        }
    }
}

public enum PoTokenError: Error, LocalizedError {
    case botGuardFailed(String)
    case timedOut
    case webViewUnavailable
    case invalidVisitorData

    public var errorDescription: String? {
        switch self {
        case let .botGuardFailed(message): return "BotGuard failed: \(message)"
        case .timedOut: return "PoToken generation timed out"
        case .webViewUnavailable: return "WebView is unavailable"
        case .invalidVisitorData: return "Visitor data is invalid or empty"
        }
    }
}
