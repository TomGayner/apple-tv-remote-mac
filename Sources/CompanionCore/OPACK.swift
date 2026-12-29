import Foundation

/// A value in Apple's OPACK serialisation format.
///
/// The layout follows pyatv's documentation, with two details taken from comparing against macOS's own
/// encoder: integers are signed (so 128 needs two bytes), and -1 has its own one-byte form.
public indirect enum OPACK: Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case data(Data)
    case uuid(UUID)
    case array([OPACK])
    case dictionary([Pair])

    public struct Pair: Hashable, Sendable {
        public let key: OPACK
        public let value: OPACK
        public init(_ key: OPACK, _ value: OPACK) { self.key = key; self.value = value }
    }

    public enum DecodingError: Error, Equatable { case truncated, unsupportedTag(UInt8), badReference, badString, tooDeep }
}

// MARK: Convenience

extension OPACK: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByFloatLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int64) { self = .int(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(arrayLiteral elements: OPACK...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (OPACK, OPACK)...) { self = .dictionary(elements.map { Pair($0.0, $0.1) }) }
}

public extension OPACK {
    subscript(key: String) -> OPACK? {
        guard case .dictionary(let pairs) = self else { return nil }
        return pairs.first { $0.key == .string(key) }?.value
    }
    var intValue: Int64? {
        switch self {
        case .int(let value): value
        case .double(let value): Int64(exactly: value.rounded())
        default: nil
        }
    }
    var doubleValue: Double? {
        switch self {
        case .double(let value): value
        case .int(let value): Double(value)
        default: nil
        }
    }
    var stringValue: String? { if case .string(let value) = self { value } else { nil } }
    var dataValue: Data? { if case .data(let value) = self { value } else { nil } }
}

// MARK: Encoding

public extension OPACK {
    func encoded() -> Data {
        var seen: [Data: Int] = [:]
        return encode(&seen)
    }

    private func encode(_ seen: inout [Data: Int]) -> Data {
        let bytes: Data
        switch self {
        case .null: return Data([0x04])
        case .bool(let value): return Data([value ? 0x01 : 0x02])
        case .array(let items):
            var out = Data([0xD0 + UInt8(min(items.count, 15))])
            for item in items { out += item.encode(&seen) }
            if items.count >= 15 { out.append(0x03) }
            return out
        case .dictionary(let pairs):
            var out = Data([0xE0 + UInt8(min(pairs.count, 15))])
            for pair in pairs {
                out += pair.key.encode(&seen)
                out += pair.value.encode(&seen)
            }
            if pairs.count >= 15 { out.append(0x03) }
            return out
        case .int(let value): bytes = Self.encodeInt(value)
        case .double(let value): bytes = Data([0x36]) + Self.littleEndian(value.bitPattern, 8)
        case .uuid(let value): bytes = Data([0x05]) + withUnsafeBytes(of: value.uuid) { Data($0) }
        case .string(let value):
            let utf8 = Data(value.utf8)
            switch utf8.count {
            case ...0x20: bytes = Data([0x40 + UInt8(utf8.count)]) + utf8
            case ...0xFF: bytes = Data([0x61]) + Self.littleEndian(UInt64(utf8.count), 1) + utf8
            case ...0xFFFF: bytes = Data([0x62]) + Self.littleEndian(UInt64(utf8.count), 2) + utf8
            case ...0xFFFFFF: bytes = Data([0x63]) + Self.littleEndian(UInt64(utf8.count), 3) + utf8
            default: bytes = Data([0x64]) + Self.littleEndian(UInt64(utf8.count), 4) + utf8
            }
        case .data(let value):
            switch value.count {
            case ...0x20: bytes = Data([0x70 + UInt8(value.count)]) + value
            case ...0xFF: bytes = Data([0x91]) + Self.littleEndian(UInt64(value.count), 1) + value
            case ...0xFFFF: bytes = Data([0x92]) + Self.littleEndian(UInt64(value.count), 2) + value
            default: bytes = Data([0x93]) + Self.littleEndian(UInt64(value.count), 4) + value
            }
        }
        // A repeated value is written once, then referred to by its position. One-byte values are never shared.
        guard bytes.count > 1 else { return bytes }
        guard let index = seen[bytes] else {
            seen[bytes] = seen.count
            return bytes
        }
        switch index {
        case ...0x20: return Data([0xA0 + UInt8(index)])
        case ...0xFF: return Data([0xC1]) + Self.littleEndian(UInt64(index), 1)
        case ...0xFFFF: return Data([0xC2]) + Self.littleEndian(UInt64(index), 2)
        default: return bytes
        }
    }

