import Foundation

public extension GitHubClient {
    /// One bounded request for the finder's suggestions, independent of the owner listing.
    func suggestedRepositories() async throws -> [String] {
        let query = """
        query {
          viewer {
            starredRepositories(first: 100, orderBy: {field: STARRED_AT, direction: DESC}) {
              nodes { nameWithOwner }
            }
            watching(first: 100, orderBy: {field: PUSHED_AT, direction: DESC}) { nodes { nameWithOwner } }
            repositoriesContributedTo(first: 100, includeUserRepositories: true) { nodes { nameWithOwner } }
            forks: repositories(first: 100, ownerAffiliations: [OWNER], isFork: true,
                                orderBy: {field: PUSHED_AT, direction: DESC}) {
              nodes { nameWithOwner parent { nameWithOwner } }
            }
            repositories(first: 100, ownerAffiliations: [OWNER, COLLABORATOR, ORGANIZATION_MEMBER],
                         orderBy: {field: PUSHED_AT, direction: DESC}) {
              nodes { nameWithOwner viewerPermission }
            }
          }
        }
        """
        // A protected fork parent makes gh exit non-zero and skip --jq even with usable data.
        let result = try await gh(
            ["api", "graphql", "--cache", "1h", "-f", "query=" + query], in: nil, allowFailure: true,
        )
        let viewer = try JSONDecoder()
            .decode(RepositorySuggestions.self, from: Data(result.standardOutput.utf8))
            .data
            .viewer
        let writable = viewer.repositories.nodes.filter { Self.writingPermissions.contains($0.viewerPermission ?? "") }
        let suggestions = viewer.repositoriesContributedTo.nodes + viewer.starredRepositories.nodes
            + viewer.watching.nodes
        return (suggestions + viewer.forks.nodes + writable).map(\.nameWithOwner)
            + viewer.forks.nodes.compactMap(\.parent?.nameWithOwner)
    }
}

// MARK: - RepositorySuggestions

private struct RepositorySuggestions: Decodable {
    struct Parent: Decodable {
        let nameWithOwner: String
    }

    struct Entry: Decodable {
        let nameWithOwner: String
        let parent: Parent?
        let viewerPermission: String?
    }

    struct Connection: Decodable {
        let nodes: [Entry]
    }

    struct Viewer: Decodable {
        let starredRepositories: Connection
        let watching: Connection
        let repositoriesContributedTo: Connection
        let forks: Connection
        let repositories: Connection
    }

    struct DataBox: Decodable {
        let viewer: Viewer
    }

    let data: DataBox
}
