import Foundation
import Security

// MARK: - SavedRepositoryToken

/// Attributes of a host Keychain credential. Listing these never requests its password data.
public struct SavedRepositoryToken: Identifiable, Equatable, Sendable {
    // MARK: Public

    public let id: String
    public let expiresAt: Date?
    public let repository: String?

    public var displayName: String {
        repository ?? id
    }

    @concurrent
    public static func all() async throws -> [Self] {
        try KeychainPasswords.repositoryTokens.attributes().compactMap { item in
            guard let key = item[kSecAttrAccount as String] as? String else {
                return nil
            }

            let label = item[kSecAttrLabel as String] as? String
            return Self(
                id: key,
                expiresAt: KeychainPasswords.expiry(of: item),
                repository: label != key && label?.contains("/") == true ? label : nil,
            )
        }
    }

    @concurrent
    public func remove() async throws {
        try KeychainPasswords.repositoryTokens.remove(id)
    }

    // MARK: Internal

    var repositoryID: String {
        String(id.split(separator: "/", maxSplits: 1).last ?? "")
    }
}

public extension SessionService {
    /// Resolve older Keychain items by repository ID while keeping offline entries available.
    func resolvingTokenNames(_ tokens: [SavedRepositoryToken]) async -> [SavedRepositoryToken] {
        let missing = Set(tokens.filter { $0.repository == nil }.map(\.repositoryID))
        guard missing.isEmpty == false, let targets = try? await github.repositoryTokenTargets(ids: missing) else {
            return tokens
        }

        let names = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0.nameWithOwner) })
        return tokens.map { token in
            SavedRepositoryToken(
                id: token.id, expiresAt: token.expiresAt, repository: token.repository ?? names[token.repositoryID],
            )
        }
    }

    /// Prepare the same GitHub creation form as a new session for the current repository name.
    func replacementForm(for token: SavedRepositoryToken) async throws -> URL {
        try await repositoryTokenForm(for: savedTokenTarget(token).nameWithOwner)
    }

    /// Validate the new grant for the original account and repository before replacing the Keychain item.
    @concurrent
    func replaceRepositoryToken(_ token: SavedRepositoryToken, with value: String) async throws {
        let target = try await savedTokenTarget(token)
        _ = try await saveRepositoryToken(value, for: target, mode: .replace)
    }

    private func savedTokenTarget(_ token: SavedRepositoryToken) async throws -> RepositoryTokenTarget {
        guard let target = try await github.repositoryTokenTargets(ids: [token.repositoryID]).first,
              target.key == token.id
        else {
            throw Self.tokenTargetChanged
        }

        return target
    }
}
