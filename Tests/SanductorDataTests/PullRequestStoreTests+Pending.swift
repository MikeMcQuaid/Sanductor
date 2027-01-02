import Foundation
@testable import SanductorData
import SanductorDomain
import Testing

/// What a push paints into the caches before GitHub has seen it.
extension PullRequestStoreTests {
    @Test
    func `pinning bypasses a recent summary and never falls back to its head`() async throws {
        let file = try TestSupport.temporaryDirectory("pr-pin") + "/state.json"
        let runner = RecordingRunner()
        let store = PullRequestStore(
            github: GitHubClient(runner: runner) { true }, store: MetadataStore(file: file),
        )
        runner.standardOutput = """
        {"number":7,"title":"Old","url":"https://github.com/example/repo/pull/7","headRefName":"work",
        "headRefOid":"old","state":"OPEN","statusCheckRollup":[]}
        """
        #expect(try await store.summary(repositoryPath: "/repo", number: 7)?.headCommit == "old")
        runner.standardOutput = runner.standardOutput.replacing("old", with: "published")
        #expect(try await store.summary(repositoryPath: "/repo", number: 7)?.headCommit == "old")
        #expect(try await store.summary(repositoryPath: "/repo", number: 7, fresh: true)?.headCommit == "published")
        runner.standardOutput = ""
        #expect(try await store.summary(repositoryPath: "/repo", number: 7, fresh: true) == nil)
        #expect(store.cachedSummary(repositoryPath: "/repo", number: 7)?.headCommit == "published")
    }

    @Test(arguments: [GitHubClient.ListScope.mine, .open, .branch("upper")], [false, true])
    func `a stack push finds only its destination in other listings`(scope: GitHubClient.ListScope, fork: Bool) throws {
        let file = try TestSupport.temporaryDirectory("pr-store-wide") + "/state.json"
        let store = PullRequestStore(github: GitHubClient(runner: RecordingRunner()), store: MetadataStore(file: file))
        let rows = ["fork/repo", "owner/repo"].enumerated().map { number, repository in
            PullRequestSummary(
                number: number + 1,
                title: "Work",
                url: "https://github.com/owner/repo/pull/" + String(number + 1),
                headBranch: "upper",
                mergeable: "",
                reviewDecision: "",
                checks: "SUCCESS",
                baseBranch: "lower",
                headCommit: "old",
                headRepository: repository,
            )
        }
        let wrong = rows[fork ? 1 : 0]
        if scope != .open {
            store.rememberBranchSummary(wrong, repositoryPath: "/repo", branch: "upper")
            store.rememberListing(repositoryPath: "/repo", scope: .branch("upper"), summaries: [wrong])
        }
        store.rememberListing(repositoryPath: "/repo", scope: scope, summaries: rows)
        for row in rows {
            store.rememberSummary(repositoryPath: "/repo", summary: row)
        }
        let tree = Worktree(repositoryName: "repo", repositoryPath: "/repo", branch: "lower", path: "/tree")
        store.recordPush(
            in: tree,
            tips: ["lower": "one", "upper": "two"],
            destination: fork ? .fork(owner: "Fork") : .origin,
            pinDescriptionsByDefault: true,
        )
        let listed = try #require(store.cachedListing(repositoryPath: "/repo", scope: scope))
        let pushed = fork ? 1 : 2
        for row in listed {
            let key = PullRequestAutomation.key(for: row.url)
            let pin = store.store.load().pullRequestAutomation[key]?.pinnedDescription
            #expect(pin?.head == (row.number == pushed ? "old" : nil))
            #expect(row.checks == (row.number == pushed ? "PENDING" : "SUCCESS"))
            let cached = store.cachedSummary(repositoryPath: "/repo", number: row.number)
            #expect(cached?.headCommit == (row.number == pushed ? "two" : "old"))
        }
        #expect(store.branchSummary(repositoryPath: "/repo", branch: "upper")?.number == pushed)
    }

