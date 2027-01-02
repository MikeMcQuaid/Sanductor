@testable import PRFeature
import SanductorData
import SanductorDomain
import Testing

extension PullRequestStackTests {
    @Test
    func `manual refresh checks for new layers even when the cached stack is a singleton`() async {
        let fixtures = PullRequestsModelTests()
        let model = fixtures.makeModel(items: [fixtures.item(branch: "feature", ahead: 0)])
        model.fetchList = { _, _ in [fixtures.summary(7, head: "feature")] }
        var linked = [String]()
        model.performLinkStack = { linked.append($0.branch) }
        await model.reload()
        #expect(model.isInStack == false)
        model.stacking.facts = { _ in
            StackFacts(stack: BranchStack(base: "main", branches: ["lower", "feature"], checkedOut: "feature"))
        }
        await model.refresh()
        #expect(linked == ["feature"])
    }

    @Test
    func `only manual refresh checks the selected local PR stack`() async {
        let fixtures = PullRequestsModelTests()
        let model = fixtures.makeModel(items: [fixtures.item(branch: "feature", ahead: 0)])
        model.stacking.facts = { _ in
            StackFacts(stack: BranchStack(base: "main", branches: ["lower", "feature"], checkedOut: "feature"))
        }
        model.fetchList = { _, _ in [fixtures.summary(12, head: "lower")] }
        var linked = [String]()
        model.performLinkStack = { linked.append($0.branch) }
        await model.reload()
        #expect(linked.isEmpty)
        await model.refresh()
        #expect(linked == ["lower"])
    }

    @Test
    func `a stale registration cannot reverse the local stack while GitHub catches up`() throws {
        let fixtures = PullRequestsModelTests()
        let model = fixtures.makeModel()
        model.stacking.stack = BranchStack(base: "main", branches: ["lower", "feature"], checkedOut: "feature")
        var own = fixtures.summary(7, head: "feature")
        own.stackStanding = StackStanding(position: 1, height: 2, number: 42)
        model.pullRequests.rememberListing(repositoryPath: "/repo", scope: .branch("feature"), summaries: [own])
        let request = try #require(model.registeredStackRequest)
        let stale = BranchStack(base: "main", branches: ["feature", "lower"], checkedOut: "feature")
        model.stacking.registered = (request, stale)
        model.updateStackNavigation()
        #expect(model.navigationStack.branches == ["lower", "feature"])
    }

    @Test
    func `an inferred stack skips fork children and includes reopened upstream PRs`() {
        let fixtures = PullRequestsModelTests()
        let model = fixtures.makeModel()
        model.stacking.stack = BranchStack(base: "main", branches: ["feature"], checkedOut: "feature")
        model.pullRequests.rememberListing(
            repositoryPath: "/repo", scope: .branch("feature"), summaries: [fixtures.summary(7, head: "feature")],
        )
        var fork = fixtures.summary(8, head: "upper", base: "feature")
        fork.headRepository = "contributor/repo"
        model.pullRequests.rememberListing(repositoryPath: "/repo", scope: .open, summaries: [fork])
        model.updateStackNavigation()
        #expect(model.navigationStack.branches == ["feature"])

        let reopened = fixtures.summary(9, head: "upper", base: "feature")
        model.pullRequests.rememberBranchSummary(
            fixtures.summary(9, head: "upper", base: "feature", state: "CLOSED"),
            repositoryPath: "/repo",
            branch: "upper",
        )
        model.pullRequests.rememberListing(repositoryPath: "/repo", scope: .open, summaries: [fork, reopened])
        #expect(model.pullRequests.cachedOpenPullRequests(in: "/repo").contains(reopened))
        model.updateStackNavigation()
        #expect(model.navigationStack.branches == ["feature", "upper"])
    }

