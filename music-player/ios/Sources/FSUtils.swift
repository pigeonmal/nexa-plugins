import Foundation

@MainActor
enum FSUtils {
    static func localMusicDirectory(using fileManager: FileManager = .default) -> URL {
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let directory = support.appendingPathComponent("music", isDirectory: true)
        if !fileManager.fileExists(atPath: directory.path) {
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        return directory
    }

    static func localMusicURL(for trackId: String, using fileManager: FileManager = .default) -> URL {
        let name = trackId.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return localMusicDirectory(using: fileManager).appendingPathComponent("\(name).mp3")
    }
}
