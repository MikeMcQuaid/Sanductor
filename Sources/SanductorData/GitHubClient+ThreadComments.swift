import Foundation
import SanductorDomain

extension GitHubClient {
    static let threadCommentPageSize = 100

    /// Resolution needs only the last comment ID and the owning PR of each marked thread.
    func resolutionThreads(
        _ state: PullRequestAutomation, ids: Set<String>,
    ) async throws -> [String: ReviewThreadStatus] {
        let query = "query($ids: [ID!]!) { nodes(ids: $ids) { ... on PullRequestReviewThread { "
            + "id isResolved pullRequest { url } comments(last: 1) { nodes { id } } } } }"
        let batchSize = 100
        let ordered = ids.sorted()
        var statuses = [String: ReviewThreadStatus]()
        for start in stride(from: 0, to: ordered.count, by: batchSize) {
            let batch = ordered[start...].prefix(batchSize)
            let result = try await gh(
                ["api", "graphql", "-f", "query=" + query] + batch.flatMap { ["-f", "ids[]=" + $0] },
                in: state.repositoryPath,
                allowFailure: true,
            )
            // GitHub returns the other nodes alongside an error for an inaccessible ID.
            guard let page = try? JSONDecoder().decode(ResolutionPage.self, from: Data(result.standardOutput.utf8)),
                  result.outputLimitExceeded == false
            else {
                if result.succeeded {
                    throw ThreadDecodeError(message: "the marked thread response carried incomplete data")
                }
                throw CommandError(command: "gh api graphql", result: result)
            }

            for case let node? in page.data.nodes {
                guard let id = node.id, ids.contains(id), let resolved = node.isResolved,
                      node.pullRequest?.url == state.url
                else {
                    continue
                }

                statuses[id] = ReviewThreadStatus(
                    id: id, isResolved: resolved, latestCommentID: node.comments?.nodes.compactMap { $0?.id }.last,
                )
            }
        }
        return statuses
    }

    /// Large conversations need their own cursor so the last comment and all findings are retained.
    func reviewThreadComments(repositoryPath: String, threadID: String) async throws -> [ReviewThreadComment] {
        let query = "query($id: ID!, $endCursor: String) { node(id: $id) { ... on PullRequestReviewThread { "
            + "comments(first: 100, after: $endCursor) { pageInfo { hasNextPage endCursor } "
            + "nodes { id author { login type: __typename } body } } } } }"
        let result = try await gh(
            ["api", "graphql", "--paginate", "--slurp", "-f", "query=" + query, "-f", "id=" + threadID],
            in: repositoryPath,
        )
        let pages = try JSONDecoder().decode([ThreadCommentsPage].self, from: Data(result.standardOutput.utf8))
        guard pages.isEmpty == false, pages.allSatisfy({ $0.data?.node != nil }) else {
            throw ThreadDecodeError(message: "the review comment pages carried incomplete data")
        }

        return pages.flatMap { $0.data?.node?.comments.nodes.compactMap { $0?.comment } ?? [] }
    }
}

// MARK: - ThreadCommentsPage

private struct ThreadCommentsPage: Decodable {
    struct Node: Decodable {
        let comments: ThreadsResponse.CommentNodes
    }

    struct DataBox: Decodable {
        let node: Node?
    }

    let data: DataBox?
}

// MARK: - ResolutionPage

private struct ResolutionPage: Decodable {
    struct Nodes<Element: Decodable>: Decodable {
        let nodes: [Element]
    }

    struct Owner: Decodable {
        let url: String
    }

    struct Comment: Decodable {
        let id: String
    }

    struct Thread: Decodable {
        let id: String?
        // A node of another type has none of the review thread fields.
        // swiftlint:disable:next discouraged_optional_boolean
        let isResolved: Bool?
        let pullRequest: Owner?
        let comments: Nodes<Comment?>?
    }

    let data: Nodes<Thread?>
}

// MARK: - ReviewThreadStatus

struct ReviewThreadStatus {
    let id: String
    let isResolved: Bool
    let latestCommentID: String?

    var isComplete: Bool {
        isResolved || latestCommentID?.isEmpty == false
    }
}
