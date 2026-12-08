import Foundation

@MainActor
final class MusicDownloader {
    static let shared = MusicDownloader()

    private let fileManager = FileManager.default
    private var activeDownloadTasks: [String: Task<DownloadTaskResult, Error>] = [:]

    func localMusicURL(for trackId: String) -> URL {
        FSUtils.localMusicURL(for: trackId, using: fileManager)
    }

    func isTrackDownloaded(_ trackId: String) -> Bool {
        fileManager.fileExists(atPath: localMusicURL(for: trackId).path)
    }

    func getDownloadedTrackPath(_ trackId: String) -> String? {
        let path = localMusicURL(for: trackId).path
        return fileManager.fileExists(atPath: path) ? path : nil
    }

    func deleteDownloadedTrack(_ trackId: String) throws(MusicPlayerError) {
        let url = localMusicURL(for: trackId)
        if fileManager.fileExists(atPath: url.path) {
            do {
                try fileManager.removeItem(at: url)
            } catch {
                throw .downloadFailed(message: error.localizedDescription)
            }
        }
        MusicPlayerBridge.shared.clearCachedPlayback(trackId: trackId)
        MusicPlayerBridge.shared.clearCachedMedia(trackId: trackId)
    }

    func cancelDownload(_ trackId: String) {
        activeDownloadTasks.removeValue(forKey: trackId)?.cancel()
    }

    func cancelAll() {
        activeDownloadTasks.values.forEach { $0.cancel() }
        activeDownloadTasks.removeAll()
    }

    func downloadTrack(_ trackId: String) async throws(MusicPlayerError) -> DownloadTaskResult {
        guard !trackId.isEmpty else { throw .trackNotFound(trackId: trackId) }
        let task = Task<DownloadTaskResult, Error> { @MainActor in
            let destination = self.localMusicURL(for: trackId)
            let temporary = destination.appendingPathExtension("part")
            var lastError: Error?

            for attempt in 0..<Self.maxAttempts {
                try Task.checkCancellation()
                try? self.fileManager.removeItem(at: temporary)
                if attempt > 0 {
                    MusicPlayerBridge.shared.clearCachedPlayback(trackId: trackId)
                }

                do {
                    let stream: MusicResolvedTrackStream
                    if trackId.hasPrefix("http://") || trackId.hasPrefix("https://") {
                        guard let url = URL(string: trackId) else { throw MusicPlayerError.invalidUrl }
                        stream = MusicResolvedTrackStream(
                            streamURL: trackId,
                            isHls: url.isHLSPlaylist,
                            rangeChunkSizeBytes: Self.defaultChunkSize
                        )
                    } else {
                        stream = try await MusicPlayerBridge.shared.resolve(trackId: trackId)
                    }
                    guard let streamURL = URL(string: stream.streamURL) else { throw MusicPlayerError.invalidUrl }
                    try await MusicDownloadWorker.download(
                        url: streamURL,
                        headers: stream.headers,
                        isHls: stream.isHls,
                        chunkSize: stream.rangeChunkSizeBytes,
                        destination: destination,
                        temporary: temporary
                    )
                    MusicPlayerBridge.shared.clearCachedPlayback(trackId: trackId)
                    MusicPlayerBridge.shared.clearCachedMedia(trackId: trackId)
                    return DownloadTaskResult(lengthSeconds: stream.durationSeconds, loudnessDb: stream.loudnessDb)
                } catch is CancellationError {
                    try? self.fileManager.removeItem(at: temporary)
                    throw MusicPlayerError.taskCancelled
                } catch let error as URLError where error.code == .cancelled {
                    try? self.fileManager.removeItem(at: temporary)
                    throw MusicPlayerError.taskCancelled
                } catch let error as MusicPlayerError {
                    try? self.fileManager.removeItem(at: temporary)
                    if case .taskCancelled = error { throw error }
                    lastError = error
                    if attempt + 1 == Self.maxAttempts { break }
                } catch {
                    lastError = error
                    try? self.fileManager.removeItem(at: temporary)
                    if attempt + 1 == Self.maxAttempts { break }
                }
            }
            throw lastError ?? MusicPlayerError.downloadFailed(message: "Download failed")
        }

        activeDownloadTasks[trackId] = task
        defer { activeDownloadTasks.removeValue(forKey: trackId) }
        do {
            return try await task.value
        } catch is CancellationError {
            throw .taskCancelled
        } catch let error as URLError where error.code == .cancelled {
            throw .taskCancelled
        } catch let error as MusicPlayerError {
            throw error
        } catch {
            throw .downloadFailed(message: error.localizedDescription)
        }
    }

