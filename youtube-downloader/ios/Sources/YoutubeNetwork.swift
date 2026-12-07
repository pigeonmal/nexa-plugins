import Foundation

enum YoutubeNetwork {
    static func fetch(
        _ url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = 30,
        maxResponseBytes: Int = 16 * 1024 * 1024
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }

        let (data, response) = try await NexaNetwork.sharedURLSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw PoTokenException.requestFailed }
        guard data.count <= maxResponseBytes else { throw PoTokenException.requestFailed }
        return (data, http)
    }

    static func text(
        _ url: URL,
        headers: [String: String] = [:],
        maxResponseBytes: Int = 16 * 1024 * 1024
    ) async throws -> String {
        let (data, response) = try await fetch(url, headers: headers, maxResponseBytes: maxResponseBytes)
        guard (200..<300).contains(response.statusCode),
              let text = String(data: data, encoding: .utf8) else {
            throw PoTokenException.requestFailed
        }
        return text
    }
}
