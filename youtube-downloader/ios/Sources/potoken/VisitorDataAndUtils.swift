import Foundation

public enum PoTokenError: Error, LocalizedError {
    case botGuardFailed(String)
    case timedOut
    case webViewUnavailable
    case invalidVisitorData

    public var errorDescription: String? {
        switch self {
        case let .botGuardFailed(msg): return "BotGuard failed: \(msg)"
        case .timedOut: return "PoToken generation timed out"
        case .webViewUnavailable: return "WebView is unavailable"
        case .invalidVisitorData: return "Visitor data is invalid or empty"
        }
    }
}

public enum TokenLog {
    public static func d(_ message: String) {
        #if DEBUG
        // Debug token logging omitted in release
        #endif
    }
    public static func e(_ message: String, error: Error? = nil) {
        #if DEBUG
        // Token error logging
        #endif
    }
}

public enum JavaScriptUtil {
    public static func escape(string: String) -> String {
        return string
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }

    public static func toURLBase64(data: Data) -> String {
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }
}

public enum VisitorDataFetcher {
    private static let swJsUrl = "https://www.youtube.com/sw.js_data"
    private static let fallbackMusicUrl = "https://music.youtube.com"

    public static func fetchVisitorData(userAgent: String) async -> String? {
        // Fast path: sw.js_data
        if let fast = await fetchFromServiceWorker(userAgent: userAgent), !fast.isEmpty {
            return fast
        }
        // Fallback: scrape music.youtube.com
        return await fetchFromMusicWeb(userAgent: userAgent)
    }

    private static func fetchFromServiceWorker(userAgent: String) async -> String? {
        guard let url = URL(string: swJsUrl) else { return nil }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json,text/plain,*/*", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

        guard let (data, response) = try? await NexaNetwork.sharedURLSession.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }

        // sw.js_data returns anti-XSSI header on line 1, JSON on line 2+
        let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true)
        guard lines.count > 1, let jsonData = lines[1].data(using: .utf8) else { return nil }
        guard let root = try? JSONSerialization.jsonObject(with: jsonData) as? [Any],
              let arr0 = root.first as? [Any],
              arr0.count > 2, let arr2 = arr0[2] as? [Any],
              let inner0 = arr2.first as? [Any],
              let item0 = inner0.first as? [Any],
              item0.count > 13, let visitorData = item0[13] as? String, !visitorData.isEmpty else {
            return nil
        }
        return visitorData
    }

    private static func fetchFromMusicWeb(userAgent: String) async -> String? {
        guard let url = URL(string: fallbackMusicUrl) else { return nil }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

        guard let (data, response) = try? await NexaNetwork.sharedURLSession.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }

        let pattern = #""(?:VISITOR_DATA|visitorData)"\s*:\s*"([^"]+)""#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }
}
