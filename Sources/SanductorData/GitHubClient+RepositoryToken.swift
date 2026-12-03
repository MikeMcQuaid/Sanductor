import Foundation

// MARK: - RepositoryTokenTarget

/// The active host account and the canonical repository reached from the worktree origin.
struct RepositoryTokenTarget: Decodable {
    let id: String
    let nameWithOwner: String
    let accountID: String

    var key: String {
        accountID + "/" + id
    }
}

extension GitHubClient {
    func repositoryTokenTarget(_ name: String) async throws -> RepositoryTokenTarget {
        let parts = name.split(separator: "/")
        let query = "query($owner:String!,$name:String!){viewer{id} "
            + "repository(owner:$owner,name:$name){id nameWithOwner}}"
        let result = try await gh([
            "api", "graphql", "--hostname", "github.com", "--header", Self.nodeIDHeader,
            "-f", "query=" + query, "-f", "owner=" + parts[0], "-f", "name=" + parts[1],
            "--jq", ".data | {id:.repository.id,nameWithOwner:.repository.nameWithOwner,accountID:.viewer.id}",
        ], in: nil)
        return try JSONDecoder().decode(RepositoryTokenTarget.self, from: Data(result.standardOutput.utf8))
    }

    func repositoryTokenTargets(ids: Set<String>) async throws -> [RepositoryTokenTarget] {
        let query = "query($ids:[ID!]!){viewer{id} nodes(ids:$ids){... on Repository{id nameWithOwner}}}"
        let result = try await gh([
            "api", "graphql", "--hostname", "github.com", "--header", Self.nodeIDHeader, "-f", "query=" + query,
            "--jq", ".data | .viewer.id as $account | [.nodes[] | select(.nameWithOwner) | . + {accountID:$account}]",
        ] + ids.sorted().flatMap { ["-f", "ids[]=" + $0] }, in: nil)
        return try JSONDecoder().decode([RepositoryTokenTarget].self, from: Data(result.standardOutput.utf8))
    }

    /// PAT failures must never refresh or fall back to the host's gh login.
    func repositoryTokenExpiry(_ value: String, for target: RepositoryTokenTarget) async throws -> Date {
        try RepositoryTokenDelivery.checkFormat(value)
        let environment = ["GH_TOKEN": value, "GH_PROMPT_DISABLED": "1", "GH_DEBUG": "", "NO_COLOR": "1"]
        let api = ["gh", "api", "--hostname", "github.com", "--header", Self.nodeIDHeader, "--jq", ".node_id"]
        let user = try await runner.run(
            api + ["--include", "user"],
            workingDirectory: nil,
            environment: environment,
            outputLimit: Self.tokenOutputLimit,
        )
        guard user.succeeded else {
            throw SessionServiceError("GitHub could not authenticate the PAT. Check the token and your connection.")
        }

        let (headers, account) = Self.splitHeaders(user.standardOutput)
        guard account.trimmingCharacters(in: .whitespacesAndNewlines) == target.accountID else {
            throw SessionServiceError("Use a PAT belonging to the active GitHub account in Sanductor.")
        }

        let prefix = "github-authentication-token-expiration:"
        guard let header = headers.first(where: { $0.lowercased().hasPrefix(prefix) }),
              let expiry = Self.tokenExpiryDate(header.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces))
        else {
            throw SessionServiceError("GitHub must report an expiry for the PAT. Choose 30 days or fewer.")
        }

        try RepositoryTokenDelivery.checkExpiry(expiry)
        let repository = try await runner.run(
            api + ["repos/" + target.nameWithOwner],
            workingDirectory: nil,
            environment: environment,
            outputLimit: Self.tokenOutputLimit,
        )
        guard repository.succeeded,
              repository.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines) == target.id
        else {
            throw SessionServiceError("The PAT could not read " + target.nameWithOwner
                + ". Check the repository selection and any required organisation approval.")
        }

        return expiry
    }

    private static let nodeIDHeader = "X-Github-Next-Global-ID: 1"
    private static let tokenOutputLimit = 32_768

    private static func tokenExpiryDate(_ text: String) -> Date? {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone.gmt
        format.dateFormat = "yyyy-MM-dd HH:mm:ss 'UTC'"
        return format.date(from: text) ?? (try? Date(text, strategy: .iso8601))
    }
}
