import Foundation

public struct SabrPart: Sendable {
    public static let typeMediaHeader = 20
    public static let typeMedia = 21
    public static let typeMediaEnd = 22

    public let type: Int
    public let payload: Data

    public init(type: Int, payload: Data) {
        self.type = type
        self.payload = payload
    }
}

public struct SabrMediaHeader: Sendable {
    public let itag: Int32
    public let videoId: String?
    public let sequenceNumber: Int64
    public let isInitSegment: Bool
    public let contentLength: Int64
    public let startDataRange: Int64

    public init(
        itag: Int32,
        videoId: String?,
        sequenceNumber: Int64,
        isInitSegment: Bool,
        contentLength: Int64,
        startDataRange: Int64
    ) {
        self.itag = itag
        self.videoId = videoId
        self.sequenceNumber = sequenceNumber
        self.isInitSegment = isInitSegment
        self.contentLength = contentLength
        self.startDataRange = startDataRange
    }
}

public struct SabrChunk: Sendable {
    public let header: SabrMediaHeader?
    public let data: Data
    public let isEnd: Bool

    public init(header: SabrMediaHeader?, data: Data, isEnd: Bool) {
        self.header = header
        self.data = data
        self.isEnd = isEnd
    }
}

public struct SabrBootstrap: Sendable {
    public let serverAbrStreamingUrl: String
    public let videoPlaybackUstreamerConfig: String?

    public init(serverAbrStreamingUrl: String, videoPlaybackUstreamerConfig: String?) {
        self.serverAbrStreamingUrl = serverAbrStreamingUrl
        self.videoPlaybackUstreamerConfig = videoPlaybackUstreamerConfig
    }
}

public enum SabrProtoCodec {
    public static func decodeMediaHeader(payload: Data) -> SabrMediaHeader {
        let reader = ProtoReader(data: payload)
        var itag: Int32 = 0
        var videoId: String?
        var sequenceNumber: Int64 = 0
        var isInitSegment = false
        var contentLength: Int64 = 0
        var startDataRange: Int64 = 0

        while reader.hasMore {
            guard let (fieldNumber, wireType) = reader.readTag() else { break }
            switch fieldNumber {
            case 1: videoId = reader.readString()
            case 2: itag = Int32(reader.readVarint())
            case 4: sequenceNumber = Int64(reader.readVarint())
            case 5: startDataRange = Int64(reader.readVarint())
            case 6: isInitSegment = reader.readVarint() != 0
            case 7: contentLength = Int64(reader.readVarint())
            default: reader.skipField(wireType: wireType)
            }
        }

        return SabrMediaHeader(
            itag: itag,
            videoId: videoId,
            sequenceNumber: sequenceNumber,
            isInitSegment: isInitSegment,
            contentLength: contentLength,
            startDataRange: startDataRange
        )
    }

    public static func buildAbrRequest(
        selectedItag: Int32,
        ustreamerConfigBase64: String?,
        poToken: String?,
        sequenceNumber: Int64 = 0,
        bufferedMediaTimeMs: Int64 = 0
    ) -> Data {
        let root = ProtoWriter()
        let abrState = ProtoWriter()
            .writeInt32(1, selectedItag)
            .writeInt64(2, bufferedMediaTimeMs)
            .writeInt64(3, sequenceNumber)
        root.writeMessage(1, abrState)

        if let cfg = ustreamerConfigBase64, let data = Data(base64Encoded: cfg), !data.isEmpty {
            root.writeBytes(2, data)
        }
        if let token = poToken, !token.isEmpty {
            root.writeString(3, token)
        }
        return root.data
    }

    public static func demuxParts(_ parts: [SabrPart]) -> [SabrChunk] {
        var chunks: [SabrChunk] = []
        var currentHeader: SabrMediaHeader?

        for part in parts {
            switch part.type {
            case SabrPart.typeMediaHeader:
                currentHeader = decodeMediaHeader(payload: part.payload)
            case SabrPart.typeMedia:
                chunks.append(SabrChunk(header: currentHeader, data: part.payload, isEnd: false))
            case SabrPart.typeMediaEnd:
                chunks.append(SabrChunk(header: currentHeader, data: Data(), isEnd: true))
            default:
                break
            }
        }
        return chunks
    }
}

public enum UmpReader {
    public static func parseParts(from data: Data) -> [SabrPart] {
        var parts: [SabrPart] = []
        var offset = 0

        while offset < data.count {
            let firstByte = data[offset]
            offset += 1
            var partType = Int(firstByte & 0x7F)
            var shift = 7
            if (firstByte & 0x80) != 0 {
                while shift < 32 && offset < data.count {
                    let b = data[offset]
                    offset += 1
                    partType |= Int(b & 0x7F) << shift
                    if (b & 0x80) == 0 { break }
                    shift += 7
                }
            }

            var payloadLength = 0
            shift = 0
            while offset < data.count && shift < 32 {
                let b = data[offset]
                offset += 1
                payloadLength |= Int(b & 0x7F) << shift
                if (b & 0x80) == 0 { break }
                shift += 7
            }

            guard payloadLength >= 0, offset + payloadLength <= data.count else { break }
            let payload = data.subdata(in: offset..<(offset + payloadLength))
            offset += payloadLength
            parts.append(SabrPart(type: partType, payload: payload))
        }

        return parts
    }
}

public enum SabrBootstrapFactory {
    public static func createFromRoot(root: [String: Any]) -> SabrBootstrap? {
        guard let streamingData = root["streamingData"] as? [String: Any],
              let url = streamingData["serverAbrStreamingUrl"] as? String, !url.isEmpty else {
            return nil
        }
        let ustreamer = streamingData["videoPlaybackUstreamerConfig"] as? String
        return SabrBootstrap(serverAbrStreamingUrl: url, videoPlaybackUstreamerConfig: ustreamer)
    }
}

public enum SabrClient {
    private static let umpMediaType = "application/vnd.yt-ump"

    public static func fetchMediaChunks(
        bootstrap: SabrBootstrap,
        selectedItag: Int32,
        poToken: String? = nil,
        userAgent: String? = nil
    ) async throws -> [SabrChunk] {
        guard let url = URL(string: bootstrap.serverAbrStreamingUrl) else {
            throw NSError(domain: "SabrClient", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid SABR streaming URL"])
        }

        let body = SabrProtoCodec.buildAbrRequest(
            selectedItag: selectedItag,
            ustreamerConfigBase64: bootstrap.videoPlaybackUstreamerConfig,
            poToken: poToken
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue(umpMediaType, forHTTPHeaderField: "Content-Type")
        request.setValue(umpMediaType, forHTTPHeaderField: "Accept")
        if let ua = userAgent {
            request.setValue(ua, forHTTPHeaderField: "User-Agent")
        }

        let (data, response) = try await NexaNetwork.sharedURLSession.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw NSError(domain: "SabrClient", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "SABR HTTP \(http.statusCode)"])
        }

        let parts = UmpReader.parseParts(from: data)
        return SabrProtoCodec.demuxParts(parts)
    }
}
