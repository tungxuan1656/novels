// swiftlint:disable trailing_comma
import Foundation
import Security

nonisolated enum KeychainError: Error, Equatable {
    case encodingFailed
    case unexpectedStatus(OSStatus)
}

nonisolated protocol APIKeyStore: Sendable {
    func saveKey(_ key: String, forProvider providerId: String) throws
    func readKey(forProvider providerId: String) throws -> String?
    func deleteKey(forProvider providerId: String) throws
    func hasKey(forProvider providerId: String) -> Bool
}

nonisolated extension APIKeyStore {
    static func scopedAccount(providerId: String, authority: String) -> String {
        "\(providerId)@\(authority)"
    }

    func saveKey(_ key: String, for provider: AIProviderConfig) throws {
        guard let authority = AIProviderURLResolver.authorityKey(for: provider.baseUrl) else {
            throw AIProviderURLValidationError.invalidURL
        }
        try saveKey(key, forProvider: Self.scopedAccount(providerId: provider.id, authority: authority))
        try deleteKey(forProvider: provider.id)
    }

    func readKey(for provider: AIProviderConfig) throws -> String? {
        guard let authority = AIProviderURLResolver.authorityKey(for: provider.baseUrl) else {
            return nil
        }
        if let scoped = try readKey(forProvider: Self.scopedAccount(providerId: provider.id, authority: authority)),
           !scoped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        { // swiftlint:disable:this opening_brace
            return scoped
        }
        return try readKey(forProvider: provider.id)
    }

    func deleteKey(for provider: AIProviderConfig) throws {
        if let authority = AIProviderURLResolver.authorityKey(for: provider.baseUrl) {
            try deleteKey(forProvider: Self.scopedAccount(providerId: provider.id, authority: authority))
        }
        try deleteKey(forProvider: provider.id)
    }

    func hasKey(for provider: AIProviderConfig) -> Bool {
        guard let key = try? readKey(for: provider) else { return false }
        return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Apple Keychain wrapper scoped strictly to `com.tungxuan.abook` with device-local foreground protection.
final nonisolated class KeychainService: APIKeyStore, @unchecked Sendable {
    static let defaultService = "com.tungxuan.abook"
    private let service: String

    init(service: String = KeychainService.defaultService) {
        self.service = service
    }

    private func baseQuery(forProvider providerId: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: providerId,
        ]
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return query
    }

    func saveKey(_ key: String, forProvider providerId: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try deleteKey(forProvider: providerId)
            return
        }
        guard let data = trimmed.data(using: .utf8) else {
            throw KeychainError.encodingFailed
        }

        let query = baseQuery(forProvider: providerId)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.unexpectedStatus(addStatus)
            }
            return
        }
        throw KeychainError.unexpectedStatus(updateStatus)
    }

    func readKey(forProvider providerId: String) throws -> String? {
        var query = baseQuery(forProvider: providerId)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        return value
    }

    func deleteKey(forProvider providerId: String) throws {
        let query = baseQuery(forProvider: providerId)
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    func hasKey(forProvider providerId: String) -> Bool {
        (try? readKey(forProvider: providerId))?.isEmpty == false
    }
}

/// Deterministic in-memory key store for unit tests (never touches system Keychain).
final nonisolated class InMemoryAPIKeyStore: APIKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func saveKey(_ key: String, forProvider providerId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            storage.removeValue(forKey: providerId)
        } else {
            storage[providerId] = trimmed
        }
    }

    func readKey(forProvider providerId: String) throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[providerId]
    }

    func deleteKey(forProvider providerId: String) throws {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: providerId)
    }

    func hasKey(forProvider providerId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return storage[providerId]?.isEmpty == false
    }
}

// swiftlint:enable trailing_comma
