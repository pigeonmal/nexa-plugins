import Foundation

public enum JavaScriptUtil {
    public static func escape(string: String) -> String {
        string
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }

    public static func toURLBase64(data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }

    static func parseChallengeData(_ raw: Data) throws -> [String: Any] {
        guard let root = try JSONSerialization.jsonObject(with: raw) as? [Any] else {
            throw PoTokenException.invalidChallenge
        }

        let challenge: [Any]
        if root.count > 1, let scrambled = root[1] as? String {
            let decoded = try descramble(scrambled)
            guard let data = decoded.data(using: .utf8),
                  let parsed = try JSONSerialization.jsonObject(with: data) as? [Any] else {
                throw PoTokenException.invalidChallenge
            }
            challenge = parsed
        } else if let parsed = root.first as? [Any] {
            challenge = parsed
        } else {
            throw PoTokenException.invalidChallenge
        }

        guard challenge.count > 7,
              let messageId = challenge[0] as? String,
              let interpreter = firstString(challenge[1] as? [Any]),
              let program = challenge[4] as? String,
              let globalName = challenge[5] as? String else {
            throw PoTokenException.invalidChallenge
        }

        return [
            "messageId": messageId,
            "interpreterJavascript": [
                "privateDoNotAccessOrElseSafeScriptWrappedValue": interpreter,
                "privateDoNotAccessOrElseTrustedResourceUrlWrappedValue": firstString(challenge[2] as? [Any]) as Any? ?? NSNull()
            ],
            "interpreterHash": challenge[3],
            "program": program,
            "globalName": globalName,
            "clientExperimentsStateBlob": challenge[7]
        ]
    }

    static func parseIntegrityTokenData(_ raw: Data) throws -> (bytes: [Int], lifetimeSeconds: Int64) {
        guard let response = try JSONSerialization.jsonObject(with: raw) as? [Any],
              response.count >= 2,
              let encoded = response[0] as? String,
              let lifetime = (response[1] as? NSNumber)?.int64Value,
              let bytes = decodeBase64URL(encoded) else {
            throw PoTokenException.invalidIntegrityResponse
        }
        return (bytes.map(Int.init), lifetime)
    }

    static func stringToUint8Array(_ value: String) -> [Int] {
        Array(value.utf8).map(Int.init)
    }

    private static func firstString(_ values: [Any]?) -> String? {
        values?.compactMap { $0 as? String }.first
    }

    private static func descramble(_ value: String) throws -> String {
        guard let bytes = decodeBase64URL(value) else { throw PoTokenException.invalidChallenge }
        let decoded = Data(bytes.map { UInt8(truncatingIfNeeded: Int($0) + 97) })
        guard let text = String(data: decoded, encoding: .utf8) else { throw PoTokenException.invalidChallenge }
        return text
    }

    private static func decodeBase64URL(_ value: String) -> [UInt8]? {
        var normalized = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            .replacingOccurrences(of: ".", with: "=")
        let remainder = normalized.count % 4
        if remainder != 0 { normalized += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: normalized, options: .ignoreUnknownCharacters).map(Array.init)
    }
}
