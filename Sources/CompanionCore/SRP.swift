import CryptoKit
import Foundation

/// SRP-6a as used by HomeKit pairing: the 3072-bit RFC 5054 group with SHA-512.
///
/// HomeKit pads numbers with zeros in some hashes and strips them in others. Getting that wrong fails only
/// about once in every hundred pairings, so each case is spelled out below. The rules match Apple's HomeKitADK.
enum SRP {
    static let group = Modulus(bigEndian: Data(hex: """
        FFFFFFFF FFFFFFFF C90FDAA2 2168C234 C4C6628B 80DC1CD1 29024E08 8A67CC74 020BBEA6 3B139B22 514A0879 8E3404DD
        EF9519B3 CD3A431B 302B0A6D F25F1437 4FE1356D 6D51C245 E485B576 625E7EC6 F44C42E9 A637ED6B 0BFF5CB6 F406B7ED
        EE386BFB 5A899FA5 AE9F2411 7C4B1FE6 49286651 ECE45B3D C2007CB8 A163BF05 98DA4836 1C55D39A 69163FA8 FD24CF5F
        83655D23 DCA3AD96 1C62F356 208552BB 9ED52907 7096966D 670C354E 4ABC9804 F1746C08 CA18217C 32905E46 2E36CE3B
        E39E772C 180E8603 9B2783A2 EC07A28F B5C55DF0 6F4C52C9 DE2BCBF6 95581718 3995497C EA956AE5 15D22618 98FA0510
        15728E5A 8AAAC42D AD33170D 04507A33 A85521AB DF1CBA64 ECFB8504 58DBEF0A 8AEA7157 5D060C7D B3970F85 A6E1E4C7
        ABF5AE8C DB0933D7 1E8C94E0 4A25619D CEE3D226 1AD2EE6B F12FFA06 D98A0864 D8760273 3EC86A64 521F2B18 177B200C
        BBE11757 7A615D6C 770988C0 BAD946E2 08E24FA0 74E5AB31 43DB5BFC E0FD108E 4B82D120 A93AD2CA FFFFFFFF FFFFFFFF
        """)!)
    static let generator = group.number(Data([5]))

    static func hash(_ parts: Data...) -> Data {
        var sha = SHA512()
        parts.forEach { sha.update(data: $0) }
        return Data(sha.finalize())
    }

    static let k = group.number(hash(modulusBytes, group.data(generator)))
    private static let modulusBytes = group.bigEndian

    static func x(username: String, password: String, salt: Data) -> Data {
        hash(salt, hash(Data("\(username):\(password)".utf8)))
    }

    /// Both public keys padded.
    static func u(clientPublic: Data, serverPublic: Data) -> Data { hash(clientPublic, serverPublic) }

    /// The shared secret stripped of leading zeros.
    static func sessionKey(_ secret: Modulus.Number) -> Data { hash(group.data(secret).droppingLeadingZeros) }

    /// Both public keys stripped of leading zeros.
    static func clientProof(username: String, salt: Data, clientPublic: Data, serverPublic: Data, sessionKey: Data) -> Data {
        let groupHash = Data(zip(hash(modulusBytes), hash(Data([5]))).map { $0 ^ $1 })
        return hash(groupHash, hash(Data(username.utf8)), salt, clientPublic.droppingLeadingZeros,
                    serverPublic.droppingLeadingZeros, sessionKey)
    }

    /// The public key padded.
    static func serverProof(clientPublic: Data, clientProof: Data, sessionKey: Data) -> Data {
        hash(clientPublic, clientProof, sessionKey)
    }
}

public struct SRPClient {
    public struct InvalidServerKey: Error {}

    public let publicKey: Data
    public let proof: Data
    public let sessionKey: Data
    let sharedSecret: Data

    public init(username: String = "Pair-Setup", password: String, salt: Data, serverPublicKey: Data,
                privateKey: Data = .random(32)) throws {
        let group = SRP.group
        guard serverPublicKey.count <= group.count * 8 else { throw InvalidServerKey() }
        let B = group.number(serverPublicKey)
        guard B.contains(where: { $0 != 0 }) else { throw InvalidServerKey() }
        let paddedB = group.data(B)

        publicKey = group.data(group.power(SRP.generator, privateKey))
        let x = SRP.x(username: username, password: password, salt: salt)
        let u = SRP.u(clientPublic: publicKey, serverPublic: paddedB)
        // S = (B - k·gˣ)^(a + u·x), written as base^a · (base^u)^x to avoid big exponents.
        let base = group.subtract(B, group.multiply(SRP.k, group.power(SRP.generator, x)))
        let secret = group.multiply(group.power(base, privateKey), group.power(group.power(base, u), x))
        sharedSecret = group.data(secret)
        sessionKey = SRP.sessionKey(secret)
        proof = SRP.clientProof(username: username, salt: salt, clientPublic: publicKey, serverPublic: paddedB, sessionKey: sessionKey)
    }

    public func verify(serverProof: Data) -> Bool {
        serverProof == SRP.serverProof(clientPublic: publicKey, clientProof: proof, sessionKey: sessionKey)
    }
}

/// The Apple TV's half of SRP. Only the tests and the pretend Apple TV use it.
public struct SRPServer {
    public let salt: Data
    public let publicKey: Data
    let verifier: Data
    private let username: String
    private let privateKey: Data

    public init(username: String = "Pair-Setup", password: String, salt: Data = .random(16), privateKey: Data = .random(32)) {
        let group = SRP.group
        let v = group.power(SRP.generator, SRP.x(username: username, password: password, salt: salt))
        verifier = group.data(v)
        publicKey = group.data(group.add(group.multiply(SRP.k, v), group.power(SRP.generator, privateKey)))
        self.username = username
        self.salt = salt
        self.privateKey = privateKey
    }

    /// Returns the session key and the server's proof, or nil if the client had the wrong password.
    public func finish(clientPublicKey: Data, clientProof: Data) -> (sessionKey: Data, proof: Data)? {
        let group = SRP.group
        guard clientPublicKey.count <= group.count * 8 else { return nil }
        let A = group.number(clientPublicKey)
        guard A.contains(where: { $0 != 0 }) else { return nil }
        let padded = group.data(A)
        let u = SRP.u(clientPublic: padded, serverPublic: publicKey)
        let secret = group.power(group.multiply(A, group.power(group.number(verifier), u)), privateKey)
        let key = SRP.sessionKey(secret)
        guard clientProof == SRP.clientProof(username: username, salt: salt, clientPublic: padded, serverPublic: publicKey, sessionKey: key)
        else { return nil }
        return (key, SRP.serverProof(clientPublic: padded, clientProof: clientProof, sessionKey: key))
    }
}
