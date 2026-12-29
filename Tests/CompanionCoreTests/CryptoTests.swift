import Foundation
import Testing
@testable import CompanionCore

@Suite struct SRPTests {
    typealias V = SRPVectors

    @Test func clientMatchesHomeKitVectors() throws {
        let client = try SRPClient(username: "alice", password: "password123", salt: V.salt, serverPublicKey: V.serverPublic, privateKey: V.a)
        #expect(client.publicKey == V.clientPublic)
        #expect(SRP.u(clientPublic: V.clientPublic, serverPublic: V.serverPublic) == V.u)
        #expect(client.sharedSecret == V.secret)
        #expect(client.sessionKey == V.sessionKey)
        #expect(client.proof == V.clientProof)
        #expect(client.verify(serverProof: V.serverProof))
        #expect(!client.verify(serverProof: V.clientProof))
    }

    @Test func serverMatchesHomeKitVectors() throws {
        let server = SRPServer(username: "alice", password: "password123", salt: V.salt, privateKey: V.b)
        #expect(server.verifier == V.verifier)
        #expect(server.publicKey == V.serverPublic)
        let result = try #require(server.finish(clientPublicKey: V.clientPublic, clientProof: V.clientProof))
        #expect(result.sessionKey == V.sessionKey)
        #expect(result.proof == V.serverProof)
    }

    @Test func wrongPINIsRefused() throws {
        let server = SRPServer(password: "1234")
        let client = try SRPClient(password: "1235", salt: server.salt, serverPublicKey: server.publicKey)
        #expect(server.finish(clientPublicKey: client.publicKey, clientProof: client.proof) == nil)
    }

    @Test func rejectsZeroServerKey() {
        for key in [Data(count: 384), SRP.group.bigEndian, Data(repeating: 1, count: 385)] {
            #expect(throws: SRPClient.InvalidServerKey.self) { try SRPClient(password: "1234", salt: Data(count: 16), serverPublicKey: key) }
        }
    }
}

@Suite struct ModulusTests {
    /// Compares against ordinary 128-bit arithmetic with a 64-bit prime.
    @Test func smallModulus() {
        let p: UInt64 = 18_446_744_073_709_551_557
        let modulus = Modulus(bigEndian: Data(hex: "ffffffffffffffc5")!)
        for _ in 0..<500 {
            let a = UInt64.random(in: 0..<p), b = Bool.random() ? 0 : UInt64.random(in: 0..<p)
            let product = a.multipliedFullWidth(by: b)
            #expect(modulus.multiply([a], [b]) == [p.dividingFullWidth(product).remainder])
            #expect(modulus.add([a], [b]) == [a >= p - b ? a - (p - b) : a + b])
            #expect(modulus.subtract([a], [b]) == [a >= b ? a - b : p - (b - a)])
        }
        #expect(modulus.power([2], Data([64])) == [59]) // 2⁶⁴ - p
        #expect(modulus.power([12345], Data(hex: "ffffffffffffffc4")!) == [1]) // Fermat
        #expect(modulus.power([7], Data()) == [1])
    }
}

@Suite struct KeyTests {
    @Test func derivation() {
        // Same inputs through a hand-written HKDF (RFC 5869) with SHA-512 and an empty salt, as traffic keys use.
        let secret = Data(repeating: 0x0B, count: 32)
        #expect(HAPCrypto.clientTrafficKey(secret) == manualHKDF(secret, salt: Data(), info: Data("ClientEncrypt-main".utf8)))
        #expect(HAPCrypto.setupKey(secret) == manualHKDF(secret, salt: Data("Pair-Setup-Encrypt-Salt".utf8), info: Data("Pair-Setup-Encrypt-Info".utf8)))
        #expect(HAPCrypto.clientTrafficKey(secret) != HAPCrypto.serverTrafficKey(secret))
    }

    @Test func sealing() throws {
        let key = Data.random(32)
        let sealed = try HAPCrypto.seal(Data("secret".utf8), key: key, nonce: "PS-Msg05")
        #expect(try HAPCrypto.open(sealed, key: key, nonce: "PS-Msg05") == Data("secret".utf8))
        #expect(throws: (any Error).self) { try HAPCrypto.open(sealed, key: key, nonce: "PS-Msg06") }
        #expect(throws: (any Error).self) { try HAPCrypto.open(Data(count: 3), key: key, nonce: "PS-Msg05") }
    }

    @Test func credentialsDoNotPrintSecrets() {
        let credentials = PairingCredentials(clientID: "visible-id", privateKey: Data("topsecret".utf8), deviceID: Data(), devicePublicKey: Data())
        var dumped = ""
        dump(credentials, to: &dumped)
        for text in ["\(credentials)", String(reflecting: credentials), dumped] { #expect(!text.contains("visible-id") && !text.contains("9 bytes")) }
    }
}

import CryptoKit

private func manualHKDF(_ secret: Data, salt: Data, info: Data) -> Data {
    func hmac(_ key: Data, _ message: Data) -> Data { Data(HMAC<SHA512>.authenticationCode(for: message, using: SymmetricKey(data: key))) }
    return hmac(hmac(salt.isEmpty ? Data(count: 64) : salt, secret), info + Data([1])).prefix(32)
}
