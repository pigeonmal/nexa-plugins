import Foundation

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
