import Foundation

public enum SabrClient {
    private static let umpMediaType = "application/vnd.yt-ump"

    public static func fetchMediaChunks(
        bootstrap: SabrBootstrap,
        selectedItag: Int32,
        poToken: String? = nil,
        userAgent: String? = nil
    ) async throws -> [SabrChunk] {
        guard let url = URL(string: bootstrap.serverAbrStreamingUrl) else {
            throw NSError(domain: "SabrClient", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid SABR streaming URL"])
        }

        let body = SabrProtoCodec.buildAbrRequest(
            selectedItag: selectedItag,
            ustreamerConfigBase64: bootstrap.videoPlaybackUstreamerConfig,
            poToken: poToken
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(umpMediaType, forHTTPHeaderField: "Content-Type")
        request.setValue(umpMediaType, forHTTPHeaderField: "Accept")
        if let ua = userAgent {
            request.setValue(ua, forHTTPHeaderField: "User-Agent")
        }

        let (data, response) = try await NexaNetwork.sharedURLSession.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw NSError(domain: "SabrClient", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "SABR HTTP \(http.statusCode)"])
        }

        let parts = UmpReader.parseParts(from: data)
        return SabrProtoCodec.demuxParts(parts)
    }
}
