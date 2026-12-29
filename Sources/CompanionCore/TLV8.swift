import Foundation

/// HomeKit's type-length-value format. Values over 255 bytes are split over consecutive entries.
public struct TLV8: Equatable, Sendable {
    public enum Tag: UInt8, Sendable {
        case method = 0x00, identifier = 0x01, salt = 0x02, publicKey = 0x03, proof = 0x04
        case encryptedData = 0x05, state = 0x06, error = 0x07, retryDelay = 0x08, signature = 0x0A, name = 0x11
    }

    public private(set) var items: [(tag: UInt8, value: Data)] = []

    public init(_ items: KeyValuePairs<Tag, Data>) { self.items = items.map { ($0.key.rawValue, $0.value) } }

    public init(decoding data: Data) throws {
        var reader = ByteReader(data)
        while !reader.isAtEnd {
            let tag = try reader.byte()
            let value = try reader.take(Int(reader.byte()))
            if let index = items.firstIndex(where: { $0.tag == tag }) { items[index].value += value } else { items.append((tag, value)) }
        }
    }

    public subscript(tag: Tag) -> Data? { items.first { $0.tag == tag.rawValue }?.value }

    public mutating func append(_ tag: Tag, _ value: Data) { items.append((tag.rawValue, value)) }

    public func encoded() -> Data {
        var out = Data()
        for (tag, value) in items {
            var rest = value[...]
            repeat {
                let chunk = rest.prefix(255)
                out.append(contentsOf: [tag, UInt8(chunk.count)])
                out += chunk
                rest = rest.dropFirst(255)
            } while !rest.isEmpty
        }
        return out
    }

    public static func == (a: TLV8, b: TLV8) -> Bool { a.encoded() == b.encoded() }
}
