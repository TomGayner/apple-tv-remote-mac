import Foundation

public enum CompanionError: Error, Equatable, Sendable {
    /// While pairing this means the wrong PIN. Later it means the Apple TV no longer recognises this Mac.
    case authenticationFailed
    case tryLater(seconds: Int?)
    case tooManyRemotes
    case pairingRefused(code: Int)
    case badSignature
    case badResponse
    case timedOut
    case closed
    case notConnected
    case commandFailed(String)
    case network(String)
    case localNetworkDenied
}
