import Foundation
import AVFoundation
import MediaPlayer

@MainActor
extension MusicPlaybackSession {
    public func setQueue(_ tracks: [TrackMetadata], _ playWhenReady: Bool, _ startIndex: Int32) {
        self.queue = tracks
        self.originalQueue = tracks
        self.isShuffled = false
        let safeIndex = max(0, min(startIndex, Int32(tracks.count - 1)))
        self.currentIndex = safeIndex
        currentTime = 0
        duration = 0
        bufferedTime = 0

        notifyQueueChanged()

        if !tracks.isEmpty {
            let track = tracks[Int(safeIndex)]
            self.isPlaying = playWhenReady
            if playWhenReady {
                loadAndPlayTrack(track, autoplay: true)
            } else {
                player.pause()
                loadAndPlayTrack(track, autoplay: false)
            }
            notifyTrackChanged(track)
        } else {
            clearQueueAndStop()
        }
    }

    public func setQueueWithShuffle(_ tracks: [TrackMetadata], _ playWhenReady: Bool) {
        self.originalQueue = tracks
        self.queue = tracks.shuffled()
        self.isShuffled = true
        self.currentIndex = 0
        currentTime = 0
        duration = 0
        bufferedTime = 0

        notifyQueueChanged()

        if !queue.isEmpty {
            let track = queue[0]
            self.isPlaying = playWhenReady
            if playWhenReady {
                loadAndPlayTrack(track, autoplay: true)
            } else {
                player.pause()
                loadAndPlayTrack(track, autoplay: false)
            }
            notifyTrackChanged(track)
        }
    }

    public func addTrack(_ track: TrackMetadata) {
        queue.append(track)
        originalQueue.append(track)
        notifyQueueChanged()
        requestPrefetchIfReady()
    }

    public func addTracks(_ tracks: [TrackMetadata]) {
        queue.append(contentsOf: tracks)
        originalQueue.append(contentsOf: tracks)
        notifyQueueChanged()
        requestPrefetchIfReady()
    }

    public func removeTrack(_ index: Int32) {
        guard index >= 0 && index < queue.count else { return }
        let removed = queue.remove(at: Int(index))
        removeOriginalTrack(id: removed.id)
        if index < currentIndex {
            currentIndex -= 1
        } else if index == currentIndex {
            if queue.isEmpty {
                clearQueueAndStop()
                return
            }
            currentIndex = min(index, Int32(queue.count - 1))
            currentTime = 0
            duration = 0
            bufferedTime = 0
            let current = queue[Int(currentIndex)]
            loadAndPlayTrack(current)
            notifyTrackChanged(current)
        }
        notifyQueueChanged()
        requestPrefetchIfReady()
    }

    public func moveTrack(_ fromIndex: Int32, _ toIndex: Int32) {
        guard fromIndex >= 0 && fromIndex < queue.count,
              toIndex >= 0 && toIndex < queue.count else { return }
        let track = queue.remove(at: Int(fromIndex))
        queue.insert(track, at: Int(toIndex))
        if isShuffled {
            moveOriginalTrack(track, toMatchQueuePosition: Int(toIndex))
        } else {
            originalQueue = queue
        }
        if currentIndex == fromIndex {
            currentIndex = toIndex
        } else if fromIndex < currentIndex && toIndex >= currentIndex {
            currentIndex -= 1
        } else if fromIndex > currentIndex && toIndex <= currentIndex {
            currentIndex += 1
        }
        notifyQueueChanged()
        requestPrefetchIfReady()
    }

    public func clearQueueAndStop() {
        resolutionGeneration &+= 1
        audioEffectsGeneration &+= 1
        silenceSkipAudioTap = nil
        errorManager.resetRetry()
        currentStreamInfo = nil
        queue.removeAll()
        originalQueue.removeAll()
        currentIndex = -1
        player.replaceCurrentItem(with: nil)
        state = .idle
        isPlaying = false
        currentTime = 0
        duration = 0
        bufferedTime = 0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        notifyTrackChanged(nil)
        notifyQueueChanged()
    }

