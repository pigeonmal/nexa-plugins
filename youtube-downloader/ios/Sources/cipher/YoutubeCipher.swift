import Foundation

@MainActor
public final class YoutubeCipher {
    public static let shared = YoutubeCipher()

    private enum Operation {
        case reverse
        case drop(Int)
        case slice(Int)
        case swap(Int, Int)

        func apply(to value: inout [Character]) {
            switch self {
            case .reverse:
                value.reverse()
            case let .drop(count):
                let n = min(max(count, 0), value.count)
                value.removeFirst(n)
            case let .slice(count):
                let n = min(max(count, 0), value.count)
                value.removeFirst(n)
            case let .swap(first, second):
                guard !value.isEmpty else { return }
                let l = first % value.count
                let r = second % value.count
                value.swapAt(l, r)
            }
        }
    }

    private var operationsCache: [String: [Operation]] = [:]

    private init() {}

    public func resolveUrl(cipher: String, root: [String: Any]? = nil) async -> String? {
        var params: [String: String] = [:]
        for param in cipher.split(separator: "&") {
            let parts = param.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = parts.first?.removingPercentEncoding else { continue }
            let val = parts.count > 1 ? (parts[1].removingPercentEncoding ?? String(parts[1])) : ""
            params[key] = val
        }

        guard let baseUrl = params["url"], !baseUrl.isEmpty else { return nil }
        guard let sig = params["s"], !sig.isEmpty else { return baseUrl }
        let sp = params["sp"] ?? "sig"

        var playerUrl: String?
        if let assets = root?["assets"] as? [String: Any], let js = assets["js"] as? String, !js.isEmpty {
            playerUrl = js
        } else if let pUrl = root?["playerUrl"] as? String, !pUrl.isEmpty {
            playerUrl = pUrl
        }

        if let playerUrl = playerUrl {
            if let deciphered = try? await decipher(playerUrl: playerUrl, signature: sig) {
                let sep = baseUrl.contains("?") ? "&" : "?"
                let encodedSig = deciphered.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? deciphered
                return "\(baseUrl)\(sep)\(sp)=\(encodedSig)"
            }
        }

        let sep = baseUrl.contains("?") ? "&" : "?"
        let encodedSig = sig.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? sig
        return "\(baseUrl)\(sep)\(sp)=\(encodedSig)"
    }

    public func decipher(playerUrl: String, signature: String) async throws -> String {
        let operations: [Operation]
        if let cached = operationsCache[playerUrl] {
            operations = cached
        } else {
            let code = try await fetchScript(playerUrl: playerUrl)
            operations = try parseOperations(code: code)
            operationsCache[playerUrl] = operations
        }

        var chars = Array(signature)
        for op in operations {
            op.apply(to: &chars)
        }
        return String(chars)
    }