    private static let maxAttempts = 2
    private static let defaultChunkSize: Int64 = 10 * 1024 * 1024
}

private enum MusicDownloadWorker {
    private static let bufferSize = 64 * 1024
    private static let maximumManifestBytes = 4 * 1024 * 1024
    static func download(
        url: URL,
        headers: [String: String],
        isHls: Bool,
        chunkSize: Int64,
        destination: URL,
        temporary: URL
    ) async throws {
        try? FileManager.default.removeItem(at: temporary)
        do {
            if isHls || url.isHLSPlaylist {
                try await downloadHLS(url: url, headers: headers, temporary: temporary)
            } else {
                let length = try await RequestUtil.probeContentLength(url: url, headers: headers)
                try await downloadRanges(url: url, headers: headers, totalBytes: length, chunkSize: chunkSize, temporary: temporary)
            }
            try replaceFile(at: destination, with: temporary)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    private static func downloadRanges(
        url: URL,
        headers: [String: String],
        totalBytes: Int64,
        chunkSize: Int64,
        temporary: URL
    ) async throws {
        guard totalBytes > 0 else { throw downloadError("Invalid media length \(totalBytes)") }
        let requestedChunkSize = chunkSize > 0 ? chunkSize : 10 * 1024 * 1024
        let effectiveChunkSize = min(requestedChunkSize, 10 * 1024 * 1024)
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
            throw downloadError("Unable to create temporary download file")
        }
        let output = try FileHandle(forWritingTo: temporary)
        defer { try? output.close() }

        var offset: Int64 = 0
        while offset < totalBytes {
            try Task.checkCancellation()
            let requestedEnd = min(offset + effectiveChunkSize - 1, totalBytes - 1)
            var request = makeRequest(url: url, headers: headers)
            request.setValue("bytes=\(offset)-\(requestedEnd)", forHTTPHeaderField: "Range")
            let (downloadLocation, response) = try await NexaNetwork.sharedURLSession.download(for: request)
            defer { try? FileManager.default.removeItem(at: downloadLocation) }
            guard let http = response as? HTTPURLResponse else { throw downloadError("Invalid range response") }

            if http.statusCode == 206 {
                guard let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
                      let range = RequestUtil.parseContentRange(contentRange),
                      range.start == offset,
                      range.end >= range.start,
                      range.end <= requestedEnd,
                      range.total == nil || range.total == totalBytes else {
                    throw downloadError("Unexpected Content-Range for bytes \(offset)-\(requestedEnd)")
                }
                let expected = range.end - range.start + 1
                let received = try fileLength(at: downloadLocation)
                guard received == expected else {
                    throw downloadError("Incomplete byte range: received \(received) bytes, expected \(expected)")
                }
                try appendFile(at: downloadLocation, to: output)
                offset += expected
            } else if http.statusCode == 200, offset == 0 {
                let received = try fileLength(at: downloadLocation)
                guard received == totalBytes else {
                    throw downloadError("Server ignored byte ranges and returned an incomplete file")
                }
                try appendFile(at: downloadLocation, to: output)
                offset = totalBytes
            } else {
                throw downloadError("HTTP \(http.statusCode) for byte range \(offset)-\(requestedEnd)")
            }
        }
        try output.synchronize()
    }

    private static func downloadHLS(url: URL, headers: [String: String], temporary: URL) async throws {
        let masterText = try await fetchText(url: url, headers: headers)
        let mediaPlaylistURL = try selectAudioPlaylist(masterText, baseURL: url)
        let mediaText = mediaPlaylistURL == url ? masterText : try await fetchText(url: mediaPlaylistURL, headers: headers)
        let segments = mediaText
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            .compactMap { mediaPlaylistURL.resolvingMediaURL($0) }
        guard !segments.isEmpty else { throw downloadError("No segments found in HLS media playlist") }

        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else {
            throw downloadError("Unable to create temporary HLS file")
        }
        let output = try FileHandle(forWritingTo: temporary)
        defer { try? output.close() }
        for segmentURL in segments {
            try Task.checkCancellation()
            let request = makeRequest(url: segmentURL, headers: headers)
            let (downloadLocation, response) = try await NexaNetwork.sharedURLSession.download(for: request)
            defer { try? FileManager.default.removeItem(at: downloadLocation) }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw downloadError("Unable to download HLS media segment")
            }
            try appendFile(at: downloadLocation, to: output)
        }
        try output.synchronize()
    }

