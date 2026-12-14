import Foundation
@testable import SanductorData
import SanductorDomain
import Testing

// MARK: - PullRequestEventTests

struct PullRequestEventTests {
    // MARK: Internal

    @Test
    func `comments keep the state clock and unchanged reads reuse it`() async throws {
        let runner = StateEventRunner()
        let metadata = try MetadataStore(file: TestSupport.temporaryDirectory("state-events") + "/state.json")
        let store = PullRequestStore(github: GitHubClient(runner: runner) { true }, store: metadata) { false }
        let original = Self.summary(updatedAt: 200)
        let first = await store.withStateChange(original, previous: nil, repositoryPath: "/repo")
        #expect(first.stateChangedAt == Date(timeIntervalSince1970: 100))
        let repeated = await store.withStateChange(original, previous: first, repositoryPath: "/repo")
        #expect(repeated.stateChangedAt == first.stateChangedAt)
        #expect(await runner.calls == 1)

        let comment = Self.summary(updatedAt: 300)
        let commented = await store.withStateChange(comment, previous: repeated, repositoryPath: "/repo")
        #expect(commented.stateChangedAt == first.stateChangedAt)
        #expect(await runner.calls == 2)

        metadata.update { $0.queuedCache["/repo"] = [7] }
        await runner.setEvent("1970-01-01T00:06:40Z")
        let queued = await store.withStateChange(comment, previous: commented, repositoryPath: "/repo")
        #expect(queued.isQueued)
        #expect(queued.stateChangedAt == Date(timeIntervalSince1970: 400))
        #expect(await runner.calls == 3)
    }

    @Test
    func `opening time is used when there are no later state changes`() async throws {
        let runner = StateEventRunner()
        await runner.setEvent(nil)
        let client = GitHubClient(runner: runner) { true }
        let history = try await client.stateHistory(repositoryPath: "/repo", number: 7)
        #expect(history.changedAt == Date(timeIntervalSince1970: 0))
        let arguments = await runner.arguments
        let query = try #require(arguments.first { $0.hasPrefix("query=") })
        #expect(query.contains("last: 1"))
        #expect(query.contains("ADDED_TO_MERGE_QUEUE_EVENT"))
        #expect(query.contains("REMOVED_FROM_MERGE_QUEUE_EVENT"))
        #expect(query.contains("ISSUE_COMMENT") == false)
        #expect(query.contains("PULL_REQUEST_REVIEW") == false)
    }

