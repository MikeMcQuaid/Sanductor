import Foundation
import SanductorDomain

extension GitHubClient {
    /// Every removal belongs to the conversation, including attempts on earlier heads.
    func mergeQueueRemovals(repositoryPath: String, number: Int) async throws -> [MergeQueueRemoval] {
        let query = """
        query($owner: String!, $name: String!, $number: Int!, $endCursor: String) {
          repository(owner: $owner, name: $name) {
            pullRequest(number: $number) {
              timelineItems(first: 100, after: $endCursor, itemTypes: [REMOVED_FROM_MERGE_QUEUE_EVENT]) {
                pageInfo { hasNextPage endCursor }
                nodes { ... on RemovedFromMergeQueueEvent { id createdAt reason } }
              }
            }
          }
        }
        """
        let result = try await gh([
            "api", "graphql", "--paginate", "-f", "query=" + query,
            "-F", "owner={owner}", "-F", "name={repo}", "-F", "number=" + String(number),
            "--jq", ".data.repository.pullRequest.timelineItems.nodes[] | select(. != null) | @json",
        ], in: repositoryPath)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try result.standardOutput.split(separator: "\n").map { row in
            try decoder.decode(MergeQueueRemoval.self, from: Data(row.utf8))
        }
    }

    /// The last event that changes the shared PR icon, not its latest
    /// comment, review, commit or check result.
    func stateHistory(
        repositoryPath: String, number: Int, head: String? = nil,
    ) async throws -> PullRequestStateHistory {
        let query = """
        query($owner: String!, $name: String!, $number: Int!) {
          repository(owner: $owner, name: $name) {
            pullRequest(number: $number) {
              createdAt
              timelineItems(last: 1, itemTypes: [REOPENED_EVENT, READY_FOR_REVIEW_EVENT,
                CONVERT_TO_DRAFT_EVENT]) {
                nodes {
                  ... on ReopenedEvent { createdAt }
                  ... on ReadyForReviewEvent { createdAt }
                  ... on ConvertToDraftEvent { createdAt }
                }
              }
              queueEvents: timelineItems(last: 1, itemTypes: [
                ADDED_TO_MERGE_QUEUE_EVENT, REMOVED_FROM_MERGE_QUEUE_EVENT]) {
                nodes {
                  ... on AddedToMergeQueueEvent { createdAt }
                  ... on RemovedFromMergeQueueEvent {
                    createdAt id reason
                    beforeCommit { oid parents(first: 2) { nodes { oid } } }
                  }
                }
              }
            }
          }
        }
        """
        let result = try await gh([
            "api", "graphql", "-f", "query=" + query,
            "-F", "owner={owner}", "-F", "name={repo}", "-F", "number=" + String(number),
            "--jq", ".data.repository.pullRequest",
        ], in: repositoryPath)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let events = try decoder.decode(StateEvents.self, from: Data(result.standardOutput.utf8))
        let queue = events.queueEvents.nodes.last
        return await PullRequestStateHistory(
            changedAt: [events.createdAt, events.timelineItems.nodes.last?.createdAt, queue?.createdAt]
                .compactMap(\.self)
                .max() ?? events.createdAt,
            queueRemoval: queueRemoval(queue, head: head, repositoryPath: repositoryPath),
        )
    }

    private func queueRemoval(
        _ event: StateEvent?, head: String?, repositoryPath: String,
    ) async -> MergeQueueRemoval? {
        guard let event, let id = event.id else {
            return nil
        }

        var removal = MergeQueueRemoval(id: id, createdAt: event.createdAt, reason: event.reason)
        // A merge group's first parent is the queue base and the second is the PR head.
        if event.reason == "failed_checks", let head, let commit = event.beforeCommit,
           commit.oid == head || commit.parents?.nodes.dropFirst().first?.oid == head,
           let checks = try? await mergeQueueFailures(repositoryPath: repositoryPath, removalID: id),
           checks.commit == commit.oid
        {
            removal.failedChecks = .init(head: head, commit: commit.oid, jobs: checks.failures.map { job in
                AutofixCheck(
                    name: job.name,
                    status: job.status,
                    conclusion: job.conclusion,
                    runID: "queue:" + id + ":" + job.id,
                    link: job.link,
                )
            })
        }
        return removal
    }
}

// MARK: - StateEvents

private struct StateEvents: Decodable {
    let createdAt: Date
    let timelineItems: Connection<StateEvent>
    let queueEvents: Connection<StateEvent>
}

// MARK: - Connection

private struct Connection<Node: Decodable>: Decodable {
    let nodes: [Node]
}

// MARK: - StateEvent

private struct StateEvent: Decodable {
    let id: String?
    let beforeCommit: Commit?
    let reason: String?
    let createdAt: Date
}

// MARK: - Commit

private struct Commit: Decodable {
    let oid: String
    let parents: Connection<Self>?
}
