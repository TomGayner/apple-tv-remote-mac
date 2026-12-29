import CryptoKit
import Foundation

/// What we keep after pairing. `privateKey` is a secret, so this lives only in the Keychain and is never logged.
public struct PairingCredentials: Codable, Equatable, Sendable {
    public var clientID: String
    public var privateKey: Data
    public var deviceID: Data
    public var devicePublicKey: Data

    public init(clientID: String, privateKey: Data, deviceID: Data, devicePublicKey: Data) {
        self.clientID = clientID
        self.privateKey = privateKey
        self.deviceID = deviceID
        self.devicePublicKey = devicePublicKey
    }
}

extension PairingCredentials: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "PairingCredentials(hidden)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// The HomeKit key names used while pairing. Both ends of the conversation use these.
public enum HAPCrypto {
    public static func derive(_ secret: Data, salt: String, info: String) -> Data {
        HKDF<SHA512>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: Data(salt.utf8), info: Data(info.utf8),
                               outputByteCount: 32).withUnsafeBytes { Data($0) }
    }

    public static func seal(_ message: Data, key: Data, nonce: String) throws -> Data {
        let box = try ChaChaPoly.seal(message, using: SymmetricKey(data: key), nonce: self.nonce(nonce))
        return box.ciphertext + box.tag
    }

    public static func open(_ sealed: Data, key: Data, nonce: String) throws -> Data {
        guard sealed.count >= 16 else { throw CompanionError.badResponse }
        let box = try ChaChaPoly.SealedBox(nonce: self.nonce(nonce), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        return try ChaChaPoly.open(box, using: SymmetricKey(data: key))
    }

    /// Names are eight characters, preceded by four zero bytes.
    private static func nonce(_ name: String) throws -> ChaChaPoly.Nonce { try .init(data: Data(count: 4) + Data(name.utf8)) }

    public static func setupKey(_ session: Data) -> Data {
        derive(session, salt: "Pair-Setup-Encrypt-Salt", info: "Pair-Setup-Encrypt-Info")
    }
    public static func controllerSignKey(_ session: Data) -> Data {
        derive(session, salt: "Pair-Setup-Controller-Sign-Salt", info: "Pair-Setup-Controller-Sign-Info")
    }
    public static func accessorySignKey(_ session: Data) -> Data {
        derive(session, salt: "Pair-Setup-Accessory-Sign-Salt", info: "Pair-Setup-Accessory-Sign-Info")
    }
    public static func verifyKey(_ shared: Data) -> Data {
        derive(shared, salt: "Pair-Verify-Encrypt-Salt", info: "Pair-Verify-Encrypt-Info")
    }
    public static func clientTrafficKey(_ shared: Data) -> Data { derive(shared, salt: "", info: "ClientEncrypt-main") }
    public static func serverTrafficKey(_ shared: Data) -> Data { derive(shared, salt: "", info: "ServerEncrypt-main") }
}

/// Reads a pairing reply, turning any error the Apple TV reports into one of ours.
func pairingReply(_ message: OPACK, expecting state: UInt8) throws -> TLV8 {
    guard let data = message["_pd"]?.dataValue else { throw CompanionError.badResponse }
    let tlv = try TLV8(decoding: data)
    if let code = tlv[.error]?.first {
        switch code {
        case 2: throw CompanionError.authenticationFailed
        case 3:
            let delay = tlv[.retryDelay].map { $0.prefix(4).reversed().reduce(0) { $0 << 8 | Int($1) } }
            throw CompanionError.tryLater(seconds: delay)
        case 4: throw CompanionError.tooManyRemotes
        case 5: throw CompanionError.tryLater(seconds: nil)
        default: throw CompanionError.pairingRefused(code: Int(code))
        }
    }
    guard tlv[.state] == Data([state]) else { throw CompanionError.badResponse }
    return tlv
}

/// First-time pairing with the PIN on the TV screen (HomeKit "pair-setup", messages M1 to M6).
struct PairSetup {
    static let start = TLV8([.method: Data([0]), .state: Data([1])])

    private let salt: Data
    private let serverPublicKey: Data
    private var srp: SRPClient?
    private let signingKey = Curve25519.Signing.PrivateKey()
    private let clientID: String

