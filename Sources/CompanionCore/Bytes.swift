import Foundation

public extension Data {
    /// Parses hexadecimal text, ignoring whitespace. Returns nil for malformed input.
    init?(hex: String) {
        let digits = hex.filter { !$0.isWhitespace }.map { $0.hexDigitValue }
        guard digits.count % 2 == 0, !digits.contains(nil) else { return nil }
        self.init(stride(from: 0, to: digits.count, by: 2).map { UInt8(digits[$0]! << 4 | digits[$0 + 1]!) })
    }

    var hexString: String { map { String(format: "%02x", $0) }.joined() }

    static func random(_ count: Int) -> Data {
        var rng = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &rng) })
    }

    internal var droppingLeadingZeros: Data { Data(drop { $0 == 0 }) }
}

/// A bounds-checked forward reader. Everything it reads came off the network, so nothing may trap.
struct ByteReader {
    struct OutOfData: Error {}
    private let bytes: [UInt8]
    private(set) var offset = 0

    init(_ data: Data) { bytes = [UInt8](data) }

    var isAtEnd: Bool { offset >= bytes.count }

    func peek() throws -> UInt8 {
        guard offset < bytes.count else { throw OutOfData() }
        return bytes[offset]
    }

    mutating func byte() throws -> UInt8 {
        let value = try peek()
        offset += 1
        return value
    }

    mutating func take(_ count: Int) throws -> Data {
        guard count >= 0, count <= bytes.count - offset else { throw OutOfData() }
        defer { offset += count }
        return Data(bytes[offset..<offset + count])
    }

    mutating func littleEndian(_ count: Int) throws -> UInt64 {
        try take(count).reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }

    mutating func length(_ count: Int) throws -> Int {
        guard let value = Int(exactly: try littleEndian(count)) else { throw OutOfData() }
        return value
    }
}
