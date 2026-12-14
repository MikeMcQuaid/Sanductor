@testable import DashboardFeature
import Foundation
@testable import SanductorData
import SanductorDomain
import Synchronization
import Testing

extension SessionNavigationTests {
    @Test
    func `a hidden stack entry refreshes its checks after the push settles`() async throws {
        let attempts = Mutex(0)
        let fixture = Fixture(runner: MergePollRunner(queued: false) {
            attempts.withLock { count in
                count += 1
                return count == 1
            }
        })
        defer { fixture.close() }
        let model = fixture.model
        let path = fixture.repository.path
        let upper = try #require(model.groups.first?.items.first).renamed(branch: "upper")
        model.groups = [RepositoryGroup(repository: fixture.repository, items: [upper], defaultBranch: "main")]
        model.pullRequests.rememberBranchSummary(lowerPullRequest("OPEN"), repositoryPath: path, branch: "lower")
        model.pullRequests.recordPush(in: upper.worktree, tips: ["lower": "sent"])
        await model.refreshStalePullRequests(forcing: [])
        #expect(model.pullRequests.cachedSummary(repositoryPath: path, number: 1) == nil)
        model.store.update { metadata in
            metadata.worktreePushes[path + "#lower"]?.pendingSince = .now.addingTimeInterval(
                -PullRequestStore.minimumInterval,
            )
            metadata.fetchedAt[PullRequestStore.summaryKey(repositoryPath: path, number: 1)] = .distantPast
        }
        let previous = model.pullRequests.branchSummary(repositoryPath: path, branch: "lower")
        await model.refreshStalePullRequests(forcing: [])
        await model.refreshStalePullRequests(forcing: [])
        #expect(attempts.withLock { $0 } == 1)
        #expect(model.pullRequests.branchSummary(repositoryPath: path, branch: "lower") == previous)
        let retry = "retry#" + PullRequestStore.summaryKey(repositoryPath: path, number: 1)
        model.store.update { $0.fetchedAt[retry] = .distantPast }
        await model.refreshStalePullRequests(forcing: [])
        #expect(attempts.withLock { $0 } == 2)
        #expect(model.store.load().fetchedAt[retry] == nil)
        let fresh = try #require(model.pullRequests.cachedSummary(repositoryPath: path, number: 1))
        #expect(fresh.pendingPushAt == nil)
        #expect(fresh.checks == "SUCCESS")
        #expect(fresh.headCommit == "sent")
    }

    @Test
    func `hidden stack checks slow down after an hour and still finish`() async throws {
        let fixture = Fixture(runner: MergePollRunner(queued: false))
        defer { fixture.close() }
        let model = fixture.model
        let path = fixture.repository.path
        let upper = try #require(model.groups.first?.items.first).renamed(branch: "upper")
        model.groups = [RepositoryGroup(repository: fixture.repository, items: [upper], defaultBranch: "main")]
        model.pullRequests.rememberBranchSummary(lowerPullRequest("OPEN"), repositoryPath: path, branch: "lower")
        model.pullRequests.recordPush(in: upper.worktree, tips: ["lower": "sent"])
        let pending = PullRequestSummary(
            number: 1,
            title: "Lower",
            url: "",
            headBranch: "lower",
            mergeable: "",
            reviewDecision: "",
            checks: "PENDING",
            headCommit: "sent",
        )
        model.pullRequests.rememberSummary(repositoryPath: path, summary: pending)
        let key = PullRequestStore.summaryKey(repositoryPath: path, number: 1)
        model.store.update { metadata in
            metadata.pendingSince[key] = .now.addingTimeInterval(-3_601)
            metadata.fetchedAt[key] = .now.addingTimeInterval(
                -RefreshCadence.slowed(90, onBattery: PowerSource.isOnBattery),
            )
        }
        await model.refreshStalePullRequests(forcing: [])
        #expect(model.pullRequests.cachedSummary(repositoryPath: path, number: 1) == pending)
        model.store.update { $0.fetchedAt[key] = .distantPast }
        await model.refreshStalePullRequests(forcing: [])
        #expect(model.pullRequests.cachedSummary(repositoryPath: path, number: 1)?.checks == "SUCCESS")
        #expect(model.pullRequests.pendingFor(repositoryPath: path, number: 1) == nil)
    }

