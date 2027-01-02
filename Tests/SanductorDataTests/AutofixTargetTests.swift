@testable import SanductorData
import SanductorDomain
import Testing

struct AutofixTargetTests {
    @Test(arguments: ["main", "stack-parent", "stack-child"])
    func `only the checked-out non-default stack branch can receive feedback`(branch: String) {
        let repository = Repository(name: "repo", path: "/repo")
        let worktree = Worktree(
            repositoryName: "repo", repositoryPath: "/repo", branch: "stack-child", path: "/worktree",
        )
        let session = AgentSession(
            name: "running", agent: .claudeCode, status: .running, paneID: "pane", activity: .done,
        )
        let item = WorktreeItem(
            worktree: worktree, session: session, isDirty: false, aheadOfUpstream: 0,
        )
        let group = RepositoryGroup(repository: repository, items: [item], defaultBranch: "main")
        let summary = PullRequestSummary(
            number: 1, title: "Stack", url: "pr", headBranch: branch, mergeable: "", reviewDecision: "", checks: "",
        )
        let state = PullRequestAutomation(repositoryPath: repository.path, number: 1, url: "pr")
        #expect((SessionService.automationTarget(state, summary: summary, groups: [group]) != nil)
            == (branch == "stack-child"))
        let unknown = RepositoryGroup(repository: repository, items: [item])
        #expect(SessionService.automationTarget(state, summary: summary, groups: [unknown]) == nil)
        let closed = RepositoryGroup(repository: repository, items: [item.withoutSession()], defaultBranch: "main")
        #expect(SessionService.automationTarget(state, summary: summary, groups: [closed]) == nil)
    }

    @Test
    func `a loop's worktree is found without an agent, by branch or by its own path`() {
        let repository = Repository(name: "repo", path: "/repo")
        let items = ["main", "feature"].map { branch in
            WorktreeItem(
                worktree: Worktree(
                    repositoryName: "repo", repositoryPath: "/repo", branch: branch, path: "/worktrees/" + branch,
                ),
                session: nil,
                isDirty: false,
                aheadOfUpstream: 0,
            )
        }
        let groups = [RepositoryGroup(repository: repository, items: items, defaultBranch: "main")]
        let remote = PullRequestAutomation(repositoryPath: repository.path, number: 1, url: "pr")
        #expect(SessionService.automationItem(remote, headBranch: "feature", groups: groups) == items[1])
        #expect(SessionService.automationItem(remote, headBranch: "main", groups: groups) == nil)
        #expect(SessionService.automationItem(remote, headBranch: nil, groups: groups) == nil)
        var local = PullRequestAutomation(repositoryPath: repository.path, number: 0, url: "local")
        local.localWorktreePath = "/worktrees/feature"
        #expect(SessionService.automationItem(local, headBranch: nil, groups: groups) == items[1])
        local.localWorktreePath = "/worktrees/main"
        #expect(SessionService.automationItem(local, headBranch: nil, groups: groups) == nil)
    }
}
