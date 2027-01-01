import Foundation
@testable import SanductorData
import SanductorDomain
import Testing

// MARK: - PinnedDescriptionTests

struct PinnedDescriptionTests {
    // MARK: Internal

    @Test(arguments: [(1, false), (2, false), (1, true)])
    func `a published head updates its pinned PR once only when it contains one commit`(
        commits: Int, editedDuringCheck: Bool,
    ) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        let head = try await Self.prepareFeature(in: world, commits: commits)
        let previous = try #require(await world.service.git.commitHash(of: "main", worktreePath: path))
        let url = "https://github.com/example/repository/pull/1"
        let runner = RecordingRunner()
        runner.standardOutput = """
        {"number":1,"title":"Old","url":"\(url)","headRefName":"feature","headRefOid":"\(head)",
        "baseRefName":"main","state":"OPEN","body":"Old body\\n\\n## Testing\\nAuthor notes","statusCheckRollup":[]}
        """
        let git = DescriptionEditRunner(github: runner)
        let service = world.service(
            herdr: world.herdr, git: GitClient(runner: git), github: GitHubClient(runner: runner) { true },
        )
        service.store.update { $0.fetchedAt["template#example"] = Date() }
        let summary = try #require(try await service.github.pullRequestSummary(repositoryPath: path, number: 1))
        service.pullRequests.rememberListing(repositoryPath: path, scope: .branch("feature"), summaries: [summary])
        try service.pullRequests.updateAutomation(repositoryPath: path, summary: summary) { state in
            state.descriptionPinOverridden = true
            state.pinnedDescription = PinnedDescription(worktreePath: path, head: previous)
        }
        let key = PullRequestAutomation.key(for: url)
        try await TestSupport.runGit(["switch", "main"], in: path)
        await service.refreshPinnedDescriptions(repositoryPath: path, branches: ["feature"])
        await service.feedbackCollector.wait("description#" + key)
        #expect(service.store.load().pullRequestAutomation[key]?.pinnedDescription?.head == previous)
        #expect(runner.commands.contains { $0.starts(with: ["gh", "pr", "edit"]) } == false)
        try await TestSupport.runGit(["switch", "feature"], in: path)
        try "A different template".write(toFile: path + "/PULL_REQUEST_TEMPLATE.md", atomically: true, encoding: .utf8)
        if editedDuringCheck {
            await git.editBeforeFinalCheck()
        }
        let checks: [Set<String>] = editedDuringCheck ? [["feature"]] : [[], ["feature"]]
        for branches in checks {
            await service.refreshPinnedDescriptions(repositoryPath: path, branches: branches)
            await service.feedbackCollector.wait("description#" + key)
        }
        let remembered = service.store.load().pullRequestAutomation[key]?.pinnedDescription?.head
        #expect(remembered == (editedDuringCheck ? previous : head))
        let edits = runner.commands.filter { $0.starts(with: ["gh", "pr", "edit"]) }
        let edit = ["gh", "pr", "edit", "1", "--title", "New title", "--body", "New body\n\n## Testing\nAuthor notes"]
        #expect(edits == (commits == 1 && editedDuringCheck == false ? [edit] : []))
    }

    @Test(arguments: [false, true])
    func `a pin without a known head waits for a future push including a lower stack entry`(
        stacked: Bool,
    ) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        let head = try await Self.prepareFeature(in: world, commits: 1)
        let url = "https://github.com/example/repository/pull/1"
        let runner = RecordingRunner()
        runner.standardOutput = """
        {"number":1,"title":"Original","url":"\(url)","headRefName":"feature","headRefOid":"\(head)",
        "baseRefName":"main","state":"OPEN","body":"Original\\n\\n## Testing\\nNotes","statusCheckRollup":[]}
        """
        let service = world.service(herdr: world.herdr, github: GitHubClient(runner: runner) { true })
        let summary = try #require(try await service.github.pullRequestSummary(repositoryPath: path, number: 1))
        service.pullRequests.rememberListing(repositoryPath: path, scope: .branch("feature"), summaries: [summary])
        try service.pullRequests.updateAutomation(repositoryPath: path, summary: summary) { state in
            state.descriptionPinOverridden = true
            state.pinnedDescription = PinnedDescription(worktreePath: path, head: nil, template: "## Testing")
        }
        let key = PullRequestAutomation.key(for: url)
        if stacked {
            try await TestSupport.runGit(["switch", "-c", "upper"], in: path)
            try await TestSupport.runGit(["commit", "--allow-empty", "-m", "Upper work"], in: path)
            let tree = StackedSessionIntegrationTests.worktree("upper", at: path, in: world.repository)
            service.pullRequests.recordPush(in: tree, tips: ["feature": head])
        }
        await service.refreshPinnedDescriptions(repositoryPath: path, branches: stacked ? ["feature"] : [])
        await service.feedbackCollector.wait("description#" + key)
        #expect(service.store.load().pullRequestAutomation[key]?.pinnedDescription?.head == head)
        let edits = runner.commands.filter { $0.starts(with: ["gh", "pr", "edit"]) }
        #expect(edits.count == (stacked ? 1 : 0))
    }

    // MARK: Private

    private static func prepareFeature(in world: World, commits: Int) async throws -> String {
        let path = world.repository.path
        try await TestSupport.runGit(["update-ref", "refs/remotes/origin/main", "HEAD"], in: path)
        try await TestSupport.runGit(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main"], in: path)
        try await TestSupport.runGit(["switch", "-c", "feature"], in: path)
        try "## Testing".write(toFile: path + "/PULL_REQUEST_TEMPLATE.md", atomically: true, encoding: .utf8)
        try await TestSupport.runGit(["add", "PULL_REQUEST_TEMPLATE.md"], in: path)
        for _ in 0 ..< commits {
            try await TestSupport.runGit(["commit", "--allow-empty", "-m", "New title", "-m", "New body"], in: path)
        }
        return try #require(await world.service.git.commitHash(of: "HEAD", worktreePath: path))
    }
}

// MARK: - DescriptionEditRunner

private actor DescriptionEditRunner: ProcessRunner {
    // MARK: Lifecycle

    init(github: RecordingRunner) {
        self.github = github
    }

    // MARK: Internal

    func editBeforeFinalCheck() {
        remainingHeadReads = Self.headChecksPerEdit
    }

    func run(
        _ arguments: [String], workingDirectory: String?, environment: [String: String], outputLimit: Int?,
    ) async throws -> ProcessResult {
        if remainingHeadReads > 0, arguments.contains("rev-parse"), arguments.last == "refs/heads/feature" {
            remainingHeadReads -= 1
            if remainingHeadReads == 0 {
                github.standardOutput = github.standardOutput.replacing("Old body", with: "Human edit")
            }
        }
        return try await FoundationProcessRunner().run(
            arguments, workingDirectory: workingDirectory, environment: environment, outputLimit: outputLimit,
        )
    }

    // MARK: Private

    private static let headChecksPerEdit = 2

    private let github: RecordingRunner
    private var remainingHeadReads = 0
}
