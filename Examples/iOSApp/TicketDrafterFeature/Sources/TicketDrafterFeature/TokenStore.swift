import Foundation
#if canImport(Security)
import Security
#endif

/// Where provider tokens (API keys) live. Thread-safe; values never go to UserDefaults.
public protocol TokenStore: Sendable {
    func token(for providerId: String) throws -> String?
    func setToken(_ token: String, for providerId: String) throws
    func removeToken(for providerId: String) throws
}

public enum TokenStoreError: Error, LocalizedError, Equatable {
    case keychain(Int32)

    public var errorDescription: String? {
        switch self {
        case let .keychain(status): "Keychain error \(status)"
        }
    }
}

#if canImport(Security)
/// Tokens in the Keychain (generic passwords, one per provider id), available after the
/// first unlock and never synced to iCloud or included in unencrypted backups.
public struct KeychainTokenStore: TokenStore {
    public let service: String

    public init(service: String = (Bundle.main.bundleIdentifier ?? "TicketDrafter") + ".provider-tokens") {
        self.service = service
    }

    private func query(_ providerId: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: providerId
        ]
    }

    public func token(for providerId: String) throws -> String? {
        var query = query(providerId)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw TokenStoreError.keychain(status) }

        return String(data: data, encoding: .utf8)
    }

    public func setToken(_ token: String, for providerId: String) throws {
        let data = Data(token.utf8)
        let update = SecItemUpdate(query(providerId) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw TokenStoreError.keychain(update) }

        var add = query(providerId)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw TokenStoreError.keychain(status) }
    }

    public func removeToken(for providerId: String) throws {
        let status = SecItemDelete(query(providerId) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw TokenStoreError.keychain(status) }
    }
}
#endif

/// For previews, tests and platforms without a Keychain.
public final class InMemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String]

    public init(_ tokens: [String: String] = [:]) {
        self.tokens = tokens
    }

    public func token(for providerId: String) throws -> String? {
        lock.withLock { tokens[providerId] }
    }

    public func setToken(_ token: String, for providerId: String) throws {
        lock.withLock { tokens[providerId] = token }
    }

    public func removeToken(for providerId: String) throws {
        lock.withLock { _ = tokens.removeValue(forKey: providerId) }
    }
}

public enum TokenStores {
    /// The Keychain on Apple platforms, memory elsewhere.
    public static var platformDefault: any TokenStore {
#if canImport(Security)
        KeychainTokenStore()
#else
        InMemoryTokenStore()
#endif
    }
}
