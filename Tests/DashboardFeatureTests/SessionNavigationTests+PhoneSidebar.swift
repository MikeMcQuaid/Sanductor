@testable import DashboardFeature
import Foundation
import SanductorDomain
import Testing

extension SessionNavigationTests {
    @Test(arguments: [SidebarStatus.ciFailing, .removedFromMergeQueue])
    func `phone PR projection uses the cached host sidebar status without fetching`(status: SidebarStatus) throws {
        let fixture = Fixture()
        defer { fixture.close() }
        fixture.model.groups[0].items[0] = fixture.model.groups[0].items[0].with(session: AgentSession(
            name: "session", agent: .codexCLI, status: .running, paneID: "pane",
        ))
        var summary = PullRequestSummary(
            number: 42,
            title: "Private title",
            url: "https://github.com/owner/repo/pull/42",
            headBranch: "main",
            mergeable: "CONFLICTING",
            reviewDecision: "CHANGES_REQUESTED",
            checks: "FAILURE",
            body: "Private body",
        )
        fixture.model.pullRequests.rememberBranchSummary(
            summary, repositoryPath: fixture.repository.path, branch: "main",
        )
        if status == .removedFromMergeQueue {
            let removal = MergeQueueRemoval(id: "attempt", createdAt: Date(), reason: "failed_checks")
            summary.history = .init(changedAt: removal.createdAt, queueRemoval: removal)
            fixture.model.pullRequests.rememberSummary(repositoryPath: fixture.repository.path, summary: summary)
        }
        #expect(fixture.model.statusGroups.first?.status == status)
        fixture.model.cacheSidebar(fixture.model.groups)
        let file = URL(filePath: fixture.root + "/shared/sanductor/sidebar-sanductor-dev.json")
        let data = try Data(contentsOf: file)
        let sidebar = try JSONDecoder().decode([SidebarRepository].self, from: data)
        #expect(sidebar.first?.entries.first?.pullRequest == SidebarPullRequest(summary))
        #expect(String(data: data, encoding: .utf8)?.contains("Private") == false)
        #expect(sidebar.first?.entries.first?.pullRequest?.details != nil)
        #expect(sidebar.first?.entries.first?.status == status)

        fixture.model.pullRequests.rememberBranchSummary(nil, repositoryPath: fixture.repository.path, branch: "main")
        fixture.model.cacheSidebar(fixture.model.groups)
        #expect(try JSONDecoder()
            .decode([SidebarRepository].self, from: Data(contentsOf: file))
            .first?
            .entries
            .first?
            .pullRequest == nil)
    }

    @Test
    func `phone sidebar publishes public owners and ordered worktrees only when changed`() throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let original = try #require(fixture.model.groups.first?.items.first).with(session: AgentSession(
            name: "session", agent: nil, status: .running, paneID: "pane",
        ))
        let host = WorktreeItem(
            worktree: Worktree(
                repositoryName: "repo",
                repositoryPath: fixture.repository.path,
                branch: "Private directory",
                path: "/private/directory",
                isHostDirectory: true,
            ),
            session: nil,
            isDirty: false,
            aheadOfUpstream: nil,
        )
        let groups = [
            RepositoryGroup(
                repository: Repository(name: "repo", path: fixture.repository.path, fullName: "Homebrew/remote-name"),
                items: [original, host],
                defaultBranch: "main",
            ),
        ]
        fixture.model.groups = groups
        fixture.model.cacheSidebar(groups)
        let file = fixture.root + "/shared/sanductor/sidebar-sanductor-dev.json"
        let data = try Data(contentsOf: URL(filePath: file))
        #expect(data.last == UInt8(ascii: "\n"))
        let sidebar = try JSONDecoder().decode([SidebarRepository].self, from: data)
        #expect(sidebar.map(\.name) == ["repo"])
        let repo = try #require(sidebar.first)
        #expect(repo.fullName == "Homebrew/remote-name" && repo.owner == "Homebrew")
        #expect(repo.defaultBranch == "main" && repo.worktrees == [fixture.repository.path])
        #expect(repo.entries.map(\.target) == [SidebarTarget(original.worktree)])
        let row = try #require(repo.entries.first)
        #expect(row.status == .defaultBranch && row.paneID == "pane" && row.hasUnpushedCommits == false)
        #expect(row.lastEventAt == Date(timeIntervalSince1970: TimeInterval(original.lastActivityAt)))
        #expect(FileManager.default.fileExists(
            atPath: fixture.root + "/shared/sanductor/sidebar-sanductor.json",
        ) == false)

        let timestamp = Date(timeIntervalSince1970: 1)
        try FileManager.default.setAttributes([.modificationDate: timestamp], ofItemAtPath: file)
        fixture.model.cacheSidebar(groups)
        #expect(try FileManager.default.attributesOfItem(atPath: file)[.modificationDate] as? Date == timestamp)

        fixture.model.cacheSidebar([])
        #expect(try JSONDecoder().decode([SidebarRepository].self, from: Data(contentsOf: URL(filePath: file))).isEmpty)
    }

    @Test(arguments: [SessionStatus.running, .finished])
    func `phone snapshot removes worktree details when its live pane closes`(status: SessionStatus) throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let original = try #require(fixture.model.groups.first?.items.first)
        fixture.model.groups[0].items[0] = original.with(session: AgentSession(
            name: "session", agent: .codexCLI, status: status, paneID: "pane",
        ))
        fixture.model.cacheSidebar(fixture.model.groups)
        #expect(fixture.model.publishedSidebar.first?.entries.count == 1)
        #expect(fixture.model.publishedSidebar.first?.worktrees == [original.worktree.path])

        fixture.model.groups[0].items = [original]
        fixture.model.cacheSidebar(fixture.model.groups)
        let file = URL(filePath: fixture.root + "/shared/sanductor/sidebar-sanductor-dev.json")
        let stopped = try JSONDecoder().decode([SidebarRepository].self, from: Data(contentsOf: file))
        #expect(stopped.first?.entries.isEmpty == true)
        #expect(stopped.first?.worktrees.isEmpty == true)
        #expect(stopped.first?.name == fixture.repository.name)
        #expect(fixture.model.store.load().cachedSidebar.first?.worktrees.count == 1)
    }
}
