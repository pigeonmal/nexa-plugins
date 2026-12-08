import CryptoKit
import Foundation

struct MediaStreamCacheHit: Sendable {
    let data: Data
    let totalLength: Int64?
}

/// A bounded disk cache for progressive media bytes, matching Media3's cache
/// behavior without making AVPlayer's audio path depend on an in-memory copy.
actor MediaStreamCache {
    static let shared = MediaStreamCache()

    private struct Manifest: Codable {
        var totalLength: Int64?
        var loudnessDb: Double?
    }

    private let fileManager = FileManager.default
    private let root: URL
    private let maximumBytes: Int64 = 256 * 1024 * 1024
    private let pruneIntervalBytes: Int64 = 8 * 1024 * 1024
    private var bytesSinceLastPrune = Int64.max

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        root = caches.appendingPathComponent("musicplayer/media", isDirectory: true)
    }

    func read(trackId: String, offset: Int64, maxLength: Int64) throws -> MediaStreamCacheHit? {
        guard offset >= 0, maxLength > 0 else { return nil }
        let directory = trackDirectory(trackId)
        let manifest = readManifest(in: directory)

        let fullFile = directory.appendingPathComponent("full.bin")
        if fileManager.fileExists(atPath: fullFile.path) {
            let total = try fileLength(at: fullFile)
            guard offset < total else { return nil }
            let data = try readFile(fullFile, offset: offset, length: min(maxLength, total - offset))
            guard !data.isEmpty else { return nil }
            touch(fullFile)
            return MediaStreamCacheHit(data: data, totalLength: total)
        }

        guard let files = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) else { return nil }

        for file in files {
            guard let (start, length) = range(from: file),
                  offset >= start,
                  offset < start + length else { continue }
            let count = min(maxLength, start + length - offset)
            let data = try readFile(file, offset: offset - start, length: count)
            guard !data.isEmpty else { return nil }
            touch(file)
            touch(directory)
            return MediaStreamCacheHit(data: data, totalLength: manifest?.totalLength)
        }
        return nil
    }

    func storeRange(
        trackId: String,
        offset: Int64,
        length: Int64,
        totalLength: Int64?,
        from temporaryFile: URL
    ) throws {
        guard offset >= 0, length > 0,
              (try? fileLength(at: temporaryFile)) == length else { return }
        let directory = trackDirectory(trackId)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent("range-\(offset)-\(length).bin")
        try replaceCopy(from: temporaryFile, at: target)
        var manifest = readManifest(in: directory) ?? Manifest(totalLength: nil, loudnessDb: nil)
        if let totalLength, totalLength > 0 { manifest.totalLength = totalLength }
        try writeManifest(manifest, in: directory)
        touch(directory)
        bytesSinceLastPrune = min(Int64.max - length, bytesSinceLastPrune) + length
        if bytesSinceLastPrune >= pruneIntervalBytes {
            try pruneIfNeeded()
            bytesSinceLastPrune = 0
        }
    }

    func storeFull(trackId: String, totalLength: Int64, from temporaryFile: URL) throws {
        guard totalLength > 0, totalLength <= maximumBytes,
              (try? fileLength(at: temporaryFile)) == totalLength else { return }
        let directory = trackDirectory(trackId)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        for file in (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            if file.lastPathComponent != "manifest.json" { try? fileManager.removeItem(at: file) }
        }
        try replaceCopy(from: temporaryFile, at: directory.appendingPathComponent("full.bin"))
        let loudnessDb = readManifest(in: directory)?.loudnessDb
        try writeManifest(Manifest(totalLength: totalLength, loudnessDb: loudnessDb), in: directory)
        touch(directory)
        try pruneIfNeeded()
        bytesSinceLastPrune = 0
    }

    func remove(trackId: String) {
        try? fileManager.removeItem(at: trackDirectory(trackId))
    }

    func loudnessDb(trackId: String) -> Double? {
        readManifest(in: trackDirectory(trackId))?.loudnessDb
    }

    func storeLoudnessDb(trackId: String, loudnessDb: Double) throws {
        guard loudnessDb.isFinite else { return }
        let directory = trackDirectory(trackId)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var manifest = readManifest(in: directory) ?? Manifest(totalLength: nil, loudnessDb: nil)
        manifest.loudnessDb = loudnessDb
        try writeManifest(manifest, in: directory)
    }

    func removeAll() {
        try? fileManager.removeItem(at: root)
    }

    private func trackDirectory(_ trackId: String) -> URL {
        let digest = SHA256.hash(data: Data(trackId.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(digest, isDirectory: true)
    }

    private func range(from file: URL) -> (start: Int64, length: Int64)? {
        let parts = file.deletingPathExtension().lastPathComponent.split(separator: "-")
        guard parts.count == 3, parts[0] == "range",
              let start = Int64(parts[1]), let length = Int64(parts[2]), length > 0 else { return nil }
        return (start, length)
    }

    private func readManifest(in directory: URL) -> Manifest? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")) else { return nil }
        return try? JSONDecoder().decode(Manifest.self, from: data)
    }

    private func writeManifest(_ manifest: Manifest, in directory: URL) throws {
        let data = try JSONEncoder().encode(manifest)
        let target = directory.appendingPathComponent("manifest.json")
        let temporary = directory.appendingPathComponent("manifest.tmp")
        try data.write(to: temporary, options: .atomic)
        if fileManager.fileExists(atPath: target.path) { try fileManager.removeItem(at: target) }
        try fileManager.moveItem(at: temporary, to: target)
    }

    private func replaceCopy(from source: URL, at target: URL) throws {
        let temporary = target.appendingPathExtension("tmp")
        try? fileManager.removeItem(at: temporary)
        try fileManager.copyItem(at: source, to: temporary)
        if fileManager.fileExists(atPath: target.path) { try fileManager.removeItem(at: target) }
        try fileManager.moveItem(at: temporary, to: target)
    }

    private func readFile(_ file: URL, offset: Int64, length: Int64) throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: Int(min(length, Int64(Int.max)))) ?? Data()
    }

    private func fileLength(at file: URL) throws -> Int64 {
        let values = try file.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize else { throw CocoaError(.fileReadUnknown) }
        return Int64(size)
    }

    private func touch(_ url: URL) {
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    }

    private func pruneIfNeeded() throws {
        guard let directories = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey]
        ) else { return }
        var mediaFiles: [(url: URL, size: Int64, modified: Date)] = []
        var total: Int64 = 0
        for directory in directories {
            let files = (try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
            )) ?? []
            for file in files where file.pathExtension == "bin" {
                guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                      let size = values.fileSize else { continue }
                let bytes = Int64(size)
                total += bytes
                mediaFiles.append((file, bytes, values.contentModificationDate ?? .distantPast))
            }
        }
        for entry in mediaFiles.sorted(by: { $0.modified < $1.modified }) where total > maximumBytes {
            try? fileManager.removeItem(at: entry.url)
            total -= entry.size
        }
    }
}