    private static func encodeInt(_ value: Int64) -> Data {
        let bits = UInt64(bitPattern: value)
        switch value {
        case -1: return Data([0x07])
        case 0...39: return Data([UInt8(value) + 8])
        case Int64(Int8.min)...Int64(Int8.max): return Data([0x30]) + littleEndian(bits, 1)
        case Int64(Int16.min)...Int64(Int16.max): return Data([0x31]) + littleEndian(bits, 2)
        case Int64(Int32.min)...Int64(Int32.max): return Data([0x32]) + littleEndian(bits, 4)
        default: return Data([0x33]) + littleEndian(bits, 8)
        }
    }

    private static func littleEndian(_ value: UInt64, _ count: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * UInt64($0))) })
    }
}

// MARK: Decoding

/// The distinct values read so far, in order. The set keeps lookups quick however many there are.
private struct SeenValues {
    private(set) var list: [OPACK] = []
    private var known: Set<OPACK> = []

    mutating func add(_ value: OPACK) {
        // NaN never equals itself, so in the set every one would collide with all the others.
        if case .double(let number) = value, number.isNaN { list.append(value) } else if known.insert(value).inserted { list.append(value) }
    }
}

public extension OPACK {
    init(decoding data: Data) throws {
        var reader = ByteReader(data)
        var seen = SeenValues()
        do { self = try Self.decode(&reader, &seen, depth: 0) } catch is ByteReader.OutOfData { throw DecodingError.truncated }
    }

    private static func decode(_ reader: inout ByteReader, _ seen: inout SeenValues, depth: Int) throws -> OPACK {
        guard depth < 32 else { throw DecodingError.tooDeep }
        let tag = try reader.byte()
        let value: OPACK
        switch tag {
        case 0x01: return .bool(true)
        case 0x02: return .bool(false)
        case 0x04: return .null
        case 0x07: return .int(-1)
        case 0x08...0x2F: return .int(Int64(tag) - 8)
        case 0x05:
            let b = [UInt8](try reader.take(16))
            value = .uuid(UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                                      b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15])))
        case 0x06: value = .double(Double(bitPattern: try reader.littleEndian(8)))
        case 0x30: value = .int(Int64(Int8(truncatingIfNeeded: try reader.littleEndian(1))))
        case 0x31: value = .int(Int64(Int16(truncatingIfNeeded: try reader.littleEndian(2))))
        case 0x32: value = .int(Int64(Int32(truncatingIfNeeded: try reader.littleEndian(4))))
        case 0x33: value = .int(Int64(bitPattern: try reader.littleEndian(8)))
        case 0x35: value = .double(Double(Float(bitPattern: UInt32(try reader.littleEndian(4)))))
        case 0x36: value = .double(Double(bitPattern: try reader.littleEndian(8)))
        case 0x40...0x60: value = try string(reader.take(Int(tag) - 0x40))
        case 0x61...0x64: value = try string(reader.take(reader.length(Int(tag) - 0x60)))
        case 0x70...0x90: value = .data(try reader.take(Int(tag) - 0x70))
        case 0x91...0x94: value = .data(try reader.take(reader.length(1 << (Int(tag) - 0x91))))
        case 0xA0...0xC0: return try reference(Int(tag) - 0xA0, seen.list)
        case 0xC1, 0xC2: return try reference(reader.length(Int(tag) - 0xC0), seen.list)
        case 0xD0...0xDF:
            var items: [OPACK] = []
            try repeatItems(tag, &reader) { items.append(try decode(&$0, &seen, depth: depth + 1)) }
            return .array(items)
        case 0xE0...0xEF:
            var pairs: [Pair] = []
            try repeatItems(tag, &reader) {
                let key = try decode(&$0, &seen, depth: depth + 1)
                pairs.append(Pair(key, try decode(&$0, &seen, depth: depth + 1)))
            }
            return .dictionary(pairs)
        default: throw DecodingError.unsupportedTag(tag)
        }
        switch value {
        case .string(""), .data(Data()), .int(-1...39): break // one-byte values are never shared
        default: seen.add(value)
        }
        return value
    }

    private static func repeatItems(_ tag: UInt8, _ reader: inout ByteReader, _ body: (inout ByteReader) throws -> Void) throws {
        let count = tag & 0x0F
        if count < 15 {
            for _ in 0..<count { try body(&reader) }
        } else {
            while try reader.peek() != 0x03 { try body(&reader) }
            _ = try reader.byte()
        }
    }

    private static func reference(_ index: Int, _ seen: [OPACK]) throws -> OPACK {
        guard seen.indices.contains(index) else { throw DecodingError.badReference }
        return seen[index]
    }

    private static func string(_ data: Data) throws -> OPACK {
        guard let text = String(data: data, encoding: .utf8) else { throw DecodingError.badString }
        return .string(text)
    }
}
