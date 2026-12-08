import Foundation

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
