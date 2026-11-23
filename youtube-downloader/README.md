# `dev.nexa.youtube-downloader`

[![Nexa Plugin](https://img.shields.io/badge/Nexa-Plugin-blue.svg)](https://github.com/pigeonmal/nexa)
[![iOS Network](https://img.shields.io/badge/iOS-URLSession%20%2F%20WebKit-black.svg)](https://developer.apple.com/documentation/webkit)
[![Android Network](https://img.shields.io/badge/Android-Cronet%20%2F%20NexaNetwork-green.svg)](https://developer.android.com/develop/connectivity/cronet)

High-performance, cross-platform YouTube media stream extractor and PoToken generator for Nexa mobile applications. Fully parity-aligned across Android and iOS with zero third-party HTTP dependencies (uses shared `NexaNetwork` with Cronet on Android and `URLSession` on iOS).

Features multi-client fallback (`visionOS`, `Android VR`, `TVHTML5_SIMPLY`, `Web`, `MWeb`, `iOS`), automated cipher deciphering, headless BotGuard PoToken generation via WebKit/WebView, EBU R128 loudness extraction, and Universal Media Protocol (UMP / SABR) binary stream demuxing.

---

> **Android Minimum API:** 24. Required permissions (`INTERNET`) and Cronet networking are managed automatically.
> **iOS Minimum:** 16.0. Backed natively by `WebKit` and `CryptoKit`.

## 1. Quick Start

```nexa
plugin "plugins/youtube-downloader" as Youtube

app VideoStreamScreen {
    let extractor = Youtube.YoutubeDownloader()

    state videoTitle: String = "Loading stream..."
    state streamUrl: String = ""
    state clientUsed: String = ""

    onMount {
        Task.launch {
            try {
                let options = Youtube.YoutubeExtractStreamOptions(
                    "dQw4w9WgXcQ",
                    Youtube.YoutubeAudioQuality.high,
                    null,
                    720,
                    null,
                    null,
                    false,
                    null
                )
                let playback = await extractor.extractYoutubeStream(options)
                streamUrl = playback.audioStream.streamURL
                clientUsed = playback.clientName
                if let details = playback.videoDetails {
                    videoTitle = details.title ?? "YouTube Video"
                }
            } catch {
                videoTitle = "Failed to resolve stream"
            }
        }
    }

    body {
        Column(gap: 12, padding: 24) {
            Text(videoTitle, font: .headline)
            Text("Client: \(clientUsed)", font: .subheadline)
            if !streamUrl.isEmpty {
                Text("Stream ready for playback", font: .caption)
            }
        }
    }
}
```

---

## 2. API Reference

### `YoutubeDownloader` handle

Instantiate a `YoutubeDownloader` instance to extract direct media streams and generate BotGuard proof-of-origin tokens.

```nexa
let downloader = Youtube.YoutubeDownloader()
```

#### Methods

| Method | Return Type | Description |
|---|---|---|
| `extractYoutubeStream(options: YoutubeExtractStreamOptions)` | `async throws(YoutubeDownloaderError) -> YoutubePlaybackData` | Resolves direct audio and video streams using multi-client fallback |
| `generatePoToken(videoID: String, cookie: String?, visitorData: String?)` | `async throws(YoutubeDownloaderError) -> String` | Mints a visitor-bound BotGuard PoToken via headless WebView |
| `reportPlaybackFailure(videoID: String, clientName: String, cookie: String?, visitorData: String?)` | `Void` | Records a playback error to temporarily avoid the specified client profile |
| `clearCache(videoID: String?)` | `Void` | Evicts cached stream results (or all cached streams if videoID is null) |
| `dispose()` | `Void` | Releases resources and invalidates cached sessions |

---

### Data Structures

#### `YoutubeExtractStreamOptions`
| Field | Type | Description |
|---|---|---|
| `videoID` | `String` | 11-character YouTube video identifier |
| `audioQuality` | `YoutubeAudioQuality` | Desired audio quality (`auto`, `low`, `high`) |
| `playlistID` | `String?` | Optional playlist context |
| `videoQuality` | `Int32?` | Optional target video height (e.g. 720, 1080) |
| `cookie` | `String?` | Optional authenticated YouTube session cookie |
| `visitorData` | `String?` | Optional visitorData override token |
| `authenticatedOnly` | `Bool` | If true, only authenticated client profiles are queried |
| `clientName` | `String?` | Optional specific client name override |

#### `YoutubePlaybackData`
| Field | Type | Description |
|---|---|---|
| `audioStream` | `YoutubeStreamPlayback` | Selected primary audio stream with headers and chunking contract |
| `videoStream` | `YoutubeStreamPlayback?` | Selected video stream if video was requested |
| `clientName` | `String` | InnerTube client profile that successfully resolved the stream |
| `streamExpiresInSeconds` | `Int32` | URL validity time in seconds |
| `audioConfig` | `YoutubeAudioConfig?` | Perceptual loudness and EBU R128 loudness metadata |
| `videoDetails` | `YoutubeVideoDetails?` | Title, author, channel ID, duration, and view count |
| `playbackTracking` | `YoutubePlaybackTracking?` | Watchtime and playback ping tracking endpoints |
| `extractionDurationMs` | `Float64` | Total time spent resolving the stream in milliseconds |
| `poTokenDurationMs` | `Float64?` | Time spent minting the PoToken if one was required |
| `sabrStreamingURL` | `String?` | UMP / SABR server streaming URL if applicable |

#### `YoutubeStreamPlayback`
| Field | Type | Description |
|---|---|---|
| `format` | `YoutubeStreamFormat` | Format metadata (itag, mimeType, bitrate, samplerate, channels) |
| `streamURL` | `String` | Resolved direct HTTP URL or HLS playlist manifest URL |
| `requestHeaders` | `Map<String, String>` | HTTP headers required to stream or download this URL |
| `rangeChunkSizeBytes` | `Int64` | Recommended HTTP range chunk size in bytes |
| `isHLS` | `Bool` | True if the stream is an Apple HLS m3u8 playlist |
| `isSABR` | `Bool` | True if the stream requires Universal Media Protocol (UMP) parsing |
| `sabrUstreamerConfig` | `String?` | Base64 ustreamer configuration for SABR binary requests |
