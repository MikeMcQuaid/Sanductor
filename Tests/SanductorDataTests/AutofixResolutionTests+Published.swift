@testable import SanductorData
import Testing

extension AutofixResolutionTests {
    @Test(arguments: [false, true], [false, true])
    func `completion saves available fixes and retries a missing marked thread`(
        cancel: Bool, missingComment: Bool,
    ) async throws {
        let fixture = try AutofixFixture()
        fixture.store.update { value in
            value.pullRequestAutomation[AutofixFixture.key]?.autofixReviews = true
            value.pullRequestAutomation[AutofixFixture.key]?.isAutomatic = true
        }
        await fixture.update { state in
            state.comments = [AutofixFixture.thread("available"), AutofixFixture.thread("missing", comment: "other")]
            state.writers = ["human"]
        }
        let coordinator = AutofixCoordinator()
        let driver = await fixture.driver()
        await coordinator.refresh(store: fixture.store, driver: driver)
        let attempt = try #require(fixture.store.load().pullRequestAutomation[AutofixFixture.key]?.attempt)
        await fixture.complete(addressed: ["available", "missing"])
        await fixture.update { state in
            state.freshComments = [AutofixFixture.thread("available")]
            if missingComment {
                state.freshComments?.append(AutofixFixture.thread("missing", comment: ""))
            }
        }
        await coordinator.refresh(store: fixture.store, driver: driver)
        let partial = try #require(fixture.store.load().pullRequestAutomation[AutofixFixture.key])
        #expect(partial.attempt?.id == attempt.id)
        #expect(partial.pending == "Waiting for GitHub to return marked review threads")
        #expect(partial.resolutions["available"]?.fixCommit == "fixed")
        #expect(partial.resolutions["missing"]?.autofixAttemptID == attempt.id)

        if cancel {
            fixture.store.update { $0.pullRequestAutomation[AutofixFixture.key]?.resolutions["missing"] = nil }
        } else {
            await fixture.update { $0.freshComments = [AutofixFixture.thread("missing", comment: "other")] }
        }
        await coordinator.refresh(store: fixture.store, driver: driver)
        let finished = try #require(fixture.store.load().pullRequestAutomation[AutofixFixture.key])
        #expect(finished.attempt == nil)
        #expect(finished.resolutions["available"]?.fixCommit == "fixed")
        #expect(finished.resolutions["missing"]?.fixCommit == (cancel ? nil : "fixed"))
        await fixture.update { state in
            state.head = "fixed"
            state.freshHead = "fixed"
            state.freshComments = state.comments
        }
        await coordinator.refresh(store: fixture.store, driver: driver)
        #expect(await fixture.state.resolutions.sorted() == (cancel ? ["available"] : ["available", "missing"]))
    }

    @Test
    func `verified existing fixes on the published commit need no further push`() async throws {
        let fixture = try AutofixFixture()
        fixture.store.update { $0.pullRequestAutomation[AutofixFixture.key]?.isAutomatic = true }
        fixture.store.update { $0.pullRequestAutomation[AutofixFixture.key]?.autofixReviews = true }
        await fixture.update { $0.comments = [AutofixFixture.thread("thread")]; $0.writers = ["human"] }
        let driver = await fixture.driver()
        await AutofixCoordinator().refresh(store: fixture.store, driver: driver)
        await fixture.complete(addressed: ["thread"], commit: "head")
        await AutofixCoordinator().refresh(store: fixture.store, driver: driver)
        #expect(fixture.store
            .load()
            .pullRequestAutomation[AutofixFixture.key]?
            .resolutions["thread"]?
            .fixCommit == "head")
        let state = try #require(fixture.store.load().pullRequestAutomation[AutofixFixture.key])
        let context = AutofixContext(
            key: AutofixFixture.key, store: fixture.store, driver: driver, pushedHeads: ["feature": "head"],
        )
        try await AutofixCoordinator().confirmResolutions(
            state: state, context: context, branches: ["feature"], confirmingPush: true,
        )
        #expect(await fixture.state.resolutions == ["thread"])
    }

    @Test
    func `a signed push consumes its completed Autofix result after leaving the session`() async throws {
        let fixture = try AutofixFixture()
        fixture.store.update { value in
            value.pullRequestAutomation[AutofixFixture.key]?.isAutomatic = true
            value.pullRequestAutomation[AutofixFixture.key]?.autofixReviews = true
        }
        await fixture.update { state in
            state.comments = ["fixed", "replied", "unfixed"].map { AutofixFixture.thread($0) }
            state.writers = ["human"]
        }
        var driver = await fixture.driver()
        let commit = String(repeating: "a", count: 40)
        driver.sameTree = { _, original, current in original == commit && current == "signed" }
        let coordinator = AutofixCoordinator()
        await coordinator.refresh(store: fixture.store, driver: driver)
        let requests = PullRequestStore(github: GitHubClient(runner: RecordingRunner()) { true }, store: fixture.store)
        #expect(requests.resolutionStatus(pullRequestURL: AutofixFixture.key, threadID: "fixed") == "Awaiting Autofix")
        await fixture.update { state in
            state.activity = .working
            state.comments.append(AutofixFixture.thread("later", comment: "later comment"))
        }
        await coordinator.refresh(store: fixture.store, driver: driver)
        #expect(await fixture.state.deliveries.count == 2)
        await fixture.complete(addressed: ["fixed", "replied", "later", "last-attempt"], commit: commit)
        await fixture.update { state in
            state.hasSession = false
            state.localHead = "signed"
            state.head = "signed"
            state.freshHead = "signed"
            state.freshComments = [
                AutofixFixture.thread("fixed"), AutofixFixture.thread("unfixed"),
                AutofixFixture.thread("later", comment: "later comment"),
                AutofixFixture.thread("replied", comment: "new reply"),
            ]
        }
        let state = try #require(fixture.store.load().pullRequestAutomation[AutofixFixture.key])
        let context = AutofixContext(
            key: AutofixFixture.key, store: fixture.store, driver: driver, pushedHeads: ["feature": "signed"],
        )
        try await coordinator.confirmResolutions(
            state: state, context: context, branches: ["feature"], confirmingPush: true,
        )
        #expect(await fixture.state.resolutions.sorted() == ["fixed", "later"])
        #expect(fixture.store.load().pullRequestAutomation[AutofixFixture.key]?.resolutions.isEmpty == true)
    }
}
