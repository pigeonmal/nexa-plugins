import Foundation
import UIKit

@MainActor
final class MusicBitmapLoader {
    static let shared = MusicBitmapLoader()

    private let cache = NSCache<NSURL, UIImage>()

    func image(for url: URL) async -> UIImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        guard let (data, response) = try? await NexaNetwork.sharedURLSession.data(from: url),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true,
              data.count <= Self.maximumArtworkBytes,
              let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: url as NSURL)
        return image
    }

    func clear() {
        cache.removeAllObjects()
    }

    private static let maximumArtworkBytes = 12 * 1024 * 1024
}
