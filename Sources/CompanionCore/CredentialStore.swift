import Foundation
import Security

public protocol CredentialStore: Sendable {
    func load(device: String) throws -> PairingCredentials?
    func save(_ credentials: PairingCredentials, device: String) throws
    func delete(device: String) throws
}

/// Keeps each Apple TV's pairing in the login Keychain.
public struct KeychainStore: CredentialStore {
    public struct Failure: Error, Equatable { public let status: OSStatus }
    private let service: String

    /// The name is from before the app was called TellyDesk. Changing it would lose existing pairings.
    public init(service: String = "Apple TV Remote pairing") { self.service = service }

    private func query(_ device: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: device]
    }

    public func load(device: String) throws -> PairingCredentials? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query(device).merging([kSecReturnData: true]) { $1 } as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw Failure(status: status) }
        return try? JSONDecoder().decode(PairingCredentials.self, from: data)
    }

    public func save(_ credentials: PairingCredentials, device: String) throws {
        let data = try JSONEncoder().encode(credentials)
        var status = SecItemUpdate(query(device) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(device).merging([kSecValueData: data]) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    public func delete(device: String) throws {
        let status = SecItemDelete(query(device) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
