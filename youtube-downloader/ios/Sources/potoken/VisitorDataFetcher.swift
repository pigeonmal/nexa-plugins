import Foundation

public enum VisitorDataFetcher {
    private static let serviceWorkerURL = URL(string: "https://www.youtube.com/sw.js_data")
    private static let fallbackMusicURL = URL(string: "https://music.youtube.com")
    private static let maximumServiceWorkerBytes = 2 * 1024 * 1024
    private static let maximumMusicPageBytes = 8 * 1024 * 1024

    public static func fetchVisitorData(userAgent: String) async throws -> String? {
        do {
            guard let url = serviceWorkerURL else { return nil }
            let (data, response) = try await YoutubeNetwork.fetch(
                url,
                headers: [
                    "User-Agent": userAgent,
                    "Accept": "application/json,text/plain,*/*",
                    "Accept-Language": "en-US,en;q=0.9"
                ],
                maxResponseBytes: maximumServiceWorkerBytes
            )
            if response.statusCode == 200,
               let text = String(data: data, encoding: .utf8),
               let visitorData = parseServiceWorkerData(text) {
                TokenLog.tag("VisitorDataFetcher").d("Visitor data fetched from service worker")
                return visitorData
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            // Fall back to the music page when the fast endpoint is unavailable.
        }

        do {
            guard let url = fallbackMusicURL else { return nil }
            let (data, response) = try await YoutubeNetwork.fetch(
                url,
                headers: [
                    "User-Agent": userAgent,
                    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
                    "Accept-Language": "en-US,en;q=0.9"
                ],
                maxResponseBytes: maximumMusicPageBytes
            )
            guard response.statusCode == 200,
                  let text = String(data: data, encoding: .utf8) else { return nil }
            let pattern = #""(?:VISITOR_DATA|visitorData)"\s*:\s*"([^"]+)""#
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { return nil }
            TokenLog.tag("VisitorDataFetcher").d("Visitor data fetched from music page")
            return String(text[range])
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    private static func parseServiceWorkerData(_ text: String) -> String? {
        let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true)
        guard lines.count > 1, let json = lines[1].data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: json) as? [Any],
              let rootItem = root.first as? [Any], rootItem.count > 2,
              let services = rootItem[2] as? [Any],
              let service = services.first as? [Any],
              let visitorItems = service.first as? [Any], visitorItems.count > 13,
              let visitorData = visitorItems[13] as? String, !visitorData.isEmpty else { return nil }
        return visitorData
    }
}
