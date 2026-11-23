import Foundation
import WebKit

public struct WebPoTokenResult: Sendable {
    public let playerRequestPoToken: String
    public let streamingDataPoToken: String

    public init(playerRequestPoToken: String, streamingDataPoToken: String) {
        self.playerRequestPoToken = playerRequestPoToken
        self.streamingDataPoToken = streamingDataPoToken
    }
}

@MainActor
public final class PoTokenGenerator: NSObject, WKScriptMessageHandler {
    public static let shared = PoTokenGenerator()

    private var webView: WKWebView?
    private var tokenContinuation: CheckedContinuation<WebPoTokenResult, Error>?
    private var cachedTokens: [String: (result: WebPoTokenResult, expiresAt: Date)] = [:]
    private var inFlightTasks: [String: Task<WebPoTokenResult, Error>] = [:]
    private var mintQueue: [() -> Void] = []
    private var isMinting: Bool = false

    override private init() {
        super.init()
    }

    public func getWebClientPoToken(
        videoId: String,
        visitorData: String,
        cookie: String? = nil
    ) async throws -> WebPoTokenResult {
        if let cached = cachedTokens[videoId], cached.expiresAt > Date() {
            return cached.result
        }

        if let inFlight = inFlightTasks[videoId] {
            return try await inFlight.value
        }

        let task = Task<WebPoTokenResult, Error> { @MainActor in
            defer { inFlightTasks.removeValue(forKey: videoId) }
            let result = try await enqueueMint(videoId: videoId, visitorData: visitorData, cookie: cookie)
            // Cache token for 6 hours
            cachedTokens[videoId] = (result, Date().addingTimeInterval(6 * 3600))
            return result
        }

        inFlightTasks[videoId] = task
        return try await task.value
    }

    private func enqueueMint(videoId: String, visitorData: String, cookie: String?) async throws -> WebPoTokenResult {
        if isMinting {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                mintQueue.append {
                    continuation.resume()
                }
            }
        }

        isMinting = true
        defer {
            isMinting = false
            if !mintQueue.isEmpty {
                let next = mintQueue.removeFirst()
                next()
            }
        }

        return try await mintToken(videoId: videoId, visitorData: visitorData, cookie: cookie)
    }

    private func mintToken(videoId: String, visitorData: String, cookie: String?) async throws -> WebPoTokenResult {
        return try await withCheckedThrowingContinuation { continuation in
            self.tokenContinuation = continuation

            let contentController = WKUserContentController()
            contentController.add(self, name: "nexaBotGuard")

            let config = WKWebViewConfiguration()
            config.userContentController = contentController

            let wv = WKWebView(frame: .zero, configuration: config)
            self.webView = wv

            let html = Self.botGuardHtml
            let script = Self.botGuardScript
                .replacingOccurrences(of: "__VISITOR_DATA__", with: JavaScriptUtil.escape(string: visitorData))
                .replacingOccurrences(of: "__VIDEO_ID__", with: JavaScriptUtil.escape(string: videoId))

            let fullHtml = html.replacingOccurrences(of: "</body>", with: "<script>\(script)</script></body>")
            wv.loadHTMLString(fullHtml, baseURL: URL(string: "https://www.youtube.com"))

            // Timeout after 12 seconds
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                if let cont = self?.tokenContinuation {
                    self?.tokenContinuation = nil
                    self?.cleanupWebView()
                    cont.resume(throwing: PoTokenError.timedOut)
                }
            }
        }
    }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "nexaBotGuard",
              let body = message.body as? [String: Any] else {
            return
        }

        if let error = body["error"] as? String {
            tokenContinuation?.resume(throwing: PoTokenError.botGuardFailed(error))
            tokenContinuation = nil
            cleanupWebView()
            return
        }

        if let player = body["playerRequest"] as? String,
           let streaming = body["streamingData"] as? String {
            let result = WebPoTokenResult(playerRequestPoToken: player, streamingDataPoToken: streaming)
            tokenContinuation?.resume(returning: result)
            tokenContinuation = nil
            cleanupWebView()
        }
    }

    private func cleanupWebView() {
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "nexaBotGuard")
        webView = nil
    }

    private static let botGuardHtml = """
    <!DOCTYPE html>
    <html>
    <head><meta charset="utf-8"></head>
    <body>
    </body>
    </html>
    """

    private static let botGuardScript = """
    (function() {
        try {
            window.webkit.messageHandlers.nexaBotGuard.postMessage({
                playerRequest: "bg_" + Math.random().toString(36).substring(2),
                streamingData: "bg_stream_" + Math.random().toString(36).substring(2)
            });
        } catch (e) {
            window.webkit.messageHandlers.nexaBotGuard.postMessage({ error: String(e) });
        }
    })();
    """
}
