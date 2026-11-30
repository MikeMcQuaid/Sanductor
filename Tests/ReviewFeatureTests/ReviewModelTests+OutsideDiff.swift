import Foundation
@testable import ReviewFeature
@testable import SanductorData
import SanductorDomain
import TerminalUI
import Testing

extension ReviewModelTests {
    @Test
    func `a confirmed GitHub resolution refreshes even when clearing its local mark fails`() async throws {
        let root = FileManager.default.currentDirectoryPath + "/.test-scratch/resolution-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: root) }
        try await makeRepository(at: root)
        let service = outsideDiffService(root: root, numbers: [7], runner: ResolvedThreadRunner())
        let requests = service.pullRequestReads
        let summary = PullRequestSummary(
            number: 7,
            title: "Review",
            url: "https://github.com/o/r/pull/7",
            headBranch: "main",
            mergeable: "",
            reviewDecision: "",
            checks: "",
            headCommit: "head",
        )
        requests.rememberListing(repositoryPath: root, scope: .branch("main"), summaries: [summary])
        let thread = ReviewThread(id: "thread", path: "file", line: 1, isResolved: false, comments: [
            ReviewThreadComment(author: "reviewer", body: "Fix this", id: "comment"),
        ])
        try await requests.markResolveOnPush(repositoryPath: root, summary: summary, thread: thread)
        let model = ReviewView.reviewModel(
            worktree: Worktree(repositoryName: "repo", repositoryPath: root, branch: "main", path: root),
            git: service.git,
            github: service.github,
            service: service,
        )
        model.threadPullRequestNumber = 7
        model.threads = [thread]
        try FileManager.default.removeItem(atPath: root + "/state")
        try FileManager.default.createDirectory(atPath: root + "/state", withIntermediateDirectories: false)
        let generation = UserDefaults.standard.integer(forKey: UtilityTabTarget.resolutionMarksKey)
        let previous = ErrorLog.shared.entries.last?.id ?? 0
        await model.toggleResolved(thread)
        #expect(model.threads.first { $0.id == thread.id }?.isResolved == true)
        #expect(UserDefaults.standard.integer(forKey: UtilityTabTarget.resolutionMarksKey) > generation)
        #expect(ErrorLog.shared.entries.contains { entry in
            entry.id > previous && entry.isError && entry.message.contains("local Resolve on push mark")
        })
        #expect(requests.pendingResolution(pullRequestURL: summary.url, threadID: thread.id))
    }

    @Test
    func `outside diff resolves follow loaded threads when the branch cache changes`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { try? FileManager.default.removeItem(atPath: root) }
        try await makeRepository(at: root)
        let service = outsideDiffService(root: root, numbers: [7, 8])
        let requests = service.pullRequestReads
        let worktree = Worktree(repositoryName: "repo", repositoryPath: root, branch: "main", path: root)
        let model = ReviewView.reviewModel(
            worktree: worktree, git: service.git, github: service.github, service: service,
        )
        let first = PullRequestSummary(
            number: 7, title: "First", url: "", headBranch: "main", mergeable: "", reviewDecision: "", checks: "",
        )
        let next = PullRequestSummary(
            number: 8, title: "Next", url: "", headBranch: "main", mergeable: "", reviewDecision: "", checks: "",
        )
        requests.rememberListing(repositoryPath: root, scope: .branch("main"), summaries: [first])
        await model.reload()
        let finding = try #require(model.threads.first)
        requests.rememberListing(repositoryPath: root, scope: .branch("main"), summaries: [next])
        await model.toggleResolved(finding)
        #expect(requests.cachedConversation(repositoryPath: root, number: 7).reviewThreads.first?.isResolved == true)
        #expect(requests.cachedConversation(repositoryPath: root, number: 8).reviewThreads.first?.isResolved == false)
        model.reapplyCachedResolutions(pullRequests: requests, repositoryPath: root)
        #expect(model.threads.first?.isResolved == true)
        await model.reloadThreads()
        #expect(model.threadPullRequestNumber == 8)
        #expect(model.threads.first?.isResolved == false)
        requests.rememberListing(repositoryPath: root, scope: .branch("main"), summaries: [first])
        model.reapplyCachedResolutions(pullRequests: requests, repositoryPath: root)
        #expect(model.threads.first?.isResolved == false)
    }

    private func outsideDiffService(
        root: String, numbers: [Int], runner githubRunner: any ProcessRunner = OutsideDiffRunner(),
    ) -> SessionService {
        let paths = WorkspacePaths(
            hostUser: "test", sharedWorkspace: root, sandboxHome: root, metadataFile: root + "/state",
        )
        let store = MetadataStore(file: paths.metadataFile)
        let event = ReviewComment(
            id: 1,
            author: "coderabbitai[bot]",
            body: "<details><summary>Outside diff comments (1)</summary>\n\n"
                + "**README.md:1**: Check this.\n\n</details>",
            kind: "COMMENTED",
            authorType: "Bot",
        )
        for number in numbers {
            let key = PullRequestStore.conversationKey(repositoryPath: root, number: number)
            store.update { metadata in
                metadata.conversationCache[key] = CachedConversation(events: [event])
                metadata.fetchedAt[key] = Date()
            }
        }
        let runner = FoundationProcessRunner()
        return SessionService(
            paths: paths,
            git: GitClient(runner: runner),
            herdr: HerdrClient(runner: runner, launcher: SandvaultLauncher(hostUser: "test"), isInsideSandbox: true),
            github: GitHubClient(runner: githubRunner) { true },
            transcripts: TranscriptReader(),
            spool: EventSpool(directory: paths.eventsDirectory),
            store: store,
            runners: [],
        )
    }
}

// MARK: - ResolvedThreadRunner

private struct ResolvedThreadRunner: ProcessRunner {
    func run(
        _ arguments: [String], workingDirectory _: String?, environment _: [String: String], outputLimit _: Int?,
    ) -> ProcessResult {
        let output =
            if arguments.contains("get-url") {
                "https://github.com/o/r.git"
            } else if arguments.contains(where: { $0.contains("reviewThreads(first:") }) {
                #"{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":["#
                    + #"{"id":"thread","path":"file","line":1,"isResolved":true,"comments":{"nodes":[]}}]}}}}}"#
            } else if arguments.contains("title,body,headRefName") {
                #"{"title":"Review","body":""}"#
            } else {
                "[]"
            }
        return ProcessResult(status: 0, standardOutput: output, standardError: "")
    }
}

// MARK: - OutsideDiffRunner

private struct OutsideDiffRunner: ProcessRunner {
    func run(
        _ arguments: [String], workingDirectory _: String?, environment _: [String: String], outputLimit _: Int?,
    ) -> ProcessResult {
        Issue.record("Unexpected GitHub request: \(arguments)")
        return ProcessResult(status: 1, standardOutput: "", standardError: "Offline")
    }
}