    @Test
    func `a queue attempt between polls is current until the next admission`() async throws {
        let runner = StateEventRunner()
        let metadata = try MetadataStore(file: TestSupport.temporaryDirectory("queue-removal") + "/state.json")
        metadata.update { $0.mergeQueueCapability["/repo"] = true }
        let store = PullRequestStore(github: GitHubClient(runner: runner) { true }, store: metadata) { false }
        let summary = Self.summary(updatedAt: 200)
        let original = await store.withStateChange(summary, previous: nil, repositoryPath: "/repo")
        await runner.setQueueEvent("""
        {"createdAt":"1970-01-01T00:01:39Z","id":"removed","reason":"failed status checks"}
        """)
        let first = await store.withStateChange(summary, previous: original, repositoryPath: "/repo")
        let cached = try JSONDecoder().decode(PullRequestSummary.self, from: JSONEncoder().encode(first))
        #expect(cached.history?.queueRemoval?.reason == "failed status checks")
        #expect(cached.history?.queueRemoval?.id == "removed")
        #expect(cached.stateChangedAt == Date(timeIntervalSince1970: 100))
        await runner.setQueueEvent(#"{"createdAt":"1970-01-01T00:05:00Z"}"#)
        let requeued = await store.withStateChange(summary, previous: cached, repositoryPath: "/repo")
        #expect(requeued.history?.queueRemoval == nil)
        #expect(requeued.stateChangedAt == Date(timeIntervalSince1970: 300))
    }

    @Test
    func `a refresh preserves a removal known only to the old summary cache`() async throws {
        let metadata = try MetadataStore(file: TestSupport.temporaryDirectory("old-queue-history") + "/state.json")
        let store = PullRequestStore(github: GitHubClient(runner: CountingRunner()) { true }, store: metadata)
        var previous = Self.summary(updatedAt: 200)
        let removal = MergeQueueRemoval(id: "removed", createdAt: .now, reason: "failed_checks")
        previous.history = PullRequestStateHistory(changedAt: removal.createdAt, queueRemoval: removal)
        store.rememberSummary(repositoryPath: "/repo", summary: previous)
        let refreshed = try #require(try await store.summary(repositoryPath: "/repo", number: 7))
        #expect(refreshed.history?.queueRemoval == nil)
        #expect(store.cachedConversation(repositoryPath: "/repo", number: 7).queueRemovals == [removal])
    }

    @Test
    func `the conversation retains every queue removal after a push and an unreadable refresh`() async throws {
        let directory = try TestSupport.temporaryDirectory("queue-history")
        let file = directory + "/state.json"
        let manual = #"{"id":"first","createdAt":"2026-12-03T20:39:23Z","reason":"manual"}"#
        let failed = #"{"id":"second","createdAt":"2026-12-04T08:07:24Z","reason":"failed_checks"}"#
        for response in [[manual, failed], [failed], []] {
            let store = PullRequestStore(
                github: GitHubClient(runner: RemovalHistoryRunner(rows: response)) { true },
                store: MetadataStore(file: file),
            ) { false }
            let conversation = try await store.conversation(
                repositoryPath: "/repo", number: 7, seededBody: "Description", force: true,
            )
            #expect(conversation.queueRemovals.map(\.id) == ["second", "first"])
            #expect(conversation.queueRemovals.map(\.reason) == ["failed_checks", "manual"])
            store.recordPush(
                in: Worktree(repositoryName: "repo", repositoryPath: "/repo", branch: "work", path: "/tree"),
                tips: ["work": "new"],
            )
            store.invalidate(repositoryPath: "/repo", number: 7)
        }
        let relaunched = directory + "/relaunch.json"
        try FileManager.default.copyItem(atPath: file, toPath: relaunched)
        let store = PullRequestStore(
            github: GitHubClient(runner: RecordingRunner()), store: MetadataStore(file: relaunched),
        )
        let reopened = store.cachedConversation(repositoryPath: "/repo", number: 7)
        #expect(reopened.queueRemovals.map(\.id) == ["second", "first"])
        #expect(store.cachedConversation(repositoryPath: "/repo", number: 8).queueRemovals.isEmpty)
    }

    // MARK: Private

    private static func summary(updatedAt: TimeInterval) -> PullRequestSummary {
        PullRequestSummary(
            number: 7,
            title: "Work",
            url: "",
            headBranch: "work",
            mergeable: "",
            reviewDecision: "",
            checks: "",
            updatedAt: Date(timeIntervalSince1970: updatedAt),
        )
    }
}

// MARK: - RemovalHistoryRunner

private struct RemovalHistoryRunner: ProcessRunner {
    let rows: [String]

    func run(
        _ arguments: [String], workingDirectory _: String?, environment _: [String: String], outputLimit _: Int?,
    ) -> ProcessResult {
        if let query = arguments.first(where: { $0.contains("REMOVED_FROM_MERGE_QUEUE_EVENT") }) {
            #expect(arguments.contains("--paginate"))
            #expect(query.contains("after: $endCursor"))
            #expect(query.contains("hasNextPage endCursor"))
            return ProcessResult(
                status: rows.isEmpty ? 1 : 0, standardOutput: rows.joined(separator: "\n"), standardError: "",
            )
        }
        return ProcessResult(status: 0, standardOutput: "[]", standardError: "")
    }
}

// MARK: - StateEventRunner

private actor StateEventRunner: ProcessRunner {
    // MARK: Internal

    private(set) var calls = 0
    private(set) var arguments: [String] = []

    func setEvent(_ event: String?) {
        self.event = event
    }

    func setQueueEvent(_ json: String) {
        queueEvent = json
    }

    func run(
        _ arguments: [String], workingDirectory _: String?, environment _: [String: String], outputLimit _: Int?,
    ) -> ProcessResult {
        calls += 1
        self.arguments = arguments
        let nodes = event.map { "{\"createdAt\":\"" + $0 + "\"}" } ?? ""
        return ProcessResult(
            status: 0,
            standardOutput: "{\"createdAt\":\"1970-01-01T00:00:00Z\",\"timelineItems\":{\"nodes\":[" + nodes
                + "]},\"queueEvents\":{\"nodes\":[" + queueEvent + "]}}",
            standardError: "",
        )
    }

    // MARK: Private

    private var queueEvent = ""
    private var event: String? = "1970-01-01T00:01:40Z"
}