    @Test(arguments: [false, true])
    func `a merge fetches origin and keeps the worktree and its session`(selected: Bool) async throws {
        let fixture = Fixture(runner: FoundationProcessRunner())
        defer { fixture.close() }
        let path = fixture.repository.path
        let topic = path + "-topic"
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        _ = try await git(["init", "-b", "main"], in: path)
        _ = try await git(["commit", "--allow-empty", "-m", "Base"], in: path)
        _ = try await git(["commit", "--allow-empty", "-m", "Merged"], in: path)
        _ = try await git(["clone", "--bare", path, path + "-origin"], in: path)
        _ = try await git(["remote", "add", "origin", path + "-origin"], in: path)
        _ = try await git(["update-ref", "refs/remotes/origin/main", "HEAD^"], in: path)
        _ = try await git(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main"], in: path)
        _ = try await git(["worktree", "add", "-b", "lower", topic, "HEAD"], in: path)
        let item = WorktreeItem(
            worktree: Worktree(repositoryName: "repo", repositoryPath: path, branch: "lower", path: topic),
            session: AgentSession(name: "fixture-agent", agent: .codexCLI, status: .running, activity: .working),
            isDirty: false,
            aheadOfUpstream: nil,
        )
        let model = fixture.model
        model.groups = [RepositoryGroup(repository: fixture.repository, items: [item], defaultBranch: "main")]
        model.selection = selected ? item : nil
        model.pullRequests.rememberBranchSummary(lowerPullRequest("OPEN"), repositoryPath: path, branch: "lower")
        model.pullRequests.rememberListing(
            repositoryPath: path, scope: .branch("lower"), summaries: [lowerPullRequest("MERGED")],
        )
        model.store.update { metadata in
            metadata.fetchedAt["queue#" + path] = .now
            metadata.gitFetchedAt[path] = .now
        }
        await model.refreshStalePullRequests(forcing: [])
        #expect(try await git(["rev-parse", "origin/HEAD"], in: path) == git(["rev-parse", "lower"], in: path))
        #expect(FileManager.default.fileExists(atPath: topic + "/.git"))
        #expect(model.groups.first?.items.first?.session == item.session)
    }

    @Test(arguments: ["clean", "dirty", "moved", "held", "busy", "unpushed"])
    func `an observed merge advances a clean checkout in stack order`(scenario: String) async throws {
        let fixture = Fixture(runner: FoundationProcessRunner())
        defer { fixture.close() }
        let path = fixture.repository.path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let branches = ["lower", "z-middle", "a-top"]
        _ = try await git(["init", "-b", "lower"], in: path)
        _ = try await git(["commit", "--allow-empty", "-m", "Merged"], in: path)
        _ = try await git(["update-ref", "refs/remotes/origin/main", "HEAD"], in: path)
        _ = try await git(["switch", "-c", "z-middle"], in: path)
        _ = try await git(["commit", "--allow-empty", "-m", "Next"], in: path)
        _ = try await git(["branch", "a-top"], in: path)
        _ = try await git(["switch", "lower"], in: path)
        if scenario == "dirty" {
            try "edit".write(toFile: path + "/untracked", atomically: true, encoding: .utf8)
        } else if scenario == "moved" {
            _ = try await git(["switch", "a-top"], in: path)
        } else if scenario == "held" {
            _ = try await git(["worktree", "add", path + "-sibling", "z-middle"], in: path)
        }
        if scenario == "unpushed" {
            _ = try await git(["commit", "--allow-empty", "-m", "Local work"], in: path)
        }
        let model = fixture.model
        let busy = AgentSession(name: "test", agent: .codexCLI, status: .running, activity: .working)
        let item = try #require(model.groups.first?.items.first)
            .renamed(branch: "lower")
            .with(session: scenario == "busy" ? busy : nil)
        model.groups = [RepositoryGroup(repository: fixture.repository, items: [item], defaultBranch: "main")]
        model.selection = item
        model.derivedStacks[path] = BranchStack(base: "main", branches: branches, checkedOut: "lower")
        model.pullRequests.rememberBranchSummary(lowerPullRequest("OPEN"), repositoryPath: path, branch: "lower")
        model.pullRequests.rememberListing(
            repositoryPath: path, scope: .branch("lower"), summaries: [lowerPullRequest("MERGED")],
        )
        model.store.update { $0.fetchedAt["queue#" + path] = Date() }
        await model.refreshStalePullRequests(forcing: [])
        let expected = scenario == "clean" ? "z-middle" : (scenario == "moved" ? "a-top" : "lower")
        #expect(try await git(["branch", "--show-current"], in: path) == expected)
        #expect(model.selection?.worktree.path == path)
    }

    @Test(arguments: ["idle", "requested", "queued", "expired"])
    func `the usual poll speeds up for requested and queued merges`(state: String) async {
        let fixture = Fixture(runner: MergePollRunner(queued: state == "queued"))
        defer { fixture.close() }
        let model = fixture.model
        let repository = fixture.repository
        model.groups[0] = RepositoryGroup(repository: repository, items: model.groups[0].items, defaultBranch: "other")
        model.store.update { metadata in
            metadata.pullRequestCache[repository.path + "#main"] = PullRequestSummary(
                number: 7,
                title: "Work",
                url: "",
                headBranch: "main",
                mergeable: "MERGEABLE",
                reviewDecision: "APPROVED",
                checks: "SUCCESS",
                state: "OPEN",
            )
        }
        if state == "requested" || state == "expired" {
            model.pullRequests.markMergeRequested(repositoryPath: repository.path, branches: ["main"])
        }
        let listing = PullRequestStore.listingKey(repositoryPath: repository.path, scope: .branch("main"))
        let queue = "queue#" + repository.path
        let before = Date().addingTimeInterval(-RefreshCadence.slowed(90, onBattery: PowerSource.isOnBattery))
        model.store.update { metadata in
            metadata.fetchedAt[listing] = before
            metadata.fetchedAt[queue] = before
            metadata.queuedCache[repository.path] = state == "queued" ? [7] : []
            if state == "expired" {
                metadata.fetchedAt[PullRequestStore.mergeRequestKey(repositoryPath: repository.path, branch: "main")] =
                    Date().addingTimeInterval(-RefreshCadence.mergeRequestPatience)
            }
        }

        await model.refreshStalePullRequests(forcing: [])

        let faster = state == "requested" || state == "queued"
        #expect((model.store.load().fetchedAt[listing] != before) == faster)
        #expect((model.store.load().fetchedAt[queue] != before) == faster)
    }

    private func git(_ arguments: [String], in path: String) async throws -> String {
        let result = try await FoundationProcessRunner().run(
            ["git", "-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"]
                + arguments,
            workingDirectory: path,
            environment: [:],
        )
        try #require(result.succeeded, "Git failed: \(result.standardError)")
        return result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func lowerPullRequest(_ state: String) -> PullRequestSummary {
        PullRequestSummary(
            number: 1,
            title: "Lower",
            url: "",
            headBranch: "lower",
            mergeable: "",
            reviewDecision: "",
            checks: "",
            state: state,
            closedAt: state == "MERGED" ? Date() : nil,
        )
    }
}

// MARK: - MergePollRunner

private struct MergePollRunner: ProcessRunner {
    let queued: Bool
    var failSummary: @Sendable () -> Bool = { false }

    @concurrent
    func run(
        _ arguments: [String],
        workingDirectory _: String?,
        environment _: [String: String],
        outputLimit _: Int?,
    ) async -> ProcessResult {
        let output: String
        if arguments.first == "git" {
            output = "git@github.com:owner/repo.git"
        } else if arguments.contains("view") {
            if failSummary() {
                return ProcessResult(status: 1, standardOutput: "", standardError: "HTTP 503")
            }
            output = """
            {"number":1,"title":"Finished","url":"https://github.com/owner/repo/pull/1","headRefName":"lower",
            "headRefOid":"sent","baseRefName":"main","state":"OPEN","statusCheckRollup":[{"state":"SUCCESS"}]}
            """
        } else if arguments.contains("graphql") {
            let nodes = queued ? #"{"pullRequest":{"number":7}}"# : ""
            output = #"{"data":{"r0":{"mergeQueue":{"entries":{"nodes":[\#(nodes)]}}}}}"#
        } else {
            output = "HTTP/2.0 200 OK\r\n\r\n[]"
        }
        return ProcessResult(status: 0, standardOutput: output, standardError: "")
    }
}
