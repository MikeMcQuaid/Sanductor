import Foundation
@testable import MobileFeature
import SanductorDomain
import SanductorRemote
import Testing

struct MobileSidebarTests {
    @Test(arguments: ["pane", "replacement"])
    func `a branch change keeps only the same pane's transcript`(paneID: String) {
        let entry = SidebarEntry(
            target: SidebarTarget(repository: "repo", repositoryPath: "/repo", branch: "old", path: "/tree"),
            status: .idleAgent,
            activity: .idle,
            block: nil,
            paneID: paneID,
            transcriptPath: "/saved.jsonl",
        )
        let sidebar = [SidebarRepository(name: "repo", owner: nil, worktrees: ["/tree"], entries: [entry])]
        let session = MobileSession(
            id: "pane",
            name: "agent",
            repository: "repo",
            branch: "new",
            agent: .codexCLI,
            activity: .working,
            directory: "/tree",
        )
        #expect(session.sidebarEntry(in: sidebar)?.transcriptPath == (paneID == "pane" ? "/saved.jsonl" : nil))
    }

    @Test(arguments: ["work", "other"], [AgentActivity.idle, .working])
    func `phone PR links follow the branch independently of agent activity`(branch: String, activity: AgentActivity) {
        let pullRequest = SidebarPullRequest(PullRequestSummary(
            number: 42,
            title: "",
            url: "https://github.com/owner/repo/pull/42",
            headBranch: "work",
            mergeable: "",
            reviewDecision: "APPROVED",
            checks: "SUCCESS",
        ))
        let sidebar = [
            SidebarRepository(name: "repo", owner: "owner", worktrees: ["/tree"], entries: [
                SidebarEntry(
                    target: SidebarTarget(repository: "repo", repositoryPath: "/repo", branch: "work", path: "/tree"),
                    status: .idleAgent,
                    activity: .idle,
                    block: nil,
                    pullRequest: pullRequest,
                    stackStanding: StackStanding(position: 2, height: 3),
                    isAutofixRunning: true,
                ),
            ]),
        ]
        let session = MobileSession(
            id: "pane",
            name: "agent",
            repository: "repo",
            branch: branch,
            agent: .codexCLI,
            activity: activity,
            directory: "/tree",
        )
        #expect(session.sidebarEntry(in: sidebar)?.pullRequest == (branch == "work" ? pullRequest : nil))
        #expect(session.sidebarEntry(in: sidebar)?.stackStanding == (branch == "work"
                ? StackStanding(position: 2, height: 3) : nil))
        #expect(session.sidebarEntry(in: sidebar)?.feedbackPhase == (branch == "work" ? .watching : nil))
        #expect(session.sidebarEntry(in: [])?.pullRequest == nil)
    }

    @Test(arguments: [FeedbackLoopPhase?.none, .watching, .preparing, .fixing, .off])
    func `phone keeps the host phase and recognises an older running loop`(phase: FeedbackLoopPhase?) {
        let entry = SidebarEntry(
            target: SidebarTarget(repository: "repo", repositoryPath: "/repo", branch: "work", path: "/tree"),
            status: .idleAgent,
            activity: .working,
            block: nil,
            isAutofixRunning: phase == nil,
            feedbackPhase: phase,
        )
        let sidebar = [SidebarRepository(name: "repo", owner: nil, worktrees: ["/tree"], entries: [entry])]
        let session = MobileSession(
            id: "pane",
            name: "agent",
            repository: "repo",
            branch: "work",
            agent: .codexCLI,
            activity: .working,
            directory: "/tree",
        )
        let projected = session.sidebarEntry(in: sidebar)
        #expect(projected?.feedbackPhase == (phase ?? .watching))
        #expect((projected?.isAutofixRunning == true) == (phase != .off))
    }

    @Test
    func `a future host phase leaves the session browsable on an older phone`() throws {
        let wire = """
        {"target":{"repository":"repo","repositoryPath":"/repo","branch":"work","path":"/tree"},
         "status":"Working","isAutofixRunning":true,"feedbackPhase":"A future phase"}
        """
        let entry = try JSONDecoder().decode(SidebarEntry.self, from: Data(wire.utf8))
        #expect(entry.feedbackPhase == .watching)
    }

    @Test
    func `phone visibility follows the Mac snapshot without local working hours`() {
        let model = MobileModel(configuration: SSHConfiguration())
        let session = MobileSession(
            id: "pane", name: "agent", repository: "work-repo", branch: "main", agent: .codexCLI, activity: .working,
        )
        model.allRepositories = ["Work Repo", "personal"]
        model.allSessions = [session]
        model.selection = session
        model.sidebar = [SidebarRepository(name: "Work Repo", owner: "work", worktrees: [], isHidden: true)]
        #expect(model.repositories == ["personal"])
        #expect(model.sessions.isEmpty)
        #expect(model.selection == nil)
        #expect(model.allSessions == [session])
        model.sidebar = [SidebarRepository(name: "Work Repo", owner: "work", worktrees: [], isHidden: false)]
        #expect(model.repositories == ["Work Repo", "personal"])
        #expect(model.sessions == [session])
    }

    @Test(arguments: [
        ("trunk", SidebarStatus.defaultBranch),
        ("feature", .branch),
        ("trunk", .worktree),
    ], [AgentKind?.none, .codexCLI])
    func `phone idle groups follow live branch switches and keep agents separate`(
        scenario: (String, SidebarStatus), agent: AgentKind?,
    ) {
        let path = scenario.1 == .worktree ? "/tree" : "/repo"
        let target = SidebarTarget(repository: "repo", repositoryPath: "/repo", branch: "old", path: path)
        let sidebar = [
            SidebarRepository(name: "repo-", owner: nil, worktrees: ["/other"]),
            SidebarRepository(
                name: "repo",
                owner: nil,
                worktrees: [path],
                entries: [SidebarEntry(target: target, status: .idleAgent, activity: .idle, block: nil)],
                defaultBranch: "trunk",
            ),
        ]
        let session = MobileSession(
            id: "pane",
            name: "session",
            repository: "repo",
            branch: scenario.0,
            agent: agent,
            activity: .idle,
            directory: path,
        )
        #expect(session.sidebarEntry(in: sidebar)?.status == (agent == nil ? scenario.1 : .idleAgent))
    }

    @Test(arguments: [AgentKind?.none, .codexCLI], [SidebarStatus.worktree, .idleAgent])
    func `idle phone panes use their own agent rather than another pane in the worktree`(
        agent: AgentKind?, projected: SidebarStatus,
    ) {
        let target = SidebarTarget(repository: "repo", repositoryPath: "/repo", branch: "work", path: "/tree")
        let sidebar = [
            SidebarRepository(name: "repo", owner: nil, worktrees: ["/tree"], entries: [
                SidebarEntry(target: target, status: projected, activity: .idle, block: nil),
            ]),
        ]
        let session = MobileSession(
            id: "pane",
            name: "session",
            repository: "repo",
            branch: "work",
            agent: agent,
            activity: .idle,
            directory: "/tree",
        )
        #expect(session.sidebarEntry(in: sidebar)?.status == (agent == nil ? .worktree : .idleAgent))
        #expect(session.sidebarStatus() == (agent == nil ? .branch : .idleAgent))
    }

    @Test
    func `a completed turn aged into idle on the Mac stays idle on the phone`() {
        let target = SidebarTarget(repository: "repo", repositoryPath: "/repo", branch: "work", path: "/tree")
        let sidebar = [
            SidebarRepository(name: "repo", owner: nil, worktrees: ["/tree"], entries: [
                SidebarEntry(target: target, status: .idleAgent, activity: .done, block: nil),
            ]),
        ]
        let session = MobileSession(
            id: "pane",
            name: "agent",
            repository: "repo",
            branch: "work",
            agent: .codexCLI,
            activity: .done,
            directory: "/tree",
        )
        #expect(session.sidebarStatus() == .done)
        #expect(session.sidebarEntry(in: sidebar)?.status == .idleAgent)
    }

    @Test(arguments: [WorkBlock.Scope.branch, .worktree])
    func `phone branch switches retain only worktree scoped blocks`(scope: WorkBlock.Scope) throws {
        let target = SidebarTarget(repository: "repo", repositoryPath: "/repo", branch: "old", path: "/tree")
        let block = WorkBlock(target: target, scope: scope, dependency: .note("Wait"))
        let sidebar = [
            SidebarRepository(name: "repo", owner: nil, worktrees: ["/tree"], entries: [
                SidebarEntry(target: target, status: .blocked, activity: .idle, block: block),
            ]),
        ]
        let session = MobileSession(
            id: "pane",
            name: "agent",
            repository: "repo",
            branch: "new",
            agent: .codexCLI,
            activity: .working,
            directory: "/tree",
        )
        let entry = try #require(session.sidebarEntry(in: sidebar))
        #expect(entry.target.branch == "new")
        #expect(entry.block == (scope == .worktree ? block : nil))
        #expect(entry.status == (scope == .worktree ? .blocked : .working))
    }

    @Test(arguments: [AgentActivity.idle, .working])
    func `phone uses host PR status until the live agent changes`(activity: AgentActivity) {
        let target = SidebarTarget(repository: "repo", repositoryPath: "/repo", branch: "work", path: "/tree")
        let sidebar = [
            SidebarRepository(name: "repo", owner: nil, worktrees: ["/tree"], entries: [
                SidebarEntry(target: target, status: .ciFailing, activity: .idle, block: nil),
            ]),
        ]
        let session = MobileSession(
            id: "pane",
            name: "agent",
            repository: "repo",
            branch: "work",
            agent: .codexCLI,
            activity: activity,
            directory: "/tree",
        )
        #expect(session.sidebarEntry(in: sidebar)?.status == (activity == .idle ? .ciFailing : .working))
        #expect(session.sidebarEntry(in: []) == nil)
    }
}
