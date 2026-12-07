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

/// Mints visitor and video bound PoTokens with YouTube's BotGuard challenge.
/// The first token in a BotGuard session is always bound to visitorData.
@MainActor
public final class PoTokenGenerator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    public static let shared = PoTokenGenerator()

    private struct CachedToken {
        let value: String
        let expiresAtUptime: TimeInterval
    }

    private var webView: WKWebView?
    private var sessionKey: String?
    private var streamingToken: String?
    private var integrityTokenExpiresAt: TimeInterval?
    private var pendingNavigation: CheckedContinuation<Void, Error>?
    private var pendingMessage: CheckedContinuation<String, Error>?
    private var pendingMessageStage: String?
    private var timeoutTask: Task<Void, Never>?
    private var mintLockHeld = false
    private var mintWaiters: [CheckedContinuation<Void, Never>] = []
    private var cachedTokens: [String: CachedToken] = [:]
    private var cachedTokenOrder: [String] = []

    private static let log = TokenLog.tag("PoTokenGenerator")

    override private init() {
        super.init()
    }

    public func getWebClientPoToken(
        videoId: String,
        visitorData: String,
        cookie: String? = nil,
        poTokenBinding: PoTokenBindingKind = .videoID
    ) async throws -> WebPoTokenResult {
        guard !visitorData.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PoTokenError.invalidVisitorData
        }

        await acquireMintLock()
        defer { releaseMintLock() }

        let key = makeSessionKey(visitorData: visitorData, cookie: cookie)
        do {
            if sessionKey != key || webView == nil || streamingToken == nil ||
                (integrityTokenExpiresAt.map { $0 <= Self.nowUptime } ?? true) {
                try await createSession(visitorData: visitorData, cookie: cookie, key: key)
            }

            guard let streamToken = streamingToken else {
                throw PoTokenError.webViewUnavailable
            }
            if poTokenBinding == .visitorData {
                return WebPoTokenResult(
                    playerRequestPoToken: streamToken,
                    streamingDataPoToken: streamToken
                )
            }

            let tokenKey = "\(key)\u{0}\(videoId)"
            if let cached = cachedTokens[tokenKey], cached.expiresAtUptime > Self.nowUptime {
                return WebPoTokenResult(
                    playerRequestPoToken: cached.value,
                    streamingDataPoToken: streamToken
                )
            }
            cachedTokens.removeValue(forKey: tokenKey)
            cachedTokenOrder.removeAll { $0 == tokenKey }

            let videoToken = try await generatePoToken(identifier: videoId)
            cachedTokens[tokenKey] = CachedToken(value: videoToken, expiresAtUptime: Self.nowUptime + Self.playerTokenCacheTTL)
            cachedTokenOrder.append(tokenKey)
            while cachedTokenOrder.count > Self.maxCachedPlayerTokens {
                cachedTokens.removeValue(forKey: cachedTokenOrder.removeFirst())
            }
            return WebPoTokenResult(
                playerRequestPoToken: videoToken,
                streamingDataPoToken: streamToken
            )
        } catch {
            Self.log.e("BotGuard token generation failed", error: error)
            await clearSession()
            throw error
        }
    }

    public func prewarm(visitorData: String, cookie: String? = nil) async {
        guard !visitorData.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        await acquireMintLock()
        defer { releaseMintLock() }
        let key = makeSessionKey(visitorData: visitorData, cookie: cookie)
        if sessionKey == key, streamingToken != nil,
           integrityTokenExpiresAt.map({ $0 > Self.nowUptime }) == true {
            return
        }
        do {
            Self.log.d("Starting BotGuard WebView")
            try await createSession(visitorData: visitorData, cookie: cookie, key: key)
        } catch {
            Self.log.e("BotGuard prewarm failed", error: error)
            await clearSession()
        }
    }

    public func close() async {
        await acquireMintLock()
        defer { releaseMintLock() }
        await clearSession()
    }

    private func createSession(visitorData: String, cookie: String?, key: String) async throws {
        await clearSession()
        let contentController = WKUserContentController()
        contentController.add(self, name: Self.messageHandlerName)

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController = contentController
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.customUserAgent = Self.userAgent
        webView = view

        try await installCookies(cookie, into: view.configuration.websiteDataStore.httpCookieStore)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            pendingNavigation = continuation
            timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: Self.navigationTimeoutNanoseconds)
                guard let self, let pending = self.pendingNavigation else { return }
                self.pendingNavigation = nil
                self.timeoutTask?.cancel()
                pending.resume(throwing: PoTokenError.timedOut)
            }
            view.loadHTMLString(Self.botGuardHTML, baseURL: URL(string: "https://www.youtube.com"))
        }

        let createResponse = try await postBotGuard(
            endpoint: "Create",
            requestData: [Self.requestKey],
            cookie: cookie
        )
        let challenge = try JavaScriptUtil.parseChallengeData(createResponse)
        Self.log.d("BotGuard challenge completed")
        let challengeJson = try Self.jsonLiteral(challenge)
        let challengeScript = """
        runBotGuard(\(challengeJson)).then(function(result) {
          window.webPoSignalOutput = result.webPoSignalOutput;
          window.webkit.messageHandlers.\(Self.messageHandlerName).postMessage({stage:"challenge", value:result.botguardResponse});
        }).catch(function(error) {
          window.webkit.messageHandlers.\(Self.messageHandlerName).postMessage({stage:"error", value:"BotGuard challenge failed"});
        });
        """
        let botGuardResponse = try await evaluateAndWait(challengeScript, stage: "challenge")

        let integrityResponse = try await postBotGuard(
            endpoint: "GenerateIT",
            requestData: [Self.requestKey, botGuardResponse],
            cookie: cookie
        )
        let integrity = try JavaScriptUtil.parseIntegrityTokenData(integrityResponse)
        let integrityScript = "window.integrityToken = new Uint8Array(\(integrity.bytes)); true;"
        _ = try await evaluateJavaScript(integrityScript)

        let streamToken = try await generatePoToken(identifier: visitorData)
        Self.log.d("BotGuard minter ready")
        streamingToken = streamToken
        sessionKey = key
        integrityTokenExpiresAt = Self.nowUptime + max(60, Double(integrity.lifetimeSeconds - 600))
    }

    private func postBotGuard(endpoint: String, requestData: [String], cookie: String?) async throws -> Data {
        guard let url = URL(string: "https://www.youtube.com/api/jnn/v1/\(endpoint)") else {
            throw PoTokenException.requestFailed
        }
        var request = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: requestData)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json+protobuf", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.googleAPIKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("grpc-web-javascript/0.1", forHTTPHeaderField: "x-user-agent")
        if let cookie, !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }

        let (data, response) = try await NexaNetwork.sharedURLSession.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !data.isEmpty,
              data.count <= Self.maxBotGuardResponseBytes else {
            throw PoTokenException.requestFailed
        }
        Self.log.d("BotGuard request succeeded")
        return data
    }

    private func generatePoToken(identifier: String) async throws -> String {
        guard webView != nil else { throw PoTokenError.webViewUnavailable }
        let bytes = JavaScriptUtil.stringToUint8Array(identifier)
        let script = """
        (function() {
          try {
            var result = obtainPoToken(window.webPoSignalOutput, window.integrityToken, new Uint8Array(\(bytes)));
            var binary = '';
            for (var i = 0; i < result.length; i++) binary += String.fromCharCode(result[i]);
            var token = btoa(binary).replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/, '');
            window.webkit.messageHandlers.\(Self.messageHandlerName).postMessage({stage:"token", value:token});
          } catch (error) {
            window.webkit.messageHandlers.\(Self.messageHandlerName).postMessage({stage:"error", value:"PoToken generation failed"});
          }
        })();
        """
        return try await evaluateAndWait(script, stage: "token")
    }

    private func evaluateAndWait(_ script: String, stage: String) async throws -> String {
        guard let view = webView else { throw PoTokenError.webViewUnavailable }
        return try await withCheckedThrowingContinuation { continuation in
            pendingMessage = continuation
            pendingMessageStage = stage
            timeoutTask?.cancel()
            timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: Self.javascriptTimeoutNanoseconds)
                guard let self, self.pendingMessageStage == stage,
                      let pending = self.pendingMessage else { return }
                self.pendingMessage = nil
                self.pendingMessageStage = nil
                pending.resume(throwing: PoTokenError.timedOut)
            }
            view.evaluateJavaScript(script) { [weak self] _, error in
                guard let error else { return }
                Task { @MainActor in
                    self?.finishMessage(stage: stage, result: .failure(error))
                }
            }
        }
    }

    private func evaluateJavaScript(_ script: String) async throws -> Any? {
        guard let view = webView else { throw PoTokenError.webViewUnavailable }
        return try await withCheckedThrowingContinuation { continuation in
            view.evaluateJavaScript(script) { result, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: result) }
            }
        }
    }

    private func installCookies(_ rawCookie: String?, into store: WKHTTPCookieStore) async throws {
        let cookies = rawCookie.orEmpty
            .split(separator: ";")
            .compactMap { pair -> HTTPCookie? in
                let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2,
                      !parts[0].trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                return HTTPCookie(properties: [
                    .domain: ".youtube.com",
                    .path: "/",
                    .name: parts[0].trimmingCharacters(in: .whitespaces),
                    .value: parts[1].trimmingCharacters(in: .whitespaces),
                    .secure: "TRUE"
                ])
            }
        for cookie in cookies {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                store.setCookie(cookie) { continuation.resume() }
            }
        }
    }

    private func clearSession() async {
        timeoutTask?.cancel()
        timeoutTask = nil
        if let pending = pendingNavigation {
            pendingNavigation = nil
            pending.resume(throwing: PoTokenException.webViewUnavailable)
        }
        if let pending = pendingMessage {
            pendingMessage = nil
            pendingMessageStage = nil
            pending.resume(throwing: PoTokenException.webViewUnavailable)
        }
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: Self.messageHandlerName)
        webView = nil
        sessionKey = nil
        streamingToken = nil
        integrityTokenExpiresAt = nil
        cachedTokens.removeAll()
        cachedTokenOrder.removeAll()
    }

    private func finishMessage(stage: String, result: Result<String, Error>) {
        guard pendingMessageStage == stage, let continuation = pendingMessage else { return }
        pendingMessage = nil
        pendingMessageStage = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        switch result {
        case let .success(value): continuation.resume(returning: value)
        case let .failure(error): continuation.resume(throwing: error)
        }
    }

    private func acquireMintLock() async {
        if !mintLockHeld {
            mintLockHeld = true
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            mintWaiters.append(continuation)
        }
    }

    private func releaseMintLock() {
        if mintWaiters.isEmpty {
            mintLockHeld = false
        } else {
            mintWaiters.removeFirst().resume()
        }
    }

    private func makeSessionKey(visitorData: String, cookie: String?) -> String {
        "\(visitorData)\u{0}\(cookie ?? "")"
    }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.messageHandlerName,
              let body = message.body as? [String: Any],
              let stage = body["stage"] as? String else { return }
        if stage == "error" {
            finishMessage(stage: pendingMessageStage ?? "", result: .failure(PoTokenException.javascriptFailed("BotGuard operation failed")))
        } else if let value = body["value"] as? String {
            finishMessage(stage: stage, result: .success(value))
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let pending = pendingNavigation else { return }
        pendingNavigation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        pending.resume()
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failNavigation(error)
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failNavigation(error)
    }

    private func failNavigation(_ error: Error) {
        guard let pending = pendingNavigation else { return }
        pendingNavigation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        pending.resume(throwing: error)
    }

    private static func jsonLiteral(_ value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
        guard let string = String(data: data, encoding: .utf8) else { throw PoTokenException.invalidChallenge }
        return string
    }

    private static let messageHandlerName = "nexaBotGuard"
    private static let requestKey = "O43z0dpjhgX20SCx4KAo"
    private static let googleAPIKey = "AIzaSyDyT5W0Jh49F30Pqqtyfdf7pDLFKLJoAnw"
    private static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    private static let requestTimeout: TimeInterval = 15
    private static let maxBotGuardResponseBytes = 4 * 1024 * 1024
    private static let maxCachedPlayerTokens = 16
    private static let playerTokenCacheTTL: TimeInterval = 5 * 60
    private static let javascriptTimeoutNanoseconds: UInt64 = 15_000_000_000
    private static let navigationTimeoutNanoseconds: UInt64 = 45_000_000_000
    private static var nowUptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private static let botGuardHTML = #"""
    <!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title></title><script>
    function loadBotGuard(challengeData) {
      this.vm = this[challengeData.globalName]; this.program = challengeData.program; this.vmFunctions = {};
      if (!this.vm || !this.vm.a) throw new Error('[BotGuardClient]: VM unavailable');
      var owner = this;
      var callback = function (snapshot, shutdown, event, camera) { owner.vmFunctions = { asyncSnapshotFunction:snapshot, shutdownFunction:shutdown, passEventFunction:event, checkCameraFunction:camera }; };
      this.vm.a(this.program, callback, true, this.userInteractionElement, function () {}, [[], []]);
      return new Promise(function (resolve, reject) { var i=0; var timer=setInterval(function () { if (owner.vmFunctions.asyncSnapshotFunction) { clearInterval(timer); resolve(owner); } else if (i++ >= 10000) { clearInterval(timer); reject(new Error('BotGuard VM initialization timed out')); } }, 1); });
    }
    function snapshot(args) { return new Promise(function (resolve, reject) { if (!this.vmFunctions.asyncSnapshotFunction) return reject(new Error('BotGuard snapshot function unavailable')); this.vmFunctions.asyncSnapshotFunction(function (value) { resolve(value); }, [args.contentBinding, args.signedTimestamp, args.webPoSignalOutput, args.skipPrivacyBuffer]); }.bind(this)); }
    function runBotGuard(challengeData) { var js=challengeData.interpreterJavascript.privateDoNotAccessOrElseSafeScriptWrappedValue; if (!js) throw new Error('BotGuard VM script unavailable'); new Function(js)(); var output=[]; return loadBotGuard({globalName:challengeData.globalName, program:challengeData.program}).then(function (botguard) { return snapshot.call(botguard, {webPoSignalOutput:output}); }).then(function (response) { return {webPoSignalOutput:output, botguardResponse:response}; }); }
    function obtainPoToken(output, integrity, identifier) { var minter=output[0]; if (!minter) throw new Error('BotGuard minter unavailable'); var mint=minter(integrity); if (!(mint instanceof Function)) throw new Error('BotGuard minter invalid'); var token=mint(identifier); if (!(token instanceof Uint8Array)) throw new Error('BotGuard token invalid'); return token; }
    </script></head><body></body></html>
    """#
}

private extension Optional where Wrapped == String {
    var orEmpty: String { self ?? "" }
}
