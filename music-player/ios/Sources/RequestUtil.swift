import Foundation

enum RequestUtil {
    static func probeContentLength(url: URL, headers: [String: String]) async throws -> Int64 {
        var head = URLRequest(url: url, timeoutInterval: 30)
        head.httpMethod = "HEAD"
        head.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (name, value) in headers { head.setValue(value, forHTTPHeaderField: name) }

        do {
            let (_, response) = try await NexaNetwork.sharedURLSession.data(for: head)
            if let http = response as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               http.expectedContentLength > 0 {
                return http.expectedContentLength
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw error
        } catch {
            // Some stream hosts do not implement HEAD; use a one-byte range probe.
        }

        var rangeRequest = URLRequest(url: url, timeoutInterval: 30)
        rangeRequest.httpMethod = "GET"
        rangeRequest.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        rangeRequest.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        for (name, value) in headers { rangeRequest.setValue(value, forHTTPHeaderField: name) }
        let (location, response) = try await NexaNetwork.sharedURLSession.download(for: rangeRequest)
        defer { try? FileManager.default.removeItem(at: location) }
        guard let http = response as? HTTPURLResponse else {
            throw MusicPlayerError.downloadFailed(message: "Invalid media response")
        }
        if http.statusCode == 206 {
            guard let raw = http.value(forHTTPHeaderField: "Content-Range"),
                  let range = parseContentRange(raw), range.start == 0, range.end == 0,
                  let total = range.total, total > 0,
                  try fileLength(at: location) == 1 else {
                throw MusicPlayerError.downloadFailed(message: "Missing or invalid Content-Range while probing media length")
            }
            return total
        }
        if http.statusCode == 200, http.expectedContentLength > 0,
           try fileLength(at: location) == http.expectedContentLength {
            return http.expectedContentLength
        }
        throw MusicPlayerError.downloadFailed(message: "Unable to determine media length (HTTP \(http.statusCode))")
    }

    static func parseContentRange(_ value: String) -> (start: Int64, end: Int64, total: Int64?)? {
        guard let regex = contentRangeRegex,
              let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let startRange = Range(match.range(at: 1), in: value),
              let endRange = Range(match.range(at: 2), in: value),
              let start = Int64(value[startRange]),
              let end = Int64(value[endRange]) else { return nil }
        let total: Int64? = Range(match.range(at: 3), in: value).flatMap { Int64(value[$0]) }
        return (start, end, total)
    }

    private static let contentRangeRegex = try? NSRegularExpression(pattern: #"bytes (\d+)-(\d+)/(\d+|\*)"#)

    private static func fileLength(at url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber else {
            throw MusicPlayerError.downloadFailed(message: "Unable to read media response size")
        }
        return size.int64Value
    }
}
