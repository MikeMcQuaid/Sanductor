import AppKit
@testable import DashboardFeature
import Foundation
@testable import SanductorData
import SanductorDomain
import Testing

extension SessionNavigationTests {
    @Test(arguments: [0, 1, nil] as [Int?], [false, true])
    func `only an external push needs a fresh published head for marked reviews`(ahead: Int?, inApp: Bool) throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let model = fixture.model
        let worktree = try #require(model.groups.first?.items.first?.worktree)
        let summary = PullRequestSummary(
            number: 7,
            title: "Work",
            url: "https://github.com/o/r/pull/7",
            headBranch: worktree.branch,
            mergeable: "",
            reviewDecision: "",
            checks: "",
        )
        let path = worktree.repositoryPath
        model.pullRequests.rememberBranchSummary(summary, repositoryPath: path, branch: worktree.branch)
        try model.pullRequests.updateAutomation(repositoryPath: path, summary: summary) { state in
            state.resolutions["thread"] = .init(head: "previous", commentID: "comment")
        }
        let key = PullRequestStore.summaryKey(repositoryPath: path, number: summary.number)
        model.store.update { $0.fetchedAt[key] = Date() }
        if inApp {
            model.pullRequests.recordPush(in: worktree, tips: [worktree.branch: "tip"])
        }
        func groups(_ commits: Int?) -> [RepositoryGroup] {
            let item = WorktreeItem(worktree: worktree, session: nil, isDirty: false, aheadOfUpstream: commits)
            return [RepositoryGroup(repository: fixture.repository, items: [item])]
        }
        model.notifyChanges(from: groups(2), to: groups(ahead))
        #expect((model.store.load().fetchedAt[key] == nil) == (ahead == 0 && inApp == false))
        #expect(model.pullRequests.pendingResolution(pullRequestURL: summary.url, threadID: "thread"))
    }

    @Test
    func `manual repository refresh reloads its required jobs`() async {
        _ = NSApplication.shared
        let fixture = Fixture()
        defer { fixture.close() }
        let model = fixture.model
        let path = fixture.repository.path
        model.store.update { metadata in
            for repository in [path, path + "-other"] {
                let key = PullRequestStore.requiredChecksKey(repositoryPath: repository, branch: "main")
                metadata.requiredChecksCache[key] = ["old-job"]
                metadata.fetchedAt[key] = Date()
            }
        }
        #expect(await model.pullRequests.requiredChecks(repositoryPath: path, branch: "main") == ["old-job"])

        await model.refreshRepository(path: path)

        #expect(await model.pullRequests.requiredChecks(repositoryPath: path, branch: "main")?.isEmpty == true)
        #expect(await model.pullRequests.requiredChecks(repositoryPath: path + "-other", branch: "main") == ["old-job"])
    }

    @Test
    func `the sidebar follows a replacement PR and queue changes from the shared store`() async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let model = fixture.model
        let item = try #require(model.groups.first?.items.first)
        let old = PullRequestSummary(
            number: 7,
            title: "Old",
            url: "",
            headBranch: "main",
            mergeable: "",
            reviewDecision: "",
            checks: "",
            state: "OPEN",
        )
        model.pullRequests.rememberBranchSummary(old, repositoryPath: fixture.repository.path, branch: "main")
        await model.refreshStalePullRequests(forcing: [])
        let fresh = PullRequestSummary(
            number: 8,
            title: "New",
            url: "",
            headBranch: "main",
            mergeable: "",
            reviewDecision: "",
            checks: "",
            state: "OPEN",
        )
        model.pullRequests.rememberBranchSummary(fresh, repositoryPath: fixture.repository.path, branch: "main")
        model.store.update { $0.queuedCache[fixture.repository.path] = [8] }

        #expect(model.pullRequest(for: item)?.number == 8)
        #expect(model.pullRequest(for: item)?.isQueued == true)
    }

    @Test(arguments: [false, true])
    func `sidebar tracks the worktree's local and PR loops until completion`(local: Bool) throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let model = fixture.model
        let item = try #require(model.groups.first?.items.first).with(session: AgentSession(
            name: "session", agent: .codexCLI, status: .running, paneID: "pane",
        ))
        model.groups[0].items[0] = item
        model.cacheSidebar(model.groups)
        let summary = PullRequestSummary(
            number: 7,
            title: "Work",
            url: "https://github.com/upstream/repo/pull/7",
            headBranch: item.worktree.branch,
            mergeable: "",
            reviewDecision: "",
            checks: "",
            state: "OPEN",
        )
        model.pullRequests.rememberBranchSummary(
            summary, repositoryPath: item.worktree.repositoryPath, branch: item.worktree.branch,
        )
        let url = local ? "local:" + item.worktree.path : summary.url
        var state = PullRequestAutomation(repositoryPath: item.worktree.repositoryPath, number: 7, url: url)
        let key = PullRequestAutomation.key(for: url)
        #expect(model.feedbackStatus(for: item) == nil)
        state.startLoop()
        model.store.update { $0.pullRequestAutomation[key] = state }
        #expect(model.feedbackStatus(for: item) == state.statusSummary)
        model.pullRequestCacheDidChange()
        #expect(model.publishedSidebar.first?.entries.first?.feedbackPhase == .watching)
        state.preparingThreadIDs = []
        model.store.update { $0.pullRequestAutomation[key] = state }
        model.pullRequestCacheDidChange()
        #expect(model.publishedSidebar.first?.entries.first?.feedbackPhase == .preparing)
        state.preparingThreadIDs = nil
        state.isAutomatic = false
        state.loopResult = .finished
        model.store.update { $0.pullRequestAutomation[key] = state }
        #expect(model.feedbackStatus(for: item) == nil)
        model.pullRequestCacheDidChange()
        #expect(model.publishedSidebar.first?.entries.first?.isAutofixRunning == nil)
        state = PullRequestAutomation(repositoryPath: "/another-checkout", number: 7, url: url)
        state.startLoop()
        model.store.update { $0.pullRequestAutomation[key] = state }
        #expect(model.feedbackStatus(for: item) == nil)
    }
}
