import Foundation

extension GitHubClient {
    /// Only public .github repositories supply defaults to other repositories.
    func defaultPullRequestTemplate(owner: String) async -> String? {
        let query = #"query($owner: String!) { repository(owner: $owner, name: ".github") "#
            + "{ visibility pullRequestTemplates { body } } }"
        let filter = #".data.repository | select(.visibility == "PUBLIC" and (.pullRequestTemplates | length) == 1)"#
            + " | .pullRequestTemplates[0].body // empty"
        let result = try? await gh(
            [
                "api", "graphql", "--hostname", "github.com", "-f", "query=" + query, "-f", "owner=" + owner,
                "--jq", filter,
            ],
            in: nil,
            allowFailure: true,
        )
        guard let result, result.succeeded else {
            return result?.standardError.contains("Could not resolve to a Repository") == true ? "" : nil
        }

        return result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
