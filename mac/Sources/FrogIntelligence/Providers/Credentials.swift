public import Foundation
import Security
import Synchronization

/// Where provider API keys are kept: the login Keychain in the app, memory in tests.
public protocol CredentialStore: Sendable {
    func read(_ providerID: UUID) throws -> String?
    func save(_ key: String, for providerID: UUID) throws
    func delete(_ providerID: UUID) throws
}

public enum Credentials {
    /// A key as providers accept it: printable ASCII without spaces, at most 8 KB. Trimmed.
    public static func validated(_ key: String) throws -> String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 8_192,
              trimmed.unicodeScalars.allSatisfy({ $0.value >= 33 && $0.value <= 126 }) else {
            throw IntelligenceError("Enter an API key without spaces or control characters.")
        }
        return trimmed
    }
}

/// Keys in the login Keychain, one generic password per provider. The service name is the old app's, so keys of
/// providers carried over from it keep working.
public final class KeychainCredentialStore: CredentialStore {
    private let service: String

    public init(service: String = "com.frog.provider-credentials") { self.service = service }

    public func read(_ providerID: UUID) throws -> String? {
        var query = identity(providerID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            throw IntelligenceError("The saved API key could not be read. Enter it again in Models.")
        }
        return key
    }

    public func save(_ key: String, for providerID: UUID) throws {
        let key = try Credentials.validated(key)
        let query = identity(providerID)
        let attributes: [String: Any] = [kSecValueData as String: Data(key.utf8)]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = Data(key.utf8)
            status = SecItemAdd(item as CFDictionary, nil)
            // A concurrent save may have created it between the update and the add.
            if status == errSecDuplicateItem { status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary) }
        }
        try check(status)
    }

    public func delete(_ providerID: UUID) throws {
        let status = SecItemDelete(identity(providerID) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func identity(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: id.uuidString,
         kSecAttrSynchronizable as String: false]
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw Self.failure(status) }
    }

    /// Why a Keychain call failed, as far as the person can act on it. No item or key appears in the message.
    static func failure(_ status: OSStatus) -> IntelligenceError {
        switch status {
        case errSecInteractionNotAllowed: IntelligenceError("Your login keychain is locked. Unlock it and try again.")
        case errSecUserCanceled: IntelligenceError("Keychain access was cancelled. Try again and allow Frog when macOS asks.")
        case errSecAuthFailed: IntelligenceError("macOS did not allow Frog to use the Keychain. Try again, and allow Frog when macOS asks.")
        case errSecNoSuchKeychain, errSecNoDefaultKeychain, errSecNotAvailable:
            IntelligenceError("No login keychain is available. Check it in Keychain Access, then try again.")
        default: IntelligenceError("Keychain access failed (\(status)). Try again; if it keeps failing, check your login keychain in Keychain Access.")
        }
    }
}

/// Keys in memory, for tests and previews.
public final class InMemoryCredentialStore: CredentialStore {
    private let keys: Mutex<[UUID: String]>

    public init(_ keys: [UUID: String] = [:]) { self.keys = Mutex(keys) }

    public func read(_ providerID: UUID) throws -> String? { keys.withLock { $0[providerID] } }
    public func save(_ key: String, for providerID: UUID) throws {
        let key = try Credentials.validated(key)
        keys.withLock { $0[providerID] = key }
    }
    public func delete(_ providerID: UUID) throws { _ = keys.withLock { $0.removeValue(forKey: providerID) } }
}