    public func safeClearQueue() {
        if currentIndex >= 0 && currentIndex < queue.count {
            let current = queue[Int(currentIndex)]
            queue = [current]
            originalQueue = [current]
            currentIndex = 0
            notifyQueueChanged()
        } else {
            clearQueueAndStop()
        }
    }

    public func shuffleQueue() {
        guard !queue.isEmpty else { return }
        if isShuffled {
            // Restore original order
            let currentTrack = getCurrentTrack()
            queue = originalQueue
            isShuffled = false
            if let current = currentTrack, let idx = queue.firstIndex(where: { $0.id == current.id }) {
                currentIndex = Int32(idx)
            }
        } else {
            let currentTrack = getCurrentTrack()
            var remaining = queue
            if let current = currentTrack, let idx = remaining.firstIndex(where: { $0.id == current.id }) {
                remaining.remove(at: idx)
                queue = [current] + remaining.shuffled()
                currentIndex = 0
            } else {
                queue = queue.shuffled()
                currentIndex = 0
            }
            isShuffled = true
        }
        notifyQueueChanged()
        requestPrefetchIfReady()
    }

    public func addNextTrack(_ track: TrackMetadata) {
        let insertIndex = Int(currentIndex + 1)
        if insertIndex >= 0 && insertIndex <= queue.count {
            queue.insert(track, at: insertIndex)
            insertNextInOriginalQueue([track])
            notifyQueueChanged()
            requestPrefetchIfReady()
        } else {
            addTrack(track)
        }
    }

    public func addNextTracks(_ tracks: [TrackMetadata]) {
        let insertIndex = Int(currentIndex + 1)
        if insertIndex >= 0 && insertIndex <= queue.count {
            queue.insert(contentsOf: tracks, at: insertIndex)
            insertNextInOriginalQueue(tracks)
            notifyQueueChanged()
            requestPrefetchIfReady()
        } else {
            addTracks(tracks)
        }
    }

    public func getCurrentTrack() -> TrackMetadata? {
        guard currentIndex >= 0 && currentIndex < queue.count else { return nil }
        return queue[Int(currentIndex)]
    }

    public func getQueueState() -> QueueState {
        return QueueState(tracks: queue, currentIndex: currentIndex, repeatMode: repeatMode)
    }

    private func requestPrefetchIfReady() {
        guard state == .ready, isPlaying else { return }
        prefetchUpcomingTrack()
    }

    private func removeOriginalTrack(id: String) {
        guard let index = originalQueue.firstIndex(where: { $0.id == id }) else { return }
        originalQueue.remove(at: index)
    }

    private func insertNextInOriginalQueue(_ tracks: [TrackMetadata]) {
        guard !isShuffled else {
            if let current = getCurrentTrack(),
               let index = originalQueue.firstIndex(where: { $0.id == current.id }) {
                originalQueue.insert(contentsOf: tracks, at: index + 1)
            } else {
                originalQueue.append(contentsOf: tracks)
            }
            return
        }
        originalQueue = queue
    }

    private func moveOriginalTrack(_ track: TrackMetadata, toMatchQueuePosition position: Int) {
        guard let originalIndex = originalQueue.firstIndex(where: { $0.id == track.id }) else { return }
        let moved = originalQueue.remove(at: originalIndex)
        let insertIndex: Int
        if position == 0, queue.count > 1,
           let nextIndex = originalQueue.firstIndex(where: { $0.id == queue[1].id }) {
            insertIndex = nextIndex
        } else if position > 0,
                  let previousIndex = originalQueue.firstIndex(where: { $0.id == queue[position - 1].id }) {
            insertIndex = previousIndex + 1
        } else {
            insertIndex = originalQueue.count
        }
        originalQueue.insert(moved, at: min(insertIndex, originalQueue.count))
    }
}