    @Test
    func `each rebuilt model requests its own registered stack`() throws {
        let fixtures = PullRequestsModelTests()
        let models = [fixtures.makeModel(), fixtures.makeModel()]
        for model in models {
            model.stacking.stack = BranchStack(base: "main", branches: ["feature"], checkedOut: "feature")
            var lower = fixtures.summary(7, head: "feature")
            lower.stackStanding = StackStanding(position: 1, height: 2, number: 42)
            model.pullRequests.rememberListing(repositoryPath: "/repo", scope: .branch("feature"), summaries: [lower])
        }
        let first = try #require(models.first?.registeredStackRequest)
        let second = try #require(models.last?.registeredStackRequest)
        #expect(second != first)
    }

    @Test
    func `an older read of the same registration cannot replace newer members`() async {
        let (started, start) = AsyncStream<Void>.makeStream()
        let (waiting, release) = AsyncStream<Void>.makeStream()
        var firstRead = true
        let runner = StackNavigationRunner {
            guard firstRead else {
                return "new"
            }

            firstRead = false
            start.yield()
            for await _ in waiting {
                break
            }
            return "old"
        }
        let fixtures = PullRequestsModelTests()
        let model = fixtures.makeModel(runner: runner)
        model.stacking.stack = BranchStack(base: "main", branches: ["feature"], checkedOut: "feature")
        var lower = fixtures.summary(7, head: "feature")
        lower.stackStanding = StackStanding(position: 1, height: 2, number: 42)
        model.pullRequests.rememberListing(repositoryPath: "/repo", scope: .branch("feature"), summaries: [lower])

        let older = Task {
            await model.loadRegisteredStack()
        }
        for await _ in started {
            break
        }
        await model.loadRegisteredStack()
        release.yield()
        await older.value
        #expect(model.navigationStack.branches == ["feature", "new"])
    }

    @Test(arguments: [false, true])
    func `both PRs stay browsable after the checked-out branch is rewritten`(registered: Bool) async {
        let fixtures = PullRequestsModelTests()
        let item = fixtures.item(branch: "feature", ahead: 1)
        let model = fixtures.makeModel(items: [item], worktreePath: item.worktree.path, runner: StackNavigationRunner())
        var lower = fixtures.summary(7, head: "feature")
        let upper = fixtures.summary(8, head: "upper", base: registered ? "main" : "feature")
        if registered {
            lower.stackStanding = StackStanding(position: 1, height: 2, number: 42)
        } else {
            model.pullRequests.rememberListing(repositoryPath: "/repo", scope: .branch("upper"), summaries: [upper])
        }
        model.fetchList = { scope, _ in scope == .branch("upper") ? [upper] : [lower] }
        model.stacking.facts = { _ in
            StackFacts(stack: BranchStack(base: "main", branches: ["feature"], checkedOut: "feature"))
        }

        await model.reload()
        await model.loadRegisteredStack()
        #expect(model.navigationStack.branches == ["feature", "upper"])
        #expect(model.stack.branches == ["feature"])
        await model.show(branch: "upper")?.value
        await model.reload(keepingSelection: true)
        #expect(model.listedBranch == "upper")
        #expect(model.selected?.number == upper.number)
        #expect(model.listedWorktree == nil)
        #expect(model.canPublish == false)
        await model.show(branch: "feature")?.value
        #expect(model.selected?.number == lower.number)
        #expect(model.listedWorktree == item.worktree)
    }
}

// MARK: - StackNavigationRunner

private struct StackNavigationRunner: ProcessRunner {
    var upper: @MainActor @Sendable () async -> String = { "upper" }

    func run(
        _ arguments: [String], workingDirectory _: String?, environment _: [String: String], outputLimit _: Int?,
    ) async -> ProcessResult {
        guard arguments.contains("repos/{owner}/{repo}/stacks?pull_request=7") else {
            return ProcessResult(status: 1, standardOutput: "", standardError: "Unexpected command")
        }

        return await ProcessResult(
            status: 0,
            standardOutput: """
            [{"number":42,"open":true,"base":{"ref":"main"},"pull_requests":[
              {"number":7,"head":{"ref":"feature"}},{"number":8,"head":{"ref":"\(upper())"}}]}]
            """,
            standardError: "",
        )
    }
}