    init(reply: TLV8, clientID: String = UUID().uuidString) throws {
        guard let salt = reply[.salt], let key = reply[.publicKey] else { throw CompanionError.badResponse }
        self.salt = salt
        serverPublicKey = key
        self.clientID = clientID
    }

    mutating func proof(pin: String) throws -> TLV8 {
        let srp = try SRPClient(password: pin, salt: salt, serverPublicKey: serverPublicKey)
        self.srp = srp
        return TLV8([.state: Data([3]), .publicKey: srp.publicKey, .proof: srp.proof])
    }

    func identity(reply: TLV8, displayName: String) throws -> TLV8 {
        guard let srp, let proof = reply[.proof], srp.verify(serverProof: proof) else { throw CompanionError.authenticationFailed }
        let id = Data(clientID.utf8)
        let publicKey = signingKey.publicKey.rawRepresentation
        let signature = try signingKey.signature(for: HAPCrypto.controllerSignKey(srp.sessionKey) + id + publicKey)
        let inner = TLV8([.identifier: id, .publicKey: publicKey, .signature: signature,
                          .name: OPACK.dictionary([.init("name", .string(displayName))]).encoded()])
        let sealed = try HAPCrypto.seal(inner.encoded(), key: HAPCrypto.setupKey(srp.sessionKey), nonce: "PS-Msg05")
        return TLV8([.state: Data([5]), .encryptedData: sealed])
    }

    func finish(reply: TLV8) throws -> PairingCredentials {
        guard let srp, let sealed = reply[.encryptedData] else { throw CompanionError.badResponse }
        let inner = try TLV8(decoding: HAPCrypto.open(sealed, key: HAPCrypto.setupKey(srp.sessionKey), nonce: "PS-Msg06"))
        guard let id = inner[.identifier], let key = inner[.publicKey], let signature = inner[.signature] else { throw CompanionError.badResponse }
        guard try Curve25519.Signing.PublicKey(rawRepresentation: key)
            .isValidSignature(signature, for: HAPCrypto.accessorySignKey(srp.sessionKey) + id + key) else { throw CompanionError.badSignature }
        return PairingCredentials(clientID: clientID, privateKey: signingKey.rawRepresentation, deviceID: id, devicePublicKey: key)
    }
}

/// Proves both ends are who they were when paired, and agrees fresh encryption keys ("pair-verify").
struct PairVerify {
    private let credentials: PairingCredentials
    private let ephemeral = Curve25519.KeyAgreement.PrivateKey()

    init(credentials: PairingCredentials) { self.credentials = credentials }

    var start: TLV8 { TLV8([.state: Data([1]), .publicKey: ephemeral.publicKey.rawRepresentation]) }

    func respond(to reply: TLV8) throws -> (message: TLV8, outgoingKey: Data, incomingKey: Data) {
        guard let serverKey = reply[.publicKey], let sealed = reply[.encryptedData] else { throw CompanionError.badResponse }
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: serverKey)).withUnsafeBytes { Data($0) }
        let key = HAPCrypto.verifyKey(shared)
        let inner = try TLV8(decoding: HAPCrypto.open(sealed, key: key, nonce: "PV-Msg02"))
        let ourKey = ephemeral.publicKey.rawRepresentation
        guard let id = inner[.identifier], let signature = inner[.signature] else { throw CompanionError.badResponse }
        guard id == credentials.deviceID,
              try Curve25519.Signing.PublicKey(rawRepresentation: credentials.devicePublicKey)
                .isValidSignature(signature, for: serverKey + id + ourKey) else { throw CompanionError.badSignature }

        let clientID = Data(credentials.clientID.utf8)
        let ours = try Curve25519.Signing.PrivateKey(rawRepresentation: credentials.privateKey)
            .signature(for: ourKey + clientID + serverKey)
        let answer = try HAPCrypto.seal(TLV8([.identifier: clientID, .signature: ours]).encoded(), key: key, nonce: "PV-Msg03")
        return (TLV8([.state: Data([3]), .encryptedData: answer]),
                HAPCrypto.clientTrafficKey(shared), HAPCrypto.serverTrafficKey(shared))
    }
}
