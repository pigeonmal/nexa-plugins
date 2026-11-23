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

        let result = try await mintToken(videoId: videoId, visitorData: visitorData, cookie: cookie)
        // Cache token for 6 hours
        cachedTokens[videoId] = (result, Date().addingTimeInterval(6 * 3600))
        return result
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
    <!DOCTYPE html><html><head><title></title><script>
    function loadBotGuard(data){
      this.vm=this[data.globalName];
      this.program=data.program;
      this.vmFunctions={};
      if(!this.vm||!this.vm.a)throw new Error('VM unavailable');
      var owner=this;
      this.vm.a(this.program,function(a,b,c,d){owner.vmFunctions={asyncSnapshotFunction:a,shutdownFunction:b,passEventFunction:c,checkCameraFunction:d};},true,this.userInteractionElement,function(){},[[],[]]);
      return new Promise(function(resolve,reject){var i=0;var timer=setInterval(function(){if(owner.vmFunctions.asyncSnapshotFunction){clearInterval(timer);resolve(owner);}else if(i++>=10000){clearInterval(timer);reject('BotGuard VM timed out');}},1);});
    }
    function snapshot(args){return new Promise(function(resolve,reject){if(!this.vmFunctions.asyncSnapshotFunction)return reject(new Error('BotGuard snapshot unavailable'));this.vmFunctions.asyncSnapshotFunction(function(val){resolve(val);},[args.contentBinding,args.signedTimestamp,args.webPoSignalOutput,args.skipPrivacyBuffer]);}.bind(this));}
    function runBotGuard(data){var code=data.interpreterJavascript.privateDoNotAccessOrElseSafeScriptWrappedValue;if(!code)throw new Error('BotGuard interpreter unavailable');new Function(code)();var webPoSignalOutput=[];return loadBotGuard({globalName:data.globalName,program:data.program}).then(function(guard){return snapshot.call(guard,{webPoSignalOutput:webPoSignalOutput});}).then(function(response){return{webPoSignalOutput:webPoSignalOutput,botguardResponse:response};});}
    function obtainPoToken(output,integrity,identifier){var minter=output[0];if(!minter)throw new Error('BotGuard minter unavailable');var mint=minter(integrity);if(typeof mint!=='function')throw new Error('BotGuard token function unavailable');var token=mint(identifier);if(!(token instanceof Uint8Array))throw new Error('BotGuard token invalid');return token;}
    </script></head><body></body></html>
    """

    private static let botGuardScript = """
    (async function(){
      const key='O43z0dpjhgX20SCx4KAo';
      const headers={'User-Agent':'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36','Accept':'application/json','Content-Type':'application/json+protobuf','x-goog-api-key':'AIzaSyDyT5W0Jh49F30Pqqtyfdf7pDLFKLJoAnw','x-user-agent':'grpc-web-javascript/0.1'};
      const post=async(url,body)=>{const r=await fetch(url,{method:'POST',headers,body,credentials:'include'});if(!r.ok)throw new Error('BotGuard request failed ('+r.status+')');return await r.text();};
      const b64bytes=(val)=>{let norm=val.replace(/-/g,'+').replace(/_/g,'/').replace(/\\./g,'=');while(norm.length%4)norm+='=';return Uint8Array.from(atob(norm),c=>c.charCodeAt(0));};
      const parseChallenge=(raw)=>{const s=JSON.parse(raw);let c;if(s.length>1&&typeof s[1]==='string'){const bytes=b64bytes(s[1]);c=JSON.parse(new TextDecoder().decode(Uint8Array.from(bytes,b=>b+97)));}else{c=s[0];}const first=(a)=>Array.isArray(a)?a.find(x=>typeof x==='string'):undefined;return{messageId:c[0],interpreterJavascript:{privateDoNotAccessOrElseSafeScriptWrappedValue:first(c[1]),privateDoNotAccessOrElseTrustedResourceUrlWrappedValue:first(c[2])},interpreterHash:c[3],program:c[4],globalName:c[5],clientExperimentsStateBlob:c[7]};};
      const toURL64=(bytes)=>{let b='';for(const v of bytes)b+=String.fromCharCode(v);return btoa(b).replace(/\\+/g,'-').replace(/\\//g,'_').replace(/=+$/,'');};
      try{const challenge=parseChallenge(await post('https://www.youtube.com/api/jnn/v1/Create',JSON.stringify([key])));const response=await runBotGuard(challenge);const tokenData=JSON.parse(await post('https://www.youtube.com/api/jnn/v1/GenerateIT',JSON.stringify([key,response.botguardResponse])));const integrity=b64bytes(tokenData[0]);const enc=new TextEncoder();const streaming=obtainPoToken(response.webPoSignalOutput,integrity,enc.encode('__VISITOR_DATA__'));const player=obtainPoToken(response.webPoSignalOutput,integrity,enc.encode('__VIDEO_ID__'));window.webkit.messageHandlers.nexaBotGuard.postMessage({playerRequest:toURL64(player),streamingData:toURL64(streaming)});}catch(err){window.webkit.messageHandlers.nexaBotGuard.postMessage({error:String(err)});}
    })();
    """
}
