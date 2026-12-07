@preconcurrency import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Feeds AVPlayer through Nexa's shared URLSession while retaining native decoding.
@MainActor
final class AudioURLSessionResourceLoader: NSObject, @preconcurrency AVAssetResourceLoaderDelegate {
    private static let defaultChunkSize = 1024 * 1024
    private static let maximumChunkSize = 10 * 1024 * 1024
    private static let responseBufferSize = 64 * 1024
    private static let maximumManifestSize = 4 * 1024 * 1024
    private let trackId: String
    private let headers: [String: String]
    private let isHLS: Bool
    private let chunkSize: Int64
    private let session: URLSession
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(trackId: String, headers: [String: String], isHLS: Bool, chunkSizeBytes: Int64 = 1_048_576) {
        self.trackId = trackId
        self.headers = headers
        self.isHLS = isHLS
        self.chunkSize = chunkSizeBytes > 0
            ? min(chunkSizeBytes, Int64(Self.maximumChunkSize))
            : Int64(Self.defaultChunkSize)
        session = NexaNetwork.sharedURLSession
        super.init()
    }

    func proxyURL(for sourceURL: URL) -> URL? {
        guard var components = URLComponents(url: sourceURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return nil }
        components.scheme = "nexa-\(scheme)"
        return components.url
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        let identifier = ObjectIdentifier(loadingRequest)
        tasks[identifier] = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.load(loadingRequest, identifier: identifier)
        }
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        tasks.removeValue(forKey: ObjectIdentifier(loadingRequest))?.cancel()
    }

    func cancelAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll(keepingCapacity: false)
    }

    private func load(_ loadingRequest: AVAssetResourceLoadingRequest, identifier: ObjectIdentifier) async {
        defer { tasks.removeValue(forKey: identifier) }
        do {
            guard let proxy = loadingRequest.request.url,
                  let source = sourceURL(for: proxy) else {
                throw ResourceLoaderError.invalidURL
            }
            if let dataRequest = loadingRequest.dataRequest {
                try await loadData(dataRequest, content: loadingRequest.contentInformationRequest, source: source)
            } else if let content = loadingRequest.contentInformationRequest {
                try await loadContentInformation(content, source: source)
            }
            if !Task.isCancelled { loadingRequest.finishLoading() }
        } catch is CancellationError {
            loadingRequest.finishLoading(with: CancellationError())
        } catch {
            loadingRequest.finishLoading(with: error)
        }
    }

    private func loadContentInformation(
        _ content: AVAssetResourceLoadingContentInformationRequest,
        source: URL
    ) async throws {
        var request = makeRequest(source)
        request.httpMethod = "HEAD"
        let (_, headResponse) = try await session.data(for: request)
        if let response = headResponse as? HTTPURLResponse,
           (200..<300).contains(response.statusCode),
           response.expectedContentLength >= 0 {
            applyContentInformation(content, response: response, fallbackLength: nil)
            return
        }

        request = makeRequest(source)
        request.httpMethod = "GET"
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        let (location, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: location) }
        guard let response = response as? HTTPURLResponse else { throw ResourceLoaderError.badResponse }
        guard (200..<300).contains(response.statusCode) else {
            throw MusicHTTPStatusError(statusCode: response.statusCode)
        }
        if response.statusCode == 206, try fileLength(at: location) != 1 {
            throw ResourceLoaderError.badResponse
        }
        applyContentInformation(content, response: response, fallbackLength: nil)
    }

    private func loadData(
        _ dataRequest: AVAssetResourceLoadingDataRequest,
        content: AVAssetResourceLoadingContentInformationRequest?,
        source: URL
    ) async throws {
        let playlistRequest = isHLS && source.pathExtension.lowercased() == "m3u8"
        let initialOffset = max(dataRequest.currentOffset, dataRequest.requestedOffset)
        let targetLength = dataRequest.requestsAllDataToEndOfResource ? Int64.max : Int64(max(0, dataRequest.requestedLength))
        var sent: Int64 = 0
        var offset = initialOffset

        repeat {
            try Task.checkCancellation()
            let size = playlistRequest ? 0 : min(chunkSize, max(1, targetLength - sent))
            if !isHLS {
                let cached = try? await MediaStreamCache.shared.read(
                    trackId: trackId,
                    offset: offset,
                    maxLength: size
                )
                if let cached {
                    if let total = cached.totalLength {
                        content?.contentLength = total
                        content?.isByteRangeAccessSupported = true
                    }
                    dataRequest.respond(with: cached.data)
                    let delivered = Int64(cached.data.count)
                    sent += delivered
                    offset += delivered
                    if let total = cached.totalLength, offset >= total { break }
                    continue
                }
            }

            var request = makeRequest(source)
            request.httpMethod = "GET"
            if !playlistRequest {
                request.setValue("bytes=\(offset)-\(offset + size - 1)", forHTTPHeaderField: "Range")
                request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            }
            let (location, response) = try await session.download(for: request)
            defer { try? FileManager.default.removeItem(at: location) }
            guard let response = response as? HTTPURLResponse else { throw ResourceLoaderError.badResponse }
            guard (200..<300).contains(response.statusCode) else {
                throw MusicHTTPStatusError(statusCode: response.statusCode)
            }

            applyContentInformation(content, response: response, fallbackLength: nil)

            let responseLength = try fileLength(at: location)
            guard responseLength > 0 else { throw ResourceLoaderError.invalidRange }
            if playlistRequest {
                guard responseLength <= Self.maximumManifestSize else { throw ResourceLoaderError.invalidRange }
                let rawData = try Data(contentsOf: location, options: .mappedIfSafe)
                let data = rawData.starts(with: Data("#EXTM3U".utf8))
                    ? rewritePlaylist(rawData, baseURL: source)
                    : rawData
                content?.contentLength = Int64(data.count)
                dataRequest.respond(with: data)
                sent += Int64(data.count)
                break
            }

            if response.statusCode == 206 {
                guard let range = Self.contentRange(response),
                      range.start == offset,
                      range.end >= range.start,
                      range.end < offset + size,
                      responseLength == range.end - range.start + 1 else {
                    throw ResourceLoaderError.invalidRange
                }
                if !isHLS {
                    try? await MediaStreamCache.shared.storeRange(
                        trackId: trackId,
                        offset: range.start,
                        length: responseLength,
                        totalLength: range.total,
                        from: location
                    )
                }
                let delivered = min(responseLength, max(0, targetLength - sent))
                try respond(from: location, fileOffset: 0, byteCount: delivered, to: dataRequest)
                sent += delivered
                offset += delivered
                if responseLength < size, range.total.map({ range.end + 1 >= $0 }) != false { break }
            } else if response.statusCode == 200, offset == 0 {
                let delivered = min(responseLength, max(0, targetLength - sent))
                if !isHLS {
                    try? await MediaStreamCache.shared.storeFull(
                        trackId: trackId,
                        totalLength: responseLength,
                        from: location
                    )
                }
                try respond(from: location, fileOffset: 0, byteCount: delivered, to: dataRequest)
                sent += delivered
                offset += delivered
                break
            } else {
                throw ResourceLoaderError.invalidRange
            }
        } while sent < targetLength
    }

    private func respond(
        from file: URL,
        fileOffset: Int64,
        byteCount: Int64,
        to dataRequest: AVAssetResourceLoadingDataRequest
    ) throws {
        guard byteCount > 0 else { throw ResourceLoaderError.invalidRange }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        try input.seek(toOffset: UInt64(fileOffset))
        var remaining = byteCount
        while remaining > 0 {
            try Task.checkCancellation()
            let requested = Int(min(Int64(Self.responseBufferSize), remaining))
            guard let data = try input.read(upToCount: requested), !data.isEmpty else {
                throw ResourceLoaderError.invalidRange
            }
            dataRequest.respond(with: data)
            remaining -= Int64(data.count)
        }
    }

    private func fileLength(at url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber else { throw ResourceLoaderError.invalidRange }
        return size.int64Value
    }

    private func makeRequest(_ source: URL) -> URLRequest {
        var request = URLRequest(url: source)
        request.timeoutInterval = 30
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    private func sourceURL(for proxyURL: URL) -> URL? {
        guard var components = URLComponents(url: proxyURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "nexa-http" || scheme == "nexa-https" else { return nil }
        components.scheme = String(scheme.dropFirst("nexa-".count))
        return components.url
    }

    private func rewritePlaylist(_ data: Data, baseURL: URL) -> Data {
        guard var playlist = String(data: data, encoding: .utf8) else { return data }
        let uriPattern = try? NSRegularExpression(pattern: #"URI="([^"]+)""#)
        if let uriPattern {
            let matches = uriPattern.matches(in: playlist, range: NSRange(playlist.startIndex..., in: playlist))
            for match in matches.reversed() {
                guard let range = Range(match.range(at: 1), in: playlist),
                      let resolved = URL(string: String(playlist[range]), relativeTo: baseURL)?.absoluteURL,
                      let proxied = proxyURL(for: resolved) else { continue }
                playlist.replaceSubrange(range, with: proxied.absoluteString)
            }
        }
        playlist = playlist.components(separatedBy: .newlines).map { line in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#"),
                  let resolved = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL,
                  let proxied = proxyURL(for: resolved) else { return line }
            return line.replacingOccurrences(of: trimmed, with: proxied.absoluteString)
        }.joined(separator: "\n")
        return Data(playlist.utf8)
    }

    private func applyContentInformation(
        _ content: AVAssetResourceLoadingContentInformationRequest?,
        response: HTTPURLResponse,
        fallbackLength: Int64?
    ) {
        guard let content else { return }
        if let mime = response.mimeType, let type = UTType(mimeType: mime) {
            content.contentType = type.identifier
        } else if isHLS {
            content.contentType = UTType.m3uPlaylist.identifier
        }
        content.contentLength = Self.contentRange(response)?.total
            ?? fallbackLength
            ?? response.expectedContentLength
        content.isByteRangeAccessSupported = response.statusCode == 206
            || response.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased() == "bytes"
    }

    private static func contentRange(_ response: HTTPURLResponse) -> (start: Int64, end: Int64, total: Int64?)? {
        guard let value = response.value(forHTTPHeaderField: "Content-Range") else { return nil }
        let pattern = try? NSRegularExpression(pattern: #"^bytes\s+(\d+)-(\d+)/(\d+|\*)$"#, options: [.caseInsensitive])
        guard let pattern,
              let match = pattern.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let startRange = Range(match.range(at: 1), in: value),
              let endRange = Range(match.range(at: 2), in: value),
              let start = Int64(value[startRange]),
              let end = Int64(value[endRange]) else { return nil }
        let total: Int64? = match.range(at: 3).location == NSNotFound
            ? nil
            : Range(match.range(at: 3), in: value).flatMap { Int64(value[$0]) }
        return (start, end, total)
    }

    private enum ResourceLoaderError: LocalizedError {
        case invalidURL
        case badResponse
        case invalidRange

        var errorDescription: String? {
            switch self {
            case .invalidURL: "Invalid media URL"
            case .badResponse: "Invalid media response"
            case .invalidRange: "Invalid byte range in media response"
            }
        }
    }
}

struct MusicHTTPStatusError: Error, CustomNSError, LocalizedError {
    static let errorDomain = "dev.nexa.music.http"

    let statusCode: Int

    var errorCode: Int { statusCode }

    var errorUserInfo: [String: Any] {
        [NSLocalizedDescriptionKey: "Media request failed with HTTP status \(statusCode)"]
    }

    var errorDescription: String? {
        "Media request failed with HTTP status \(statusCode)"
    }
}
