# `dev.nexa.music-player`

[![Nexa Plugin](https://img.shields.io/badge/Nexa-Plugin-blue.svg)](https://github.com/pigeonmal/nexa)
[![iOS Audio](https://img.shields.io/badge/iOS-AVFoundation%20%2F%20MediaPlayer-black.svg)](https://developer.apple.com/documentation/avfoundation)
[![Android Audio](https://img.shields.io/badge/Android-Media3%20%2F%20ExoPlayer-green.svg)](https://developer.android.com/media/media3)

Full-featured, production-grade audio player and media library service for Nexa mobile applications. Backed natively by Android Media3/ExoPlayer with foreground `MediaSessionService` and iOS `AVFoundation` with `MPRemoteCommandCenter` and `MPNowPlayingInfoCenter`.

Supports local playback, range chunk streaming, YouTube audio stream extraction, offline song downloading, automatic loudness normalization (LUFS), sleep timers, lock screen controls, and system audio focus management.

---

> **Android Minimum API:** 24. Required permissions and `MediaSessionService` foreground declarations are injected automatically.
> **iOS:** Background audio mode (`UIBackgroundModes: ["audio"]`) is declared automatically in `plugin.config.nx`.

## 1. Quick Start

```nexa
plugin "plugins/music-player" as Music

app MusicPlayerScreen {
    let player = Music.MusicPlayer()

    state currentTitle: String = "No track loaded"
    state currentArtist: String = "Unknown artist"
    state isPlaying: Bool = false
    state progress: Double = 0.0
    state duration: Double = 0.0

    onMount {
        player.onPlaybackStateChanged = (state, playing) => {
            isPlaying = playing
        }
        player.onTrackChanged = (track, index, total) => {
            if let t = track {
                currentTitle = t.title
                currentArtist = t.artistsString
            }
        }
        player.onProgressChanged = (current, buffered, total) => {
            progress = current
            duration = total
        }

        // Initialize queue
        let track = Music.TrackMetadata(
            "song-1",
            "Midnight City",
            "M83",
            "Hurry Up, We're Dreaming",
            "https://example.com/artwork.jpg",
            "https://example.com/stream.mp3",
            null
        )
        player.setQueue([track], false, 0)
    }

    body {
        Column(gap: 16, padding: 24) {
            Text(currentTitle, font: .headline)
            Text(currentArtist, font: .subheadline)

            Slider(value: progress, min: 0.0, max: duration > 0.0 ? duration : 1.0) { val in
                player.seek(val)
            }

            Row(gap: 20) {
                Button("Previous") {
                    player.skipToPrevious()
                }
                Button(isPlaying ? "Pause" : "Play") {
                    if isPlaying {
                        player.pause()
                    } else {
                        player.play()
                    }
                }
                Button("Next") {
                    player.skipToNext()
                }
            }
        }
    }
}
```

---

## 2. API Reference

### `MusicPlayer` handle

Instantiate a `MusicPlayer` instance to manage queue playback, audio routing, background media sessions, and offline track caching.

```nexa
let player = Music.MusicPlayer()
```

#### Properties

| Property | Type | Access | Description |
|---|---|---|---|
| `state` | `PlaybackState` | Read-only | Current lifecycle state (`idle`, `buffering`, `ready`, `ended`) |
| `isPlaying` | `Bool` | Read-only | True when audio is actively rendering |
| `duration` | `Double` | Read-only | Duration of the current track in seconds |
| `currentTime` | `Double` | Read-only | Current playback position in seconds |
| `isSleepTimerActive` | `Bool` | Read-only | True if a countdown or track-end sleep timer is pending |
| `sleepTimerRemainingSeconds` | `Int64` | Read-only | Seconds remaining before sleep timer fires |
| `sleepTimerPauseAtTrackEnd` | `Bool` | Read-only | True if sleep timer is set to pause when the current song completes |
| `volume` | `Double` | Read / Write | Player volume normalized between `0.0` and `1.0` |
| `playbackSpeed` | `Double` | Read / Write | Playback pitch-corrected rate multiplier (e.g. `1.0`, `1.5`, `2.0`) |
| `muted` | `Bool` | Read / Write | Mute toggle without changing target volume |
| `repeatMode` | `RepeatMode` | Read / Write | Repeat behavior (`off`, `one`, `all`) |

---

#### Playback Control Methods

| Method | Return Type | Description |
|---|---|---|
| `prepare(url: String)` | `async throws(MusicPlayerError) -> Void` | Prepares single audio URL for immediate playback |
| `play()` | `Void` | Begins or resumes playback |
| `pause()` | `Void` | Pauses audio playback and updates lock screen session |
| `seek(positionSeconds: Double)` | `Void` | Seeks playback to position in seconds |
| `seekTo(positionMs: Double, autoPlay: Bool)` | `Void` | Seeks to millisecond offset with optional autoPlay trigger |
| `skipToNext()` | `Void` | Skips to next track in queue or wraps based on `repeatMode` |
| `skipToPrevious()` | `Void` | Restarts current track or skips to previous track |
| `skipToTrack(index: Int32)` | `Void` | Navigates directly to the specified queue index |
| `hasNextMediaItem()` | `Bool` | Returns true if there is a next track in queue |
| `hasPreviousMediaItem()` | `Bool` | Returns true if there is a previous track in queue |
| `getPlaybackSpeed()` | `Double` | Returns current playback speed multiplier |
| `setPlaybackSpeed(speed: Double)` | `Void` | Sets playback speed multiplier |
| `getPlaybackStatus()` | `PlaybackStatus` | Returns consolidated `PlaybackStatus(state, isPlaying)` snapshot |
| `getProgress()` | `PlaybackProgress` | Returns `PlaybackProgress(position, duration, buffered)` snapshot |
| `getVolume()` | `Double` | Returns current player volume (`0.0` - `1.0`) |
| `setVolume(volume: Double)` | `Void` | Sets player volume (`0.0` - `1.0`) |
| `getMuted()` | `Bool` | Returns mute status |
| `setMuted(muted: Bool)` | `Void` | Toggles player mute state |
| `dispose()` | `Void` | Disposes player instance, releases audio focus, and invalidates session |

---

#### Queue Management Methods

| Method | Return Type | Description |
|---|---|---|
| `setQueue(tracks: Array<TrackMetadata>, playWhenReady: Bool, startIndex: Int32)` | `Void` | Replaces current queue and begins loading from `startIndex` |
| `setQueueWithShuffle(tracks: Array<TrackMetadata>, playWhenReady: Bool)` | `Void` | Sets new queue shuffled and plays immediately if requested |
| `addTrack(track: TrackMetadata)` | `Void` | Appends single track to the end of the queue |
| `addTracks(tracks: Array<TrackMetadata>)` | `Void` | Appends multiple tracks to the end of the queue |
| `addNextTrack(track: TrackMetadata)` | `Void` | Inserts track immediately after current track index |
| `addNextTracks(tracks: Array<TrackMetadata>)` | `Void` | Inserts multiple tracks immediately after current track index |
| `removeTrack(index: Int32)` | `Void` | Removes track at specified zero-based index |
| `moveTrack(fromIndex: Int32, toIndex: Int32)` | `Void` | Re-orders queue track from `fromIndex` to `toIndex` |
| `shuffleQueue()` | `Void` | Toggles shuffle order preserving current active track |
| `clearQueueAndStop()` | `Void` | Clears all queue items, stops playback, and clears lock screen metadata |
| `safeClearQueue()` | `Void` | Keeps active playing track and trims all surrounding items |
| `getCurrentTrack()` | `TrackMetadata?` | Returns currently loaded track metadata or `null` |
| `getQueueState()` | `QueueState` | Returns snapshot of queue, current index, and repeat mode |
| `getRepeatMode()` | `RepeatMode` | Returns active repeat mode |
| `setRepeatMode(mode: RepeatMode)` | `Void` | Sets active repeat mode (`off`, `one`, `all`) |

---

#### Configuration & Settings

| Method | Return Type | Description |
|---|---|---|
| `getConfig()` | `PlaybackConfig` | Returns active playback engine configuration |
| `setConfig(config: PlaybackConfig)` | `Void` | Updates full playback configuration |
| `configure(skipSilence: Bool, audioNormalization: Bool, pauseOnMute: Bool)` | `Void` | Convenience update for common playback options |
| `setYoutubeAuth(cookie: String?, visitorData: String?)` | `Void` | Configures authenticated cookies and visitor tokens for YouTube stream extraction |
| `openSystemEqualizer()` | `Bool` | Opens native system audio equalizer if supported by the host OS |
| `getDeviceVolume()` | `Double` | Returns current system hardware volume (`0.0` - `1.0`) |
| `setDeviceVolume(volume: Double)` | `Void` | Adjusts hardware/output volume |
| `updateMetadata(title: String, artist: String?, album: String?)` | `Void` | Overrides lock screen Now Playing metadata on the fly |

---

#### Sleep Timer Methods

| Method | Return Type | Description |
|---|---|---|
| `startSleepTimer(minutes: Double)` | `Void` | Starts countdown timer to pause playback after elapsed minutes |
| `startSleepTimerAtTrackEnd()` | `Void` | Enqueues pause command for when the current track finishes playing |
| `clearSleepTimer()` | `Void` | Cancels any active sleep timer |
| `getSleepTimerStatus()` | `SleepTimerStatus` | Returns `SleepTimerStatus(isActive, triggerTime, pauseWhenSongEnd)` |

---

#### Offline Downloads & Utilities

| Method | Return Type | Description |
|---|---|---|
| `downloadTrack(trackId: String)` | `async throws(MusicPlayerError) -> DownloadTaskResult` | Downloads audio file for offline playback |
| `cancelDownload(trackId: String)` | `Void` | Aborts ongoing track download |
| `deleteDownloadedTrack(trackId: String)` | `async throws(MusicPlayerError) -> Void` | Deletes offline cached file from storage |
| `isTrackDownloaded(trackId: String)` | `Bool` | Returns true if track is cached offline on disk |
| `getDownloadedTrackPath(trackId: String)` | `String?` | Returns absolute filesystem path to cached track if present |
| `sha1(input: String)` | `String` | Hardware SHA-1 digest hex string helper |

---

### Events & Callbacks

| Callback Property | Signature | Description |
|---|---|---|
| `onStateChanged` | `(state: PlaybackState) -> Void` | Fired on playback state change (`idle`, `buffering`, `ready`, `ended`) |
| `onPlaybackStateChanged` | `(state: PlaybackState, isPlaying: Bool) -> Void` | Fired when either playback state or isPlaying status updates |
| `onTrackChanged` | `(track: TrackMetadata?, index: Double, total: Double) -> Void` | Fired when current active track changes |
| `onProgressChanged` | `(position: Double, buffered: Double, duration: Double) -> Void` | Fired periodically with playback progress in seconds |
| `onQueueChanged` | `(currentIndex: Double, queueLength: Double) -> Void` | Fired when queue contents or ordering changes |
| `onPlaybackError` | `(errorCode: Double, message: String, consecutiveErrors: Double, nextTrackId: String?) -> Void` | Fired when playback encounters an error |
| `onDeviceVolumeChanged` | `(muted: Bool, volume: Double) -> Void` | Fired when system hardware volume button or route changes |
| `onAudioFocusChanged` | `(focusChange: String) -> Void` | Fired on system interruption (`GAIN`, `LOSS`, `LOSS_TRANSIENT`) |
| `onSleepTimerEnded` | `() -> Void` | Fired when sleep timer triggers and pauses audio |
| `onEnded` | `() -> Void` | Fired when queue reaches the end without looping |

---

### Data Structures

#### `TrackMetadata`
| Field | Type | Description |
|---|---|---|
| `id` | `String` | Unique track identifier (or YouTube video ID) |
| `title` | `String` | Song title |
| `artistsString` | `String` | Primary and featured artists string |
| `album` | `String?` | Album name or `null` |
| `artworkUri` | `String` | URL or file URI to cover artwork image |
| `url` | `String?` | Direct audio stream URL or `null` (auto-resolved if YouTube ID) |
| `extra` | `ExtraTrackMetadata?` | Optional extended metadata including loudness and artist details |

#### `PlaybackConfig`
| Field | Type | Default | Description |
|---|---|---|---|
| `skipSilence` | `Bool` | `false` | Automatically skip silent passages |
| `audioNormalization` | `Bool` | `true` | Apply EBU R128 / LUFS volume normalization |
| `autoLoadMore` | `Bool` | `true` | Pre-fetch and resolve upcoming tracks |
| `autoSkipOnUnresolvableError` | `Bool` | `true` | Automatically skip unplayable tracks |
| `maxPlaybackConsecutiveSkipError` | `Double` | `3.0` | Maximum consecutive error skips before stopping |
| `maxRetry` | `Double` | `3.0` | Network stream retry count |
| `retryDelayMs` | `Double` | `1000.0` | Initial retry backoff interval in milliseconds |
| `pauseOnMute` | `Bool` | `true` | Automatically pause playback when headphones are disconnected |
| `persistQueue` | `Bool` | `true` | Persist active queue state across app launches |
