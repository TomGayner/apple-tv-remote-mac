import CryptoKit
import Foundation

public enum FrameType: UInt8, Sendable {
    case noOp = 1, pairSetupStart = 3, pairSetupNext = 4, pairVerifyStart = 5, pairVerifyNext = 6
    case unencryptedOPACK = 7, encryptedOPACK = 8, privateOPACK = 9
}

public struct Frame: Equatable, Sendable {
    public var type: UInt8
    public var payload: Data
    public init(type: UInt8, payload: Data) { self.type = type; self.payload = payload }
    public init(_ type: FrameType, _ payload: Data) { self.init(type: type.rawValue, payload: payload) }
}

/// Splits the byte stream into frames (one type byte, a three-byte length, then the payload) and handles encryption.
public struct FrameCodec: Sendable {
    public struct TooLarge: Error {}
    private static let tagLength = 16
    private static let maximumPayload = 4 << 20
    /// Until the Apple TV has proved who it is, only short pairing messages are expected.
    private static let maximumPayloadBeforeSignIn = 64 << 10

    private var buffer = Data()
    private var outgoing: (key: SymmetricKey, counter: UInt64)?
    private var incoming: (key: SymmetricKey, counter: UInt64)?

    public init() {}

    public var isEncrypted: Bool { incoming != nil }

    public mutating func enableEncryption(outgoingKey: Data, incomingKey: Data) {
        outgoing = (SymmetricKey(data: outgoingKey), 0)
        incoming = (SymmetricKey(data: incomingKey), 0)
    }

    public mutating func encode(_ frame: Frame) throws -> Data {
        let encrypts = outgoing != nil && !frame.payload.isEmpty
        let length = frame.payload.count + (encrypts ? Self.tagLength : 0)
        let header = Data([frame.type, UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)])
        guard encrypts, let (key, counter) = outgoing else { return header + frame.payload }
        outgoing?.counter += 1
        let box = try ChaChaPoly.seal(frame.payload, using: key, nonce: Self.nonce(counter), authenticating: header)
        return header + box.ciphertext + box.tag
    }

    public mutating func append(_ data: Data) { buffer += data }

    /// The next complete frame, or nil if more bytes are needed.
    public mutating func next() throws -> Frame? {
        guard buffer.count >= 4 else { return nil }
        let header = Data(buffer.prefix(4))
        let length = Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
        guard length <= (isEncrypted ? Self.maximumPayload : Self.maximumPayloadBeforeSignIn) else { throw TooLarge() }
        guard buffer.count >= 4 + length else { return nil }
        let payload = Data(buffer.dropFirst(4).prefix(length))
        buffer = Data(buffer.dropFirst(4 + length))
        guard let (key, counter) = incoming, !payload.isEmpty else { return Frame(type: header[0], payload: payload) }
        guard payload.count >= Self.tagLength else { throw CompanionError.badResponse }
        incoming?.counter += 1
        let box = try ChaChaPoly.SealedBox(nonce: Self.nonce(counter), ciphertext: payload.dropLast(Self.tagLength), tag: payload.suffix(Self.tagLength))
        return Frame(type: header[0], payload: try ChaChaPoly.open(box, using: key, authenticating: header))
    }

    /// The message counter as a 12-byte little-endian number.
    private static func nonce(_ counter: UInt64) throws -> ChaChaPoly.Nonce {
        try .init(data: withUnsafeBytes(of: counter.littleEndian) { Data($0) } + Data(count: 4))
    }
}
