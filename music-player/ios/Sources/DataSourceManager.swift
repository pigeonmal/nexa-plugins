import CryptoKit
import Foundation

/// Caches YouTube stream resolutions and coalesces concurrent requests for the
/// same track and authentication context.
@MainActor
final class DataSourceManager {
    typealias Resolver = @MainActor () async throws -> MusicResolvedTrackStream

    private struct Key: Hashable {
        let trackId: String
        let cookieFingerprint: String
        let visitorDataFingerprint: String
        let isMetered: Bool
    }

    private struct Entry {
        let stream: MusicResolvedTrackStream
        let expiresAtUptime: TimeInterval
    }

    private var cache: [Key: Entry] = [:]
    private var order: [Key] = []
    private var inFlight: [Key: Task<MusicResolvedTrackStream, Error>] = [:]

    func resolve(
        trackId: String,
        cookie: String?,
        visitorData: String?,
        isMetered: Bool,
        using resolver: @escaping Resolver
    ) async throws -> MusicResolvedTrackStream {
        let key = makeKey(trackId: trackId, cookie: cookie, visitorData: visitorData, isMetered: isMetered)
        if let entry = cache[key], entry.expiresAtUptime - Self.nowUptime > Self.expiryMargin {
            order.removeAll { $0 == key }
            order.append(key)
            return entry.stream
        }
        cache.removeValue(forKey: key)
        order.removeAll { $0 == key }
        if let existing = inFlight[key] { return try await existing.value }

        let task = Task<MusicResolvedTrackStream, Error> { @MainActor in try await resolver() }
        inFlight[key] = task
        do {
            let stream = try await task.value
            inFlight.removeValue(forKey: key)
            let lifetime = min(Self.maximumLifetime, max(0, Double(stream.streamExpiresInSeconds ?? 300)))
            if lifetime > 0 {
                cache[key] = Entry(stream: stream, expiresAtUptime: Self.nowUptime + lifetime)
                order.removeAll { $0 == key }
                order.append(key)
                while order.count > Self.maxEntries { cache.removeValue(forKey: order.removeFirst()) }
            }
            return stream
        } catch {
            inFlight.removeValue(forKey: key)
            throw error
        }
    }

    func prefetch(
        trackId: String,
        cookie: String?,
        visitorData: String?,
        isMetered: Bool,
        using resolver: @escaping Resolver
    ) {
        let key = makeKey(trackId: trackId, cookie: cookie, visitorData: visitorData, isMetered: isMetered)
        guard (cache[key]?.expiresAtUptime ?? 0) - Self.nowUptime <= Self.expiryMargin,
              inFlight[key] == nil else { return }
        let task = Task<MusicResolvedTrackStream, Error> { @MainActor in try await resolver() }
        inFlight[key] = task
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let stream = try await task.value
                guard !Task.isCancelled else { return }
                self.store(stream, for: key)
            } catch { }
            self.inFlight.removeValue(forKey: key)
        }
    }

    func invalidate(trackId: String) {
        let matchingKeys = Set(cache.keys.filter { $0.trackId == trackId } + inFlight.keys.filter { $0.trackId == trackId })
        for key in matchingKeys {
            cache.removeValue(forKey: key)
            inFlight.removeValue(forKey: key)?.cancel()
        }
        order.removeAll { $0.trackId == trackId }
    }

    func clear() {
        inFlight.values.forEach { $0.cancel() }
        inFlight.removeAll()
        cache.removeAll()
        order.removeAll()
    }

    private func store(_ stream: MusicResolvedTrackStream, for key: Key) {
        let lifetime = min(Self.maximumLifetime, max(0, Double(stream.streamExpiresInSeconds ?? 300)))
        guard lifetime > 0 else { return }
        cache[key] = Entry(stream: stream, expiresAtUptime: Self.nowUptime + lifetime)
        order.removeAll { $0 == key }
        order.append(key)
        while order.count > Self.maxEntries { cache.removeValue(forKey: order.removeFirst()) }
    }

    private func makeKey(trackId: String, cookie: String?, visitorData: String?, isMetered: Bool) -> Key {
        Key(
            trackId: trackId,
            cookieFingerprint: Self.fingerprint(cookie),
            visitorDataFingerprint: Self.fingerprint(visitorData),
            isMetered: isMetered
        )
    }

    private static func fingerprint(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "none" }
        return SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static let maxEntries = 32
    private static let expiryMargin: TimeInterval = 15
    private static let maximumLifetime: TimeInterval = 30 * 60
    private static var nowUptime: TimeInterval { ProcessInfo.processInfo.systemUptime }
}
