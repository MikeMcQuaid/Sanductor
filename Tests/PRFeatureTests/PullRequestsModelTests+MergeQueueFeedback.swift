import AppKit
@testable import PRFeature
@testable import SanductorData
import SanductorDomain
import SwiftUI
import TerminalUI
import Testing

extension PullRequestsModelTests {
    @Test(arguments: ["OPEN", "QUEUED", "MERGED"])
    func `the conversation keeps earlier removals and omits successful merges`(state: String) async throws {
        let model = makeModel(runner: QueueCheckRunner(pages: []))
        var pullRequest = summary(7, head: "feature", state: state == "QUEUED" ? "OPEN" : state)
        pullRequest.isQueued = state == "QUEUED"
        let manual = MergeQueueRemoval(id: "first", createdAt: .distantPast, reason: "manual")
        let failure = MergeQueueRemoval(id: "second", createdAt: .now, reason: "failed_checks")
        let merged = MergeQueueRemoval(id: "third", createdAt: .now, reason: "merged")
        if state != "MERGED" {
            let latest = pullRequest.isQueued ? failure : merged
            pullRequest.history = PullRequestStateHistory(changedAt: latest.createdAt, queueRemoval: latest)
        }
        let key = PullRequestStore.conversationKey(repositoryPath: model.repository.path, number: pullRequest.number)
        model.store.update { metadata in
            metadata.conversationCache[key] = CachedConversation(
                queueRemovals: state == "MERGED" ? [merged, failure, manual] : [failure, manual],
            )
            metadata.fetchedAt[key] = .now
        }
        let view = PullRequestConversationView(
            model: model,
            summary: pullRequest,
            github: model.github,
            repositoryPath: model.repository.path,
            number: pullRequest.number,
            seededBody: "",
            localReview: nil,
            localWorktreePath: nil,
            onToggleLocalResolved: { _ in Issue.record("Unexpected local resolution") },
            reloadToken: 0,
            onResolvedChanged: { Issue.record("Unexpected resolution") },
            onThreadsChanged: { #expect($0 == 0) },
            onReviewEventsChanged: { Issue.record("Unexpected review event") },
        )
        let host = NSHostingView(rootView: view.frame(width: 500, height: 240))
        let window = NSWindow()
        window.contentView = host
        func copyButtons(in view: NSView) -> Int {
            if view.toolTip == "Copy queue feedback with failing checks and available job logs" {
                return view.enclosingScrollView == nil ? 0 : 1
            }
            return view.subviews.map { copyButtons(in: $0) }.reduce(0, +)
        }
        for _ in 0 ..< 50 {
            host.layoutSubtreeIfNeeded()
            if copyButtons(in: host) == 2 {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(copyButtons(in: host) == 2)
    }

    @Test
    func `copied queue feedback follows the removal across pages and keeps external failures`() async {
        let checkPages = [
            """
            {"oid":"queue-sha","checks":[
              {"name":"build","status":"COMPLETED","conclusion":"SUCCESS"},
              {"name":"cancelled","status":"COMPLETED","conclusion":"CANCELLED"},
              {"name":"tests","status":"COMPLETED","conclusion":"FAILURE",
               "detailsUrl":"https://github.com/o/r/actions/runs/1/job/2"}]}
            """,
            """
            {"oid":"queue-sha","checks":[
              {"context":"external","state":"ERROR","targetUrl":"https://ci.example.com/3"},
              {"name":"expired","status":"COMPLETED","conclusion":"TIMED_OUT",
               "detailsUrl":"https://github.com/o/r/actions/runs/4/job/5"}]}
            """,
        ]
        let model = makeModel(runner: QueueCheckRunner(pages: checkPages))
        model.fetchCheckLog = { check, failedStepsOnly in
            #expect(failedStepsOnly)
            if check.jobID == 5 {
                throw GitHubClient.JobLogUnavailable()
            }
            #expect(check.jobID == 2)
            return CheckLogDocument("test failure detail")
        }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(await model.copyQueueFeedback(
            MergeQueueRemoval(id: "event-id", createdAt: .distantPast, reason: "failed status checks"),
            for: summary(7, head: "branch"),
            to: ClipboardCopy(to: pasteboard, clearing: true),
        ))
        let text = pasteboard.string(forType: .string) ?? ""
        #expect(text.contains("failed status checks"))
        #expect(text.contains("Merge-group commit queue-sha"))
        #expect(text.contains("## tests (Failed)\nhttps://github.com/o/r/actions/runs/1/job/2\ntest failure detail"))
        #expect(text.contains("## external (Error)\nhttps://ci.example.com/3"))
        #expect(text.contains("Log unavailable"))
        #expect(text.contains("## cancelled (Cancelled)"))
        #expect(text.contains("## build") == false)
    }

    @Test(arguments: [nil, "merge conflict"])
    func `a removal without a commit can still be copied`(reason: String?) async {
        let model = makeModel(runner: QueueCheckRunner(pages: [#"{"oid":null,"checks":[]}"#]))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(await model.copyQueueFeedback(
            MergeQueueRemoval(id: "event-id", createdAt: .now, reason: reason),
            for: summary(7, head: "branch"),
            to: ClipboardCopy(to: pasteboard, clearing: true),
        ))
        let text = pasteboard.string(forType: .string) ?? ""
        #expect(text.contains(reason ?? "GitHub provided no reason."))
        #expect(text.contains("GitHub did not provide the merge-group commit."))
    }
}

// MARK: - QueueCheckRunner

private struct QueueCheckRunner: ProcessRunner {
    let pages: [String]

    nonisolated func run(
        _ arguments: [String], workingDirectory _: String?, environment _: [String: String], outputLimit _: Int?,
    ) -> ProcessResult {
        #expect(arguments.starts(with: ["gh", "api", "graphql", "--paginate"]))
        #expect(arguments.contains("id=event-id"))
        let query = arguments.first { $0.hasPrefix("query=") } ?? ""
        #expect(query.contains("beforeCommit"))
        #expect(query.contains("after: $endCursor"))
        return ProcessResult(
            status: 0,
            standardOutput: pages.lazy.map { $0.replacing("\n", with: "") }.joined(separator: "\n"),
            standardError: "",
        )
    }
}
