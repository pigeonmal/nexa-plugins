import Foundation

extension URL {
    var isHLSPlaylist: Bool {
        pathExtension.lowercased() == "m3u8" || absoluteString.contains("manifest/hls")
    }

    func resolvingMediaURL(_ value: String) -> URL? {
        URL(string: value, relativeTo: self)?.absoluteURL
    }
}
