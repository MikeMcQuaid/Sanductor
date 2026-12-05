import Foundation
import SanductorDomain

// MARK: - PullRequestDetail

/// A pull request's prompt-relevant fields.
struct PullRequestDetail {
    let title: String
    let body: String
    let headBranch: String
}

// MARK: - Issues and reviews

/// Issue and pull request detail: prompt sources, checkouts and
/// review feedback.
public extension GitHubClient {
    /// Adds the authenticated user to the issues GitHub says this PR closes.
    func assignClosingIssues(repositoryPath: String, pullRequestURL: String) async throws {
        var urls = Set<String>()
        // GitHub may not have linked the issues when creation returns.
        for attempt in 0 ..< Self.closingIssueAttempts {
            if attempt > 0 {
                try await Task.sleep(for: .seconds(attempt))
            }
            let result = try await gh(
                [
                    "pr", "view", pullRequestURL, "--json", "closingIssuesReferences",
                    "--jq", ".closingIssuesReferences[].url",
                ],
                in: repositoryPath,
            )
            urls = Set(result.standardOutput.split(separator: "\n").map(String.init))
            if urls.isEmpty == false {
                break
            }
        }
        var failures = [String]()
        for url in urls.sorted() {
            do {
                try await gh(["issue", "edit", url, "--add-assignee", "@me"], in: repositoryPath)
            } catch {
                failures.append(url + ": " + error.localizedDescription)
            }
        }
        if failures.isEmpty == false {
            throw SessionServiceError(failures.joined(separator: "\n"))
        }
    }

    /// The repository's open issues, newest first. The limit is
    /// named: `gh` defaults to thirty, which quietly cut the picker
    /// short on any repository with a real backlog.
    func openIssues(repositoryPath: String, limit: Int = GitHubClient.pickerLimit) async -> [IssueSummary] {
        let result = try? await gh(
            ["issue", "list", "--state", "open", "--json", "number,title", "--limit", String(limit)],
            in: repositoryPath,
        )
        guard let output = result?.standardOutput,
              let rows = try? JSONDecoder().decode([IssueRow].self, from: Data(output.utf8))
        else {
            return []
        }

        return rows.map { IssueSummary(number: $0.number, title: $0.title) }
    }

    /// An issue as `gh issue list` and the picker search answer it.
    internal struct IssueRow: Decodable {
        let number: Int
        let title: String
    }

    /// An issue's title and body, the seed of an agent prompt.
    func issue(repositoryPath: String, number: Int) async throws -> (title: String, body: String) {
        let result = try await gh(
            ["issue", "view", String(number), "--json", "title,body"],
            in: repositoryPath,
        )
        let decoded = try JSONDecoder().decode(TitledBody.self, from: Data(result.standardOutput.utf8))
        return (decoded.title, decoded.body ?? "")
    }

    /// A pull request's title, body and head branch.
    internal func pullRequestDetail(repositoryPath: String, number: Int) async throws -> PullRequestDetail {
        let result = try await gh(
            ["pr", "view", String(number), "--json", "title,body,headRefName"],
            in: repositoryPath,
        )
        let decoded = try JSONDecoder().decode(TitledBody.self, from: Data(result.standardOutput.utf8))
        return PullRequestDetail(
            title: decoded.title,
            body: decoded.body ?? "",
            headBranch: decoded.headRefName ?? "",
        )
    }

    /// Checks a pull request's branch out in a worktree so pushes and
    /// pulls track the pull request directly.
    func checkoutPullRequest(worktreePath: String, number: Int) async throws {
        try await gh(["pr", "checkout", String(number)], in: worktreePath)
    }

    /// A pull request's body and full feedback timeline, for the
    /// conversation view; throws like ``reviewComments`` does.
    func conversation(
        repositoryPath: String, number: Int, seededBody: String? = nil,
    ) async throws -> (body: String, events: [ReviewComment]) {
        let body =
            if let seededBody {
                seededBody
            } else {
                try await pullRequestDetail(repositoryPath: repositoryPath, number: number).body
            }
        return try await (body, reviewComments(repositoryPath: repositoryPath, number: number))
    }

    // MARK: Internal

    /// The prompt for working on an issue.
    static func issuePrompt(number: Int, title: String, body: String, context: String) -> String {
        BuiltInPrompt.issue.render(["number": String(number), "title": title, "body": body, "context": context])
    }

    /// The prompt for working on a pull request already checked out.
    static func pullRequestPrompt(number: Int, title: String, body: String, context: String) -> String {
        BuiltInPrompt.pullRequest.render(["number": String(number), "title": title, "body": body, "context": context])
    }
}

// MARK: - Private

private extension GitHubClient {
    static let closingIssueAttempts = 3

    struct TitledBody: Decodable {
        let title: String
        let body: String?
        let headRefName: String?
    }
}