    @Test(arguments: [true, false], ["stale", "enriched", "confirmed"])
    func `the first listing after a push binds only its destination`(fork: Bool, response: String) throws {
        let file = try TestSupport.temporaryDirectory("pr-store-first") + "/state.json"
        let store = PullRequestStore(github: GitHubClient(runner: RecordingRunner()), store: MetadataStore(file: file))
        let tree = Worktree(repositoryName: "repo", repositoryPath: "/repo", branch: "feature", path: "/tree")
        if response == "enriched" {
            store.rememberSummary(repositoryPath: "/repo", summary: Self.greenAtOldHead)
        }
        let head = response == "confirmed" ? "old" : "sent"
        store.recordPush(in: tree, tips: ["feature": head], destination: fork ? .fork(owner: "fork") : .origin)
        var matching = Self.greenAtOldHead
        matching.headRepository = fork ? "fork/repo" : "owner/repo"
        let other = PullRequestSummary(
            number: 8,
            title: "Other",
            url: "https://github.com/owner/repo/pull/8",
            headBranch: "feature",
            mergeable: "",
            reviewDecision: "",
            checks: "SUCCESS",
            headCommit: "old",
            headRepository: fork ? "owner/repo" : "fork/repo",
        )
        let rows = store.rememberListing(repositoryPath: "/repo", scope: .open, summaries: [other, matching])
        if response == "confirmed" {
            #expect(store.summary(for: tree) == matching)
            #expect(store.pendingHead(for: tree) == nil)
            return
        }
        #expect(store.summary(for: tree)?.checks == "PENDING")
        #expect(rows.map(\.checks) == ["SUCCESS", "PENDING"])
        #expect(rows.last?.headCommit == "sent")
        store.rememberSummary(repositoryPath: "/repo", summary: Self.greenAtOldHead)
        #expect(store.cachedSummary(repositoryPath: "/repo", number: 7)?.checks == "PENDING")
        store.rememberBranchSummary(matching, repositoryPath: "/repo", branch: "feature")
        #expect(store.branchSummary(repositoryPath: "/repo", branch: "feature")?.headCommit == "sent")
    }

    @Test(arguments: ["origin/team/feature", "elsewhere/feature"])
    func `only the push destination can supersede its head`(upstream: String) throws {
        let file = try TestSupport.temporaryDirectory("pr-store-upstream") + "/state.json"
        let metadata = MetadataStore(file: file)
        let store = PullRequestStore(github: GitHubClient(runner: RecordingRunner()), store: metadata)
        let tree = Worktree(repositoryName: "repo", repositoryPath: "/repo", branch: "feature", path: "/tree")
        store.recordPush(in: tree, tips: ["feature": "sent"])
        for remote in ["sent", "newer"] {
            let facts = GitClient.branchFacts(fromForEachRef: """
            feature\trefs/remotes/\(upstream)\tbehind 1\t1 0\t100\trefs/heads\tsent
            \(upstream)\t\t\t\t101\trefs/remotes\tother
            origin/feature\t\t\t\t101\trefs/remotes\t\(remote)
            """)
            store.reconcile(repositoryPath: "/repo", facts: facts, previous: metadata.load())
            #expect(store.pushedTip(for: tree) == (remote == "sent" ? "sent" : nil))
            #expect(store.pendingHead(for: tree) == remote)
        }
    }

    @Test
    func `an earlier read cannot undo a second push of the same commit`() throws {
        let file = try TestSupport.temporaryDirectory("pr-store-again") + "/state.json"
        let metadata = MetadataStore(file: file)
        let store = PullRequestStore(github: GitHubClient(runner: RecordingRunner()), store: metadata)
        let tree = Worktree(repositoryName: "repo", repositoryPath: "/repo", branch: "feature", path: "/tree")
        store.rememberBranchSummary(Self.greenAtOldHead, repositoryPath: "/repo", branch: "feature")
        store.recordPush(in: tree, tips: ["feature": "old"])
        let previous = metadata.load()
        let facts = GitClient.branchFacts(fromForEachRef: "feature\t\t\t\t100\trefs/heads\tother")
        store.recordPush(in: tree, tips: ["feature": "old"])
        store.reconcile(repositoryPath: "/repo", facts: facts, previous: previous)
        #expect(store.pushedTip(for: tree) == "old")

        let current = metadata.load()
        store.rememberSummary(repositoryPath: "/repo", summary: Self.greenAtOldHead)
        #expect(store.pendingHead(for: tree) == nil)
        store.reconcile(repositoryPath: "/repo", facts: facts, previous: current)
        #expect(store.pushedTip(for: tree) == nil)
    }