    private func fetchScript(playerUrl: String) async throws -> String {
        let resolved: String
        if playerUrl.hasPrefix("//") {
            resolved = "https:\(playerUrl)"
        } else if playerUrl.hasPrefix("/") {
            resolved = "https://www.youtube.com\(playerUrl)"
        } else {
            resolved = playerUrl
        }

        guard let url = URL(string: resolved) else {
            throw NSError(domain: "YoutubeCipher", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid script URL"])
        }

        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await NexaNetwork.sharedURLSession.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw NSError(domain: "YoutubeCipher", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            throw NSError(domain: "YoutubeCipher", code: 2, userInfo: [NSLocalizedDescriptionKey: "Script is empty"])
        }
        return text
    }

    private func parseOperations(code: String) throws -> [Operation] {
        guard let funcMatch = findSignatureFunction(code: code) else {
            throw NSError(domain: "YoutubeCipher", code: 3, userInfo: [NSLocalizedDescriptionKey: "Signature function not found"])
        }

        let param = NSRegularExpression.escapedPattern(for: funcMatch.parameter)
        var matches: [(Int, Operation)] = []

        if let revRegex = try? NSRegularExpression(pattern: "\(param)\\.reverse\\(\\)") {
            revRegex.enumerateMatches(in: funcMatch.body, range: NSRange(funcMatch.body.startIndex..., in: funcMatch.body)) { m, _, _ in
                if let r = m?.range { matches.append((r.location, .reverse)) }
            }
        }

        if let spliceRegex = try? NSRegularExpression(pattern: "\(param)\\.splice\\(\\s*0\\s*,\\s*(\\d+)\\s*\\)") {
            spliceRegex.enumerateMatches(in: funcMatch.body, range: NSRange(funcMatch.body.startIndex..., in: funcMatch.body)) { m, _, _ in
                if let m = m, let r = Range(m.range(at: 1), in: funcMatch.body), let count = Int(funcMatch.body[r]) {
                    matches.append((m.range.location, .drop(count)))
                }
            }
        }

        if let sliceRegex = try? NSRegularExpression(pattern: "\(param)\\s*=\\s*\(param)\\.slice\\(\\s*(\\d+)\\s*\\)") {
            sliceRegex.enumerateMatches(in: funcMatch.body, range: NSRange(funcMatch.body.startIndex..., in: funcMatch.body)) { m, _, _ in
                if let m = m, let r = Range(m.range(at: 1), in: funcMatch.body), let count = Int(funcMatch.body[r]) {
                    matches.append((m.range.location, .slice(count)))
                }
            }
        }

        if let swapRegex = try? NSRegularExpression(pattern: "\(param)\\[(\\d+)\\]\\s*=\\s*\(param)\\[(\\d+)%\(param)\\.length\\]") {
            swapRegex.enumerateMatches(in: funcMatch.body, range: NSRange(funcMatch.body.startIndex..., in: funcMatch.body)) { m, _, _ in
                if let m = m,
                   let r1 = Range(m.range(at: 1), in: funcMatch.body), let f = Int(funcMatch.body[r1]),
                   let r2 = Range(m.range(at: 2), in: funcMatch.body), let s = Int(funcMatch.body[r2]) {
                    matches.append((m.range.location, .swap(f, s)))
                }
            }
        }

        if let helperRegex = try? NSRegularExpression(pattern: "([A-Za-z_$][A-Za-z0-9_$]*)\\.([A-Za-z_$][A-Za-z0-9_$]*)\\(\\s*\(param)(?:\\s*,\\s*(\\d+))?\\s*\\)") {
            helperRegex.enumerateMatches(in: funcMatch.body, range: NSRange(funcMatch.body.startIndex..., in: funcMatch.body)) { m, _, _ in
                guard let m = m else { return }
                guard let objR = Range(m.range(at: 1), in: funcMatch.body),
                      let methR = Range(m.range(at: 2), in: funcMatch.body) else { return }
                let objName = String(funcMatch.body[objR])
                let methName = String(funcMatch.body[methR])
                let arg: Int
                if m.numberOfRanges > 3, let argR = Range(m.range(at: 3), in: funcMatch.body) {
                    arg = Int(funcMatch.body[argR]) ?? 0
                } else {
                    arg = 0
                }
                if let op = helperOperation(code: code, objectName: objName, methodName: methName, arg: arg) {
                    matches.append((m.range.location, op))
                }
            }
        }

        let sorted = matches.sorted { $0.0 < $1.0 }.map { $0.1 }
        if sorted.isEmpty {
            throw NSError(domain: "YoutubeCipher", code: 4, userInfo: [NSLocalizedDescriptionKey: "No decipher operations parsed"])
        }
        return sorted
    }

    private func helperOperation(code: String, objectName: String, methodName: String, arg: Int) -> Operation? {
        let pattern = "(?s)(?:var|let|const)?\\s*\(NSRegularExpression.escapedPattern(for: objectName))\\s*=\\s*\\{(.*?)\\}"
        guard let objRegex = try? NSRegularExpression(pattern: pattern),
              let match = objRegex.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)),
              let r = Range(match.range(at: 1), in: code) else { return nil }
        let objBody = String(code[r])

        let methPattern = "(?s)(?:^|,)\\s*\(NSRegularExpression.escapedPattern(for: methodName))\\s*:\\s*function\\s*\\([^)]*\\)\\s*\\{(.*?)\\}"
        guard let methRegex = try? NSRegularExpression(pattern: methPattern),
              let mMatch = methRegex.firstMatch(in: objBody, range: NSRange(objBody.startIndex..., in: objBody)),
              let mR = Range(mMatch.range(at: 1), in: objBody) else { return nil }
        let methBody = String(objBody[mR])

        if methBody.contains(".reverse()") {
            return .reverse
        } else if methBody.contains(".splice(0") {
            return .drop(arg)
        } else if methBody.contains(".slice(") {
            return .slice(arg)
        }
        return nil
    }

    private struct FunctionMatch {
        let name: String
        let parameter: String
        let body: String
    }

    private func findSignatureFunction(code: String) -> FunctionMatch? {
        let assignPattern = "(?s)(?:^|[,;])\\s*(?:var\\s+)?([A-Za-z_$][A-Za-z0-9_$]*)\\s*=\\s*function\\s*\\(\\s*([A-Za-z_$][A-Za-z0-9_$]*)\\s*\\)\\s*\\{(.*?)\\}\\s*[,;]"
        if let regex = try? NSRegularExpression(pattern: assignPattern) {
            let matches = regex.matches(in: code, range: NSRange(code.startIndex..., in: code))
            for m in matches {
                guard let nR = Range(m.range(at: 1), in: code),
                      let pR = Range(m.range(at: 2), in: code),
                      let bR = Range(m.range(at: 3), in: code) else { continue }
                let body = String(code[bR])
                if (body.contains("split(\"\")") || body.contains("split('')")) &&
                   (body.contains("join(\"\")") || body.contains("join('')")) {
                    return FunctionMatch(name: String(code[nR]), parameter: String(code[pR]), body: body)
                }
            }
        }
        return nil
    }
}
