import Foundation
import Security
import Synchronization

// MARK: - KeychainPassword

struct KeychainPassword: Equatable {
    let value: String
    let expiresAt: Date?
    var repository: String?
}

// MARK: - KeychainPasswords

/// Generic passwords in a single host Keychain service.
struct KeychainPasswords {
    // MARK: Internal

    enum StoreMode {
        case save
        case replace
        case refresh
    }

    static let repositoryTokens: Self = .init(service: "com.mikemcquaid.Sanductor.repository-tokens")

    let service: String

    static func check(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess:
            return

        case errSecDuplicateItem:
            throw SessionServiceError("A secret with that name already exists.")

        case errSecItemNotFound:
            throw SessionServiceError("The secret is missing. Add it in Settings → Secrets.")

        default:
            let message = SecCopyErrorMessageString(status, nil) as String? ?? String(status)
            throw SessionServiceError("Keychain: " + message)
        }
    }

    static func expiry(of item: [String: Any]) -> Date? {
        guard let data = item[kSecAttrGeneric as String] as? Data, let date = String(data: data, encoding: .utf8) else {
            return nil
        }

        return try? Date(date, strategy: .iso8601)
    }

    func query(_ name: String? = nil) -> [String: Any] {
        var request: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        if let name {
            request[kSecAttrAccount as String] = name
        }
        return request
    }

    func read(_ name: String) throws -> KeychainPassword? {
        var request = query(name)
        request[kSecReturnData as String] = true
        request[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = unsafe SecItemCopyMatching(request as CFDictionary, &result)
        guard status != errSecItemNotFound else {
            return nil
        }

        try Self.check(status)
        guard let item = result as? [String: Any], let data = item[kSecValueData as String] as? Data,
              let value = String(data: data, encoding: .utf8),
              value.isEmpty == false, value.utf8.contains(0) == false
        else {
            throw SessionServiceError("Replace the unreadable value in Keychain.")
        }

        return KeychainPassword(
            value: value, expiresAt: Self.expiry(of: item), repository: item[kSecAttrLabel as String] as? String,
        )
    }

    /// Backfilling a legacy item must not overwrite a replacement saved while GitHub was answering.
    func store(_ name: String, token: KeychainPassword, mode: StoreMode) throws {
        guard let expiry = token.expiresAt else {
            throw SessionServiceError("A GitHub expiry is required to save a token.")
        }

        try Self.writes.withLock { _ in
            if mode == .refresh, try read(name)?.value != token.value {
                return
            }

            let request = query(name)
            var attributes: [String: Any] = [
                kSecValueData as String: Data(token.value.utf8),
                kSecAttrGeneric as String: Data(expiry.ISO8601Format().utf8),
            ]
            attributes[kSecAttrLabel as String] = token.repository
            if mode != .save {
                let status = SecItemUpdate(request as CFDictionary, attributes as CFDictionary)
                if status == errSecItemNotFound {
                    throw SessionServiceError("This saved token was removed. Create a new one when starting a session.")
                }
                try Self.check(status)
                return
            }
            var addition = request.merging(attributes) { _, new in new }
            addition[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let status = SecItemAdd(addition as CFDictionary, nil)
            if status == errSecDuplicateItem {
                try Self.check(SecItemUpdate(request as CFDictionary, attributes as CFDictionary))
            } else {
                try Self.check(status)
            }
        }
    }

    /// Listing credentials asks Keychain for attributes alone.
    func attributes(_ name: String? = nil) throws -> [[String: Any]] {
        var request = query(name)
        request[kSecMatchLimit as String] = kSecMatchLimitAll
        request[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = unsafe SecItemCopyMatching(request as CFDictionary, &result)
        guard status != errSecItemNotFound else {
            return []
        }

        try Self.check(status)
        guard let items = result as? [[String: Any]] else {
            throw SessionServiceError("Could not read the saved Keychain items.")
        }

        return items
    }

    func remove(_ name: String) throws {
        let status = SecItemDelete(query(name) as CFDictionary)
        if status != errSecItemNotFound {
            try Self.check(status)
        }
    }

    /// Matching the saved expiry also keeps a concurrent replacement.
    func removeExpired(_ name: String?, now: Date) throws {
        for item in try attributes(name) {
            guard let expiry = Self.expiry(of: item), expiry <= now,
                  let key = item[kSecAttrAccount as String] as? String
            else {
                continue
            }

            var expired = query(key)
            expired[kSecAttrGeneric as String] = item[kSecAttrGeneric as String]
            let deletion = SecItemDelete(expired as CFDictionary)
            if deletion != errSecItemNotFound {
                try Self.check(deletion)
            }
        }
    }

    // MARK: Private

    private static let writes: Mutex = .init(())
}