    @Test
    func `a newer upstream supersedes a push even if local work already moved on`() throws {
        let file = try TestSupport.temporaryDirectory("pr-store-remote") + "/state.json"
        let metadata = MetadataStore(file: file)
        let store = PullRequestStore(github: GitHubClient(runner: RecordingRunner()), store: metadata)
        let tree = Worktree(repositoryName: "repo", repositoryPath: "/repo", branch: "feature", path: "/tree")
        store.rememberBranchSummary(Self.greenAtOldHead, repositoryPath: "/repo", branch: "feature")
        store.recordPush(in: tree, tips: ["feature": "sent"])
        store.reconcile(tree, tip: "local", previouslyPushed: store.currentPush(for: tree))
        store.rememberSummary(repositoryPath: "/repo", summary: Self.greenAtOldHead)
        #expect(store.cachedSummary(repositoryPath: "/repo", number: 7)?.headCommit == "sent")
        let facts = GitClient.branchFacts(fromForEachRef: """
        feature\trefs/remotes/origin/feature\tahead 1, behind 1\t1 0\t100\trefs/heads\tlocal
        origin/feature\t\t\t\t101\trefs/remotes\tnewer
        """)
        store.reconcile(repositoryPath: "/repo", facts: facts, previous: metadata.load())
        store.rememberSummary(repositoryPath: "/repo", summary: Self.greenAtOldHead)
        #expect(store.cachedSummary(repositoryPath: "/repo", number: 7)?.headCommit == "newer")
        #expect(store.pendingHead(for: tree) == "newer")
        let newer = PullRequestSummary(
            number: 7,
            title: "Work",
            url: "",
            headBranch: "feature",
            mergeable: "",
            reviewDecision: "",
            checks: "SUCCESS",
            headCommit: "newer",
        )
        store.rememberSummary(repositoryPath: "/repo", summary: newer)
        #expect(store.cachedSummary(repositoryPath: "/repo", number: 7) == newer)
        #expect(store.pendingPushAt(repositoryPath: "/repo", branch: "feature") == nil)
    }

    @Test
    func `a push paints its pull request pending in every cache`() throws {
        let file = try TestSupport.temporaryDirectory("pr-store-pending") + "/state.json"
        let store = PullRequestStore(
            github: GitHubClient(runner: FoundationProcessRunner()),
            store: MetadataStore(file: file),
        ) { false }
        let green = Self.greenAtOldHead
        let other = PullRequestSummary(
            number: 8,
            title: "Same branch name in another fork",
            url: "",
            headBranch: "feature",
            mergeable: "MERGEABLE",
            reviewDecision: "",
            checks: "SUCCESS",
            baseBranch: "main",
        )
        store.rememberBranchSummary(green, repositoryPath: "/repo", branch: "feature")
        store.rememberListing(repositoryPath: "/repo", scope: .branch("feature"), summaries: [green])
        store.rememberListing(repositoryPath: "/repo", scope: .open, summaries: [green, other])
        store.rememberSummary(repositoryPath: "/repo", summary: green)

        store.recordPush(
            in: Worktree(repositoryName: "repo", repositoryPath: "/repo", branch: "feature", path: "/tree"),
            tips: ["feature": "new"],
        )

        let pending = try #require(store.cachedSummary(repositoryPath: "/repo", number: 7))
        let done = AgentSession(
            name: "agent",
            agent: .codexCLI,
            status: .running,
            activity: .done,
            lastActivityAt: Date().addingTimeInterval(-60),
        )
        #expect(SidebarStatus.status(session: done, pullRequest: pending) == .waitingForCI)
        // The row, the tab's listing and the pane's header all say
        // pending, and a pull request nothing pushed is left alone.
        #expect(store.branchSummary(repositoryPath: "/repo", branch: "feature")?.checks == "PENDING")
        #expect(store.cachedListing(repositoryPath: "/repo", scope: .branch("feature"))?.first?.checks == "PENDING")
        let listed = store.cachedListing(repositoryPath: "/repo", scope: .open) ?? []
        #expect(listed.map(\.checks) == ["PENDING", "SUCCESS"])
        store.rememberSummary(repositoryPath: "/repo", summary: other)
        #expect(store.cachedSummary(repositoryPath: "/repo", number: 8) == other)
        #expect(store.cachedSummary(repositoryPath: "/repo", number: 7)?.checks == "PENDING")
    }

