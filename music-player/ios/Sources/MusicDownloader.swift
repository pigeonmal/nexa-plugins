import Foundation

@MainActor
final class MusicDownloader {
    static let shared = MusicDownloader()

    private let fileManager = FileManager.default
    private var activeDownloadTasks: [String: Task<DownloadTaskResult, Error>] = [:]

    private var musicDirectory: URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("music", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    func localMusicURL(for trackId: String) -> URL {
        let safeName = trackId.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return musicDirectory.appendingPathComponent("\(safeName).mp3")
    }

    func isTrackDownloaded(_ trackId: String) -> Bool {
        let path = localMusicURL(for: trackId).path
        return fileManager.fileExists(atPath: path)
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
    }

    func cancelDownload(_ trackId: String) {
        activeDownloadTasks.removeValue(forKey: trackId)?.cancel()
    }

    func downloadTrack(_ trackId: String) async throws(MusicPlayerError) -> DownloadTaskResult {
        guard !trackId.isEmpty else {
            throw .trackNotFound(trackId: trackId)
        }

        let task = Task<DownloadTaskResult, Error> { @MainActor in
            let destinationURL = self.localMusicURL(for: trackId)
            let tempURL = destinationURL.appendingPathExtension("part")
            try? self.fileManager.removeItem(at: tempURL)

            var streamURL: URL?
            var headers: [String: String] = [:]
            var loudnessDb: Double?
            var lengthSeconds: Double?

            if trackId.hasPrefix("http://") || trackId.hasPrefix("https://") {
                streamURL = URL(string: trackId)
            } else {
                do {
                    let info = try await MusicPlayerBridge.shared.resolve(trackId: trackId)
                    streamURL = URL(string: info.streamURL)
                    headers = info.headers
                    loudnessDb = info.loudnessDb
                    lengthSeconds = info.durationSeconds
                } catch {
                    throw MusicPlayerError.downloadFailed(message: "Failed to resolve stream for \(trackId): \(error.localizedDescription)")
                }
            }

            guard let streamURL else {
                throw MusicPlayerError.invalidUrl
            }

            var request = URLRequest(url: streamURL)
            for (key, val) in headers {
                request.setValue(val, forHTTPHeaderField: key)
            }

            do {
                let (downloadedLocation, _) = try await NexaNetwork.sharedURLSession.download(for: request)
                if self.fileManager.fileExists(atPath: destinationURL.path) {
                    try? self.fileManager.removeItem(at: destinationURL)
                }
                try self.fileManager.moveItem(at: downloadedLocation, to: destinationURL)
                return DownloadTaskResult(lengthSeconds: lengthSeconds, loudnessDb: loudnessDb)
            } catch is CancellationError {
                try? self.fileManager.removeItem(at: tempURL)
                throw MusicPlayerError.taskCancelled
            } catch let urlError as URLError where urlError.code == .cancelled {
                try? self.fileManager.removeItem(at: tempURL)
                throw MusicPlayerError.taskCancelled
            } catch let error as MusicPlayerError {
                try? self.fileManager.removeItem(at: tempURL)
                throw error
            } catch {
                try? self.fileManager.removeItem(at: tempURL)
                throw MusicPlayerError.downloadFailed(message: error.localizedDescription)
            }
        }

        activeDownloadTasks[trackId] = task
        defer { activeDownloadTasks.removeValue(forKey: trackId) }

        do {
            return try await task.value
        } catch is CancellationError {
            throw .taskCancelled
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw .taskCancelled
        } catch let err as MusicPlayerError {
            throw err
        } catch {
            throw .downloadFailed(message: error.localizedDescription)
        }
    }
}
