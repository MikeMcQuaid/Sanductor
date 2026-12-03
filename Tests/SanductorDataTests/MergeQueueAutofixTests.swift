import Foundation
@testable import SanductorData
import SanductorDomain
import Testing

// MARK: - MergeQueueAutofixTests

struct MergeQueueAutofixTests {
    // MARK: Internal

    @Test
    func `a green PR delivers its failed merge group jobs and logs once`() async throws {
        let github = GitHubClient(runner: QueueAutofixRunner()) { true }
        let metadata = try MetadataStore(file: TestSupport.temporaryDirectory("queue-autofix") + "/state.json")
        let store = PullRequestStore(github: github, store: metadata) { false }
        let green = Self.summary(head: "pr")
        let initial = await store.withStateChange(green, previous: nil, repositoryPath: "/repo")
        #expect(initial.history?.queueRemoval?.id == "removal")
        #expect(initial.history?.queueRemoval?.failedChecks == nil)
        var state = PullRequestAutomation(repositoryPath: "/repo", number: 1, url: green.url)
        state.autofixCI = true
        metadata.update { $0.pullRequestAutomation[PullRequestAutomation.key(for: green.url)] = state }
        let summary = await store.withStateChange(green, previous: initial, repositoryPath: "/repo")
        let checks = try #require(AutofixCandidate.checks(summary: summary, state: state))
        #expect(checks.counts == [.checks: 1])
        #expect(checks.text.contains("merge-group"))
        #expect(checks.text.contains("group-sha"))
        #expect(checks.text.contains("tests: FAILURE"))
        let prompt = await github.autofixPrompt(checks, summary: summary, repositoryPath: "/repo")
        #expect(prompt.contains("queue-only test diagnostic"))
        state.handledEvents = checks.events
        #expect(AutofixCandidate.checks(summary: summary, state: state) == nil)
        let optional = try #require(AutofixCandidate.checks(summary: summary, state: state, includeOptional: true))
        #expect(optional.counts == [.checks: 1])
        #expect(optional.text.contains("external: ERROR"))
        var requeued = summary
        requeued.isQueued = true
        #expect(AutofixCandidate.checks(summary: requeued, state: state, includeOptional: true) == nil)
    }

    @Test(arguments: [
        ("failed_checks", "updated-head"), ("failed_checks", "queue-base"), ("manual", "pr"), ("merge_conflict", "pr"),
    ])
    func `unrelated removals never trigger automatic CI feedback`(reason: String, head: String) async throws {
        let github = GitHubClient(runner: QueueAutofixRunner(reason: reason)) { true }
        var summary = Self.summary(head: head)
        summary.history = try await github.stateHistory(repositoryPath: "/repo", number: 1, head: head)
        var state = PullRequestAutomation(repositoryPath: "/repo", number: 1, url: summary.url)
        state.autofixCI = true
        #expect(summary.history?.queueRemoval?.id == "removal")
        #expect(AutofixCandidate.checks(summary: summary, state: state, includeOptional: true) == nil)
    }

    @Test(arguments: [false, true])
    func `an opted-in loop rechecks the removal after preparing logs`(requeued: Bool) async throws {
        let fixture = try AutofixFixture()
        let history = try await GitHubClient(runner: QueueAutofixRunner()) { true }
            .stateHistory(repositoryPath: "/repo", number: 1, head: "pr")
        fixture.store.update { value in
            value.pullRequestAutomation[AutofixFixture.key]?.autofixCI = true
            value.pullRequestAutomation[AutofixFixture.key]?.startLoop()
        }
        await fixture.update { state in
            state.head = "pr"
            state.freshHead = "pr"
            state.localHead = "pr"
            state.history = history
            state.checkConclusion = "SUCCESS"
        }
        var driver = await fixture.driver()
        driver.includesOptionalChecks = { _ in true }
        driver.prepare = { _, _, candidate in
            if requeued {
                await fixture.update { $0.history = nil }
            }
            return candidate.text
        }
        let coordinator = AutofixCoordinator()
        await coordinator.refresh(store: fixture.store, driver: driver)
        await coordinator.refresh(store: fixture.store, driver: driver)
        #expect(await fixture.state.deliveries.count == (requeued ? 0 : 1))
        #expect(await fixture.state.prompts.first?.contains("group-sha") == (requeued ? nil : true))
    }

    // MARK: Private

    private static func summary(head: String) -> PullRequestSummary {
        PullRequestSummary(
            number: 1,
            title: "Change",
            url: "https://github.com/o/r/pull/1",
            headBranch: "feature",
            mergeable: "",
            reviewDecision: "",
            checks: "SUCCESS",
            updatedAt: .now,
            headCommit: head,
            autofixChecks: AutofixChecks(required: ["tests"], results: []),
        )
    }
}

// MARK: - QueueAutofixRunner

private struct QueueAutofixRunner: ProcessRunner {
    var reason = "failed_checks"

    func run(
        _ arguments: [String], workingDirectory _: String?, environment _: [String: String], outputLimit _: Int?,
    ) -> ProcessResult {
        let output =
            if arguments.contains("id=removal") {
                """
                {"oid":"group-sha","checks":[
                  {"name":"tests","status":"COMPLETED","conclusion":"FAILURE",
                   "detailsUrl":"https://github.com/o/r/actions/runs/1/job/11"},
                  {"context":"external","state":"ERROR"},
                  {"name":"cancelled","status":"COMPLETED","conclusion":"CANCELLED"}]}
                """.replacing("\n", with: "")
            } else if arguments.contains("graphql") {
                """
                {"createdAt":"2026-12-01T00:00:00Z","timelineItems":{"nodes":[]},"queueEvents":{"nodes":[
                  {"id":"removal","createdAt":"2026-12-01T00:00:00Z","reason":"\(reason)",
                   "beforeCommit":{"oid":"group-sha","parents":{"nodes":[{"oid":"queue-base"},{"oid":"pr"}]}}}]}}
                """
            } else if arguments.contains("--json") {
                #"[{"databaseId":11,"url":"https://github.com/o/r/actions/runs/1/job/11"}]"#
            } else if arguments.last?.hasSuffix("/logs") == true {
                "queue-only test diagnostic"
            } else {
                #"{"private":false}"#
            }
        return ProcessResult(status: 0, standardOutput: output, standardError: "")
    }
}
