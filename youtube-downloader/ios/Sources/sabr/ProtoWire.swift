import Foundation

public final class ProtoWriter {
    public static let wireTypeVarint = 0
    public static let wireType64Bit = 1
    public static let wireTypeLengthDelimited = 2
    public static let wireType32Bit = 5

    private var buffer = Data()

    public init() {}

    @discardableResult
    public func writeVarint(_ value: UInt64) -> ProtoWriter {
        var v = value
        while true {
            if (v & ~0x7F) == 0 {
                buffer.append(UInt8(v & 0x7F))
                return self
            } else {
                buffer.append(UInt8((v & 0x7F) | 0x80))
                v >>= 7
            }
        }
    }

    @discardableResult
    public func writeTag(fieldNumber: Int, wireType: Int) -> ProtoWriter {
        writeVarint(UInt64((fieldNumber << 3) | wireType))
        return self
    }

    @discardableResult
    public func writeInt32(_ fieldNumber: Int, _ value: Int32) -> ProtoWriter {
        writeTag(fieldNumber: fieldNumber, wireType: Self.wireTypeVarint)
        writeVarint(UInt64(value))
        return self
    }

    @discardableResult
    public func writeInt64(_ fieldNumber: Int, _ value: Int64) -> ProtoWriter {
        writeTag(fieldNumber: fieldNumber, wireType: Self.wireTypeVarint)
        writeVarint(UInt64(value))
        return self
    }

    @discardableResult
    public func writeString(_ fieldNumber: Int, _ value: String) -> ProtoWriter {
        let bytes = Data(value.utf8)
        writeTag(fieldNumber: fieldNumber, wireType: Self.wireTypeLengthDelimited)
        writeVarint(UInt64(bytes.count))
        buffer.append(bytes)
        return self
    }

    @discardableResult
    public func writeBytes(_ fieldNumber: Int, _ value: Data) -> ProtoWriter {
        writeTag(fieldNumber: fieldNumber, wireType: Self.wireTypeLengthDelimited)
        writeVarint(UInt64(value.count))
        buffer.append(value)
        return self
    }

    @discardableResult
    public func writeMessage(_ fieldNumber: Int, _ message: ProtoWriter) -> ProtoWriter {
        let bytes = message.data
        writeTag(fieldNumber: fieldNumber, wireType: Self.wireTypeLengthDelimited)
        writeVarint(UInt64(bytes.count))
        buffer.append(bytes)
        return self
    }

    public var data: Data { buffer }
}

public final class ProtoReader {
    private let bytes: Data
    private var offset = 0

    public init(data: Data) {
        self.bytes = data
    }

    public var hasMore: Bool { offset < bytes.count }

    public func readVarint() -> UInt64 {
        var result: UInt64 = 0
        var shift = 0
        while offset < bytes.count && shift < 64 {
            let b = UInt64(bytes[offset])
            offset += 1
            result |= ((b & 0x7F) << shift)
            if (b & 0x80) == 0 { return result }
            shift += 7
        }
        return result
    }

    public func readTag() -> (fieldNumber: Int, wireType: Int)? {
        guard hasMore else { return nil }
        let tag = Int(readVarint())
        let wireType = tag & 0x07
        let fieldNumber = tag >> 3
        return (fieldNumber, wireType)
    }

    public func readBytes() -> Data {
        let length = Int(readVarint())
        let end = min(offset + length, bytes.count)
        let sub = bytes.subdata(in: offset..<end)
        offset = end
        return sub
    }

    public func readString() -> String {
        return String(data: readBytes(), encoding: .utf8) ?? ""
    }

    public func skipField(wireType: Int) {
        switch wireType {
        case ProtoWriter.wireTypeVarint:
            _ = readVarint()
        case ProtoWriter.wireType64Bit:
            offset = min(offset + 8, bytes.count)
        case ProtoWriter.wireTypeLengthDelimited:
            let len = Int(readVarint())
            offset = min(offset + len, bytes.count)
        case ProtoWriter.wireType32Bit:
            offset = min(offset + 4, bytes.count)
        default:
            offset = bytes.count
        }
    }
}
