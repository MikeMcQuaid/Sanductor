import Foundation

// MARK: - RepositoryTokenEligibility

public enum RepositoryTokenEligibility: Sendable {
    case blocked(String)
    case create(id: String, name: String, url: URL, notice: String?)
    case ready(id: String, name: String, expiresAt: Date)
}

extension SessionService {
    /// Checks the target on the host before asking for a repository credential.
    @concurrent
    public func repositoryTokenEligibility(at path: String) async throws -> RepositoryTokenEligibility {
        let target = try await tokenTarget(at: path)
        var notice: String?
        if let saved = try unexpiredRepositoryToken(target.key) {
            do {
                let expiry = try await verifiedExpiry(of: saved, for: target)
                return .ready(id: target.key, name: target.nameWithOwner, expiresAt: expiry)
            } catch {
                try Task.checkCancellation()
                notice = error.localizedDescription
            }
        }
        return try await .create(
            id: target.key,
            name: target.nameWithOwner,
            url: repositoryTokenForm(for: target.nameWithOwner),
            notice: notice,
        )
    }

    /// Save the pasted token together with the expiry returned by GitHub.
    @concurrent
    public func saveRepositoryToken(_ value: String, for id: String, at path: String) async throws -> Date {
        let target = try await tokenTarget(at: path)
        guard target.key == id else {
            throw Self.tokenTargetChanged
        }

        return try await saveRepositoryToken(value, for: target, mode: .save)
    }

    func saveRepositoryToken(
        _ value: String, for target: RepositoryTokenTarget, mode: KeychainPasswords.StoreMode,
    ) async throws -> Date {
        let expiry = try await github.repositoryTokenExpiry(value, for: target)
        try Task.checkCancellation()
        try storeRepositoryToken(
            target.key, KeychainPassword(value: value, expiresAt: expiry, repository: target.nameWithOwner), mode,
        )
        return expiry
    }

    @concurrent
    func repositoryToken(for options: AgentLaunchOptions, at path: String) async throws -> RepositoryTokenDelivery? {
        guard let id = options.repositoryTokenID else {
            return nil
        }

        let target = try await tokenTarget(at: path)
        guard target.key == id else {
            throw Self.tokenTargetChanged
        }
        guard let saved = try unexpiredRepositoryToken(id) else {
            throw SessionServiceError("Save a new repository token before starting the agent.")
        }

        let expiry = try await verifiedExpiry(of: saved, for: target)
        let account = try await processes.run(
            ["/usr/bin/id", "-u", sandboxUser], workingDirectory: nil, environment: [:],
        )
        guard account.succeeded, let uid = uid_t(account.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            throw SessionServiceError("Could not resolve the sandbox account " + sandboxUser + ".")
        }

        return RepositoryTokenDelivery(repositoryKey: id, sandboxUID: uid, value: saved.value, expiresAt: expiry)
    }

    func checkTokenTarget(_ id: String, at path: String) async throws {
        guard try await tokenTarget(at: path).key == id else {
            throw Self.tokenTargetChanged
        }
    }

    static let tokenTargetChanged: SessionServiceError = .init("The GitHub account or repository changed.")

    private func unexpiredRepositoryToken(_ key: String) throws -> KeychainPassword? {
        let saved = try readRepositoryToken(key)
        if let expiry = saved?.expiresAt, expiry <= .now {
            try removeExpiredRepositoryTokens(key, .now)
            return nil
        }
        return saved
    }

    private func verifiedExpiry(of saved: KeychainPassword, for target: RepositoryTokenTarget) async throws -> Date {
        let expiry = try await github.repositoryTokenExpiry(saved.value, for: target)
        if saved.expiresAt != expiry || saved.repository != target.nameWithOwner {
            try Task.checkCancellation()
            try storeRepositoryToken(
                target.key,
                KeychainPassword(value: saved.value, expiresAt: expiry, repository: target.nameWithOwner),
                .refresh,
            )
        }
        return expiry
    }

    func repositoryTokenForm(for name: String) async throws -> URL {
        let result = try await processes.run(
            ["sv-gh-token", "--days", "30", "url", name], workingDirectory: nil, environment: [:],
        )
        guard result.succeeded else {
            throw SessionServiceError("Could not prepare the token form for " + name
                + ". This needs sandvault 1.45 or later. Run brew upgrade sandvault on the host and try again.")
        }
        guard let url = RepositoryTokenForm.url(from: result.standardOutput, for: name) else {
            throw SessionServiceError("sv-gh-token returned an unexpected GitHub token form for " + name + ".")
        }

        return url
    }

    private func tokenTarget(at path: String) async throws -> RepositoryTokenTarget {
        try requireSandboxWorkspace(path)
        guard let origin = await git.remoteURL(named: "origin", worktreePath: path),
              let name = GitClient.githubRepository(in: origin)
        else {
            throw SessionServiceError("Could not resolve this checkout’s origin to a GitHub repository.")
        }

        return try await github.repositoryTokenTarget(name)
    }
}