    private static func fetchText(url: URL, headers: [String: String]) async throws -> String {
        let (data, response) = try await NexaNetwork.sharedURLSession.data(for: makeRequest(url: url, headers: headers))
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              data.count <= maximumManifestBytes,
              let text = String(data: data, encoding: .utf8) else {
            throw downloadError("Unable to read HLS manifest")
        }
        return text
    }

    private static func selectAudioPlaylist(_ text: String, baseURL: URL) throws -> URL {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard lines.contains(where: { $0.hasPrefix("#EXT-X-STREAM-INF") || $0.hasPrefix("#EXT-X-MEDIA") }) else {
            return baseURL
        }
        if let audio = lines.first(where: { $0.hasPrefix("#EXT-X-MEDIA:TYPE=AUDIO") }),
           let uri = attribute("URI", in: audio) {
            guard let resolved = baseURL.resolvingMediaURL(uri) else { throw downloadError("Invalid relative media URL") }; return resolved
        }
        if let index = lines.firstIndex(where: { $0.hasPrefix("#EXT-X-STREAM-INF") }),
           let variant = lines.dropFirst(index + 1).first(where: { !$0.isEmpty && !$0.hasPrefix("#") }) {
            guard let resolved = baseURL.resolvingMediaURL(String(variant)) else { throw downloadError("Invalid relative media URL") }; return resolved
        }
        throw downloadError("No media URI in HLS master manifest")
    }

    private static func attribute(_ name: String, in line: String) -> String? {
        let pattern = #"(?:^|,)\s*\#(name)="([^"]+)""#
        guard let range = line.range(of: pattern, options: .regularExpression) else { return nil }
        let matched = String(line[range])
        guard let firstQuote = matched.firstIndex(of: "\""),
              let lastQuote = matched[matched.index(after: firstQuote)...].firstIndex(of: "\"") else { return nil }
        return String(matched[matched.index(after: firstQuote)..<lastQuote])
    }

    private static func appendFile(at source: URL, to output: FileHandle) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        while let data = try input.read(upToCount: bufferSize), !data.isEmpty {
            try output.write(contentsOf: data)
        }
    }

    private static func fileLength(at url: URL) throws -> Int64 {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber else {
            throw downloadError("Unable to read downloaded media size")
        }
        return size.int64Value
    }

    private static func replaceFile(at destination: URL, with temporary: URL) throws {
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: destination)
        }
    }

    private static func makeRequest(url: URL, headers: [String: String]) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    private static func downloadError(_ message: String) -> MusicPlayerError {
        .downloadFailed(message: message)
    }
}
