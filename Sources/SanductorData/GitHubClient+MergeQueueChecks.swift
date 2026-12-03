import Foundation
import SanductorDomain

extension GitHubClient {
    /// Read the commit attached to this specific removal, including after the queue ref is deleted.
    @concurrent
    public func mergeQueueFailures(repositoryPath: String, removalID: String) async throws
        -> (commit: String?, failures: [PullRequestCheck])
    {
        let query = """
        query($id: ID!, $endCursor: String) {
          node(id: $id) {
            ... on RemovedFromMergeQueueEvent {
              beforeCommit {
                oid
                statusCheckRollup {
                  contexts(first: 100, after: $endCursor) {
                    pageInfo { hasNextPage endCursor }
                    nodes {
                      ... on CheckRun { name status conclusion detailsUrl startedAt }
                      ... on StatusContext { context state targetUrl }
                    }
                  }
                }
              }
            }
          }
        }
        """
        let result = try await gh([
            "api", "graphql", "--paginate", "-f", "query=" + query, "-f", "id=" + removalID,
            "--jq", ".data.node.beforeCommit | {oid, checks: (.statusCheckRollup.contexts.nodes // [])} | @json",
        ], in: repositoryPath)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let pages = try result.standardOutput.split(separator: "\n").map { page in
            try decoder.decode(QueueCheckPage.self, from: Data(page.utf8))
        }
        let checks = Self.checkDetails(pages.flatMap(\.checks).compactMap(\.self), required: nil)
        return (pages.first?.oid, checks.filter(\.hasUnsuccessfulConclusion))
    }

    private struct QueueCheckPage: Decodable {
        let oid: String?
        let checks: [CheckRow?]
    }
}
