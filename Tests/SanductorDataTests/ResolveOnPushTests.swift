import Foundation
@testable import SanductorData
import SanductorDomain
import Testing

// MARK: - ResolveOnPushTests

struct ResolveOnPushTests {
    @Test
    func `resolution looks up only the marked IDs and their latest comment on the same PR`() async throws {
        let runner = RecordingRunner()
        let url = AutofixFixture.key
        runner.standardOutput = """
        {"data":{"nodes":[{"id":"1","isResolved":false,
          "comments":{"nodes":[{"id":"last"}]},"pullRequest":{"url":"\(url)"}},
         {"id":"2","isResolved":true,"comments":{"nodes":[]},"pullRequest":{"url":"\(url)2"}},null]},
         "errors":[{"type":"NOT_FOUND","message":"Missing thread","path":["nodes",2]}]}
        """
        runner.status = 1
        runner.standardError = "gh: Missing thread"
        let ids = Set((1 ... 101).map(String.init))
        let statuses = try await GitHubClient(runner: runner) { true }.resolutionThreads(
            PullRequestAutomation(repositoryPath: "/repo", number: 1, url: url), ids: ids,
        )
        #expect(statuses.keys.sorted() == ["1"])
        #expect(statuses["1"]?.latestCommentID == "last")
        #expect(runner.commands.count == 2)
        let requested = runner.commands.flatMap(\.self).filter { $0.hasPrefix("ids[]=") }
        #expect(requested.sorted() == ids.map { "ids[]=" + $0 }.sorted())
        for arguments in runner.commands {
            let query = try #require(arguments.first { $0.hasPrefix("query=") })
            #expect(query.contains("nodes(ids:") && query.contains("comments(last: 1)"))
            #expect(query.contains("body") == false && query.contains("reviewThreads(") == false)
        }
    }

    @Test
    func `marking and cancelling a loaded thread never contact GitHub`() async throws {
        let root = try TestSupport.temporaryDirectory("local-resolution")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let store = MetadataStore(file: root + "/state.json")
        let requests = PullRequestStore(github: GitHubClient(runner: NoResolutionNetwork()) { true }, store: store)
        let summary = PullRequestSummary(
            number: 7,
            title: "Work",
            url: "https://github.com/o/r/pull/7",
            headBranch: "feature",
            mergeable: "",
            reviewDecision: "",
            checks: "",
            headCommit: "reviewed-head",
        )
        requests.rememberSummary(repositoryPath: "/repo", summary: summary)
        let thread = ReviewThread(
            id: "thread",
            path: "file.swift",
            line: 1,
            isResolved: false,
            comments: [ReviewThreadComment(author: "reviewer", body: "Fix this", id: "comment")],
        )
        try await requests.toggleResolveOnPush(repositoryPath: "/repo", summary: summary, thread: thread)
        let key = PullRequestAutomation.key(for: summary.url)
        #expect(store.load().pullRequestAutomation[key]?.resolutions["thread"] == PendingThreadResolution(
            head: "reviewed-head", commentID: "comment",
        ))
        #expect(requests.resolutionStatus(pullRequestURL: summary.url, threadID: thread.id) == "Marked for resolution")
        let marked = store.load().pullRequestAutomation[key]
        try await requests.markResolveOnPush(repositoryPath: "/another-checkout", summary: summary, thread: thread)
        #expect(store.load().pullRequestAutomation[key] == marked)
        #expect(requests.pendingResolution(pullRequestURL: summary.url, threadID: thread.id))
        #expect(requests.pendingResolution(pullRequestURL: summary.url.uppercased(), threadID: thread.id))
        #expect(requests.pendingResolution(pullRequestURL: summary.url + "0", threadID: thread.id) == false)
        try await requests.toggleResolveOnPush(repositoryPath: "/repo", summary: summary, thread: thread)
        #expect(store.load().pullRequestAutomation[key]?.resolutions.isEmpty == true)
        #expect(requests.resolutionStatus(pullRequestURL: summary.url, threadID: thread.id) == nil)
        try await requests.markResolveOnPush(repositoryPath: "/repo", summary: summary, thread: thread)
        #expect(requests.didSetThreadResolved(thread, repositoryPath: "/repo", number: summary.number) == nil)
        #expect(requests.pendingResolution(pullRequestURL: summary.url, threadID: thread.id) == false)
    }
}

// MARK: - NoResolutionNetwork

private struct NoResolutionNetwork: ProcessRunner {
    func run(
        _ arguments: [String], workingDirectory _: String?, environment _: [String: String], outputLimit _: Int?,
    ) -> ProcessResult {
        Issue.record("A local review action spawned \(arguments.joined(separator: " "))")
        return ProcessResult(status: 1, standardOutput: "", standardError: "Offline")
    }
}
