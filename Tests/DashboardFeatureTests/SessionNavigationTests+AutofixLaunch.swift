@testable import DashboardFeature
import SanductorData
import SanductorDomain
import TerminalUI
import Testing

/// Starting a loop on a branch with no agent; split from the suite's
/// file for length, and serialised with it, since both write the last
/// launch choice to the shared defaults.
extension SessionNavigationTests {
    enum Start: CaseIterable {
        case launch
        case pullRequestLaunch
        case resume
    }

    enum Obstacle: CaseIterable {
        case running
        case deleting
        case placeholder
        case defaultBranch
        case otherBranch
    }

    @Test(arguments: [true, false])
    func `starting a loop resumes the branch's last conversation`(succeeds: Bool) async {
        let fixture = Fixture()
        defer { fixture.close() }
        fixture.showFeature(past: true)
        var resumed = [String]()

        let failure = await fixture.model.startAutofixAgent(
            for: fixture.loop,
            branch: "feature",
        ) { item in
            resumed.append(item.worktree.branch)
            if succeeds {
                fixture.showFeature(past: true, running: true)
            }
        }

        #expect(resumed == ["feature"])
        #expect((failure == nil) == succeeds)
        #expect(fixture.model.launchFailures.isEmpty)
    }

    @Test
    func `starting a loop on an unused branch launches the last chosen agent without a prompt`() async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let restore = Fixture.overriding(["agentKind": "claude", "agentModel": "sonnet", "agentEffort": "high"])
        defer { restore() }
        let path = fixture.showFeature()

        let failure = await fixture.model.startAutofixAgent(
            for: fixture.loop,
            branch: "feature",
        ) { _ in Issue.record("There is no conversation to resume") }

        // The fixture's herdr starts nothing, which shows what was asked for.
        #expect(failure != nil)
        let draft = try #require(fixture.model.launchFailures[path]?.draft)
        #expect(draft == LaunchDraft(
            text: "", source: .prompt, agent: .claudeCode, options: AgentLaunchOptions(model: "sonnet", effort: "high"),
        ))
    }

    @Test(arguments: Start.allCases, [true, false])
    func `starting a loop waits for an agent already on its way`(start: Start, succeeds: Bool) async throws {
        let fixture = Fixture()
        defer { fixture.close() }
        let path = fixture.showFeature(past: true)
        let pullRequest = fixture.repository.path + DashboardModel.placeholderMarker + "pr-1-feature"
        switch start {
        case .launch:
            fixture.model.launchProgresses[path] = LaunchProgress()

        case .pullRequestLaunch:
            fixture.model.launchProgresses[pullRequest] = LaunchProgress()

        case .resume:
            fixture.model.resumingPaths = [path]
        }
        var hasAnswered = false
        let starting = Task {
            let failure = await fixture.model.startAutofixAgent(
                for: fixture.loop,
                branch: "feature",
            ) { _ in Issue.record("A second agent must not replace the first") }
            hasAnswered = true
            return failure
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(hasAnswered == false)

        if succeeds {
            fixture.showFeature(past: true, running: true)
        }
        fixture.model.launchProgresses = [:]
        fixture.model.resumingPaths = []

        #expect(await (starting.value == nil) == succeeds)
        #expect(fixture.model.launchFailures.isEmpty)
    }

    @Test(arguments: Obstacle.allCases)
    func `starting a loop launches nothing over other work or without a worktree`(obstacle: Obstacle) async {
        let fixture = Fixture()
        defer { fixture.close() }
        let path = fixture.showFeature(
            past: true,
            running: obstacle == .running,
            path: obstacle == .placeholder ? fixture.root + DashboardModel.placeholderMarker + "feature" : nil,
        )
        if obstacle == .deleting {
            fixture.model.deletingPaths.insert(path)
        }
        let branch =
            switch obstacle {
            case .defaultBranch:
                "main"

            case .otherBranch:
                "elsewhere"

            default:
                "feature"
            }

        let failure = await fixture.model.startAutofixAgent(
            for: fixture.loop,
            branch: branch,
        ) { _ in Issue.record("Nothing should be resumed") }

        #expect(failure == nil)
        #expect(fixture.model.launchFailures.isEmpty)
    }
}

private extension SessionNavigationTests.Fixture {
    var loop: PullRequestAutomation {
        PullRequestAutomation(repositoryPath: repository.path, number: 1, url: "pr")
    }

    /// Lists a worktree on `feature` beside the default checkout.
    @discardableResult
    func showFeature(past: Bool = false, running: Bool = false, path: String? = nil) -> String {
        let worktree = Worktree(
            repositoryName: repository.name,
            repositoryPath: repository.path,
            branch: "feature",
            path: path ?? root + "/shared/worktrees/repo/feature",
        )
        let conversation = TranscriptSession(
            id: "past", path: "/past", agent: .claudeCode, modifiedAt: 1, title: "Past",
        )
        let item = WorktreeItem(
            worktree: worktree,
            session: running
                ? AgentSession(name: "session", agent: .claudeCode, status: .running, paneID: "pane") : nil,
            isDirty: false,
            aheadOfUpstream: nil,
            pastSessions: past ? [conversation] : [],
        )
        let group = RepositoryGroup(
            repository: repository, items: [model.groups[0].items[0], item], defaultBranch: "main",
        )
        model.groups = [group]
        return worktree.path
    }
}