    @Test
    func `a stack push reaches the checkout of each branch until its upstream moves`() throws {
        let file = try TestSupport.temporaryDirectory("stack-push-state") + "/state.json"
        let metadata = MetadataStore(file: file)
        let store = PullRequestStore(github: GitHubClient(runner: RecordingRunner()), store: metadata)
        let lower = Worktree(repositoryName: "repo", repositoryPath: "/repo", branch: "lower", path: "/lower")
        let upper = Worktree(repositoryName: "repo", repositoryPath: "/repo", branch: "upper", path: "/upper")
        var repository = CachedRepository()
        repository.path = "/repo"
        var checkout = CachedWorktree()
        checkout.branch = "lower"
        checkout.path = lower.path
        repository.worktrees = [checkout]
        metadata.update { $0.cachedSidebar = [repository] }
        store.recordPush(in: upper, tips: ["lower": "published", "upper": "new"])
        #expect(store.pushedTip(for: lower) == "published")
        let facts = GitClient.branchFacts(
            fromForEachRef: "upper\trefs/remotes/origin/upper\tbehind 1\t1 0\t100\trefs/heads\tnew",
        )
        store.reconcile(repositoryPath: "/repo", facts: facts, previous: metadata.load())
        #expect(store.pushedTip(for: upper) == nil)
    }

    @Test
    func `the paint outlives a fetch GitHub answers before it has seen the push`() throws {
        let file = try TestSupport.temporaryDirectory("pr-store-stale") + "/state.json"
        let store = PullRequestStore(
            github: GitHubClient(runner: FoundationProcessRunner()),
            store: MetadataStore(file: file),
        ) { false }
        let green = Self.greenAtOldHead
        store.rememberBranchSummary(green, repositoryPath: "/repo", branch: "feature")
        store.recordPush(
            in: Worktree(repositoryName: "repo", repositoryPath: "/repo", branch: "feature", path: "/tree"),
            tips: ["feature": "new"],
        )

        // GitHub has not seen the push: it still reports the head it
        // reported before, with the old run's verdict, and that is
        // painted pending as it arrives.
        let stale = store.rememberListing(repositoryPath: "/repo", scope: .branch("feature"), summaries: [green])
        #expect(stale.first?.checks == "PENDING")
        store.rememberBranchSummary(green, repositoryPath: "/repo", branch: "feature")
        #expect(store.branchSummary(repositoryPath: "/repo", branch: "feature")?.checks == "PENDING")

        // GitHub has caught up: another head, and its rollup is about
        // the new commits, whatever it says.
        let caughtUp = PullRequestSummary(
            number: 7,
            title: "Work",
            url: "",
            headBranch: "feature",
            mergeable: "MERGEABLE",
            reviewDecision: "APPROVED",
            checks: "SUCCESS",
            baseBranch: "main",
            headCommit: "new",
        )
        let fresh = store.rememberListing(repositoryPath: "/repo", scope: .branch("feature"), summaries: [caughtUp])
        #expect(fresh.first?.checks == "SUCCESS")
        // And the mark is gone: the next stale-looking answer is real.
        store.rememberBranchSummary(green, repositoryPath: "/repo", branch: "feature")
        #expect(store.branchSummary(repositoryPath: "/repo", branch: "feature")?.checks == "SUCCESS")
    }

    /// The pull request every case here is about.
    private static let number = 7

    /// A green pull request GitHub last reported at the head `old`.
    private static let greenAtOldHead: PullRequestSummary = .init(
        number: number,
        title: "Work",
        url: "https://github.com/owner/repo/pull/7",
        headBranch: "feature",
        mergeable: "MERGEABLE",
        reviewDecision: "APPROVED",
        checks: "SUCCESS",
        baseBranch: "main",
        headCommit: "old",
    )
}
