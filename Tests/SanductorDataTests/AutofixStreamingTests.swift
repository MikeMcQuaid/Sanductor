@testable import SanductorData
import SanductorDomain
import Testing

struct AutofixStreamingTests {
    @Test
    func `a push waits for GitHub to see its published tip before resolving earlier marks`() async throws {
        let fixture = try AutofixFixture()
        fixture.store.update { value in
            value.pullRequestAutomation[AutofixFixture.key]?.resolutions["thread"] = .init(
                head: "older", commentID: "comment",
            )
        }
        await fixture.update { $0.comments = [AutofixFixture.thread("thread")] }
        let state = try #require(fixture.store.load().pullRequestAutomation[AutofixFixture.key])
        let unknown = await AutofixContext(key: AutofixFixture.key, store: fixture.store, driver: fixture.driver())
        await #expect(throws: SessionServiceError.self) {
            try await AutofixCoordinator().resolveAfterPush(
                state: state, context: unknown, branches: ["feature"], confirming: true,
            )
        }
        #expect(await fixture.state.resolutions.isEmpty)
        let context = await AutofixContext(
            key: AutofixFixture.key,
            store: fixture.store,
            driver: fixture.driver(),
            pushedHeads: ["feature": "published"],
        )
        let coordinator = AutofixCoordinator()
        await #expect(throws: (any Error).self) {
            try await coordinator.resolveAfterPush(
                state: state, context: context, branches: ["feature"], confirming: true,
            )
        }
        #expect(await fixture.state.resolutions.isEmpty)
        await fixture.update { $0.freshHead = "published" }
        try await coordinator.resolveAfterPush(state: state, context: context, branches: ["feature"], confirming: true)
        #expect(await fixture.state.resolutions == ["thread"])
    }

    @Test
    func `an unconfirmed resolution fails push completion without repeating the mutation`() async throws {
        let fixture = try AutofixFixture()
        fixture.store.update { value in
            value.pullRequestAutomation[AutofixFixture.key]?.resolutions["thread"] = .init(
                head: "old", commentID: "comment",
            )
        }
        await fixture.update { value in
            value.comments = [AutofixFixture.thread("thread")]
            value.failResolution = true
        }
        let state = try #require(fixture.store.load().pullRequestAutomation[AutofixFixture.key])
        let context = await AutofixContext(
            key: AutofixFixture.key, store: fixture.store, driver: fixture.driver(), pushedHeads: ["feature": "head"],
        )
        await #expect(throws: SessionServiceError.self) {
            try await AutofixCoordinator().confirmResolutions(
                state: state, context: context, branches: ["feature"], confirmingPush: true,
            )
        }
        #expect(await fixture.state.resolutions == ["thread"])
        let remaining = fixture.store.load().pullRequestAutomation[AutofixFixture.key]?.resolutions["thread"]
        #expect(remaining?.requested == true)
    }

    @Test
    func `rechecking the same local revision sends only new findings`() throws {
        let fixture = try AutofixFixture()
        var state = try #require(fixture.store.load().pullRequestAutomation[AutofixFixture.key])
        state.autofixLocalReviews = true
        let original = LocalReview(
            reviewer: .codexCLI, snapshot: "tree", revision: "commit", threads: [AutofixFixture.thread("old")],
        )
        let first = try #require(AutofixCandidate.localReview(original, head: "commit", state: state))
        state.handledEvents = first.events
        let repeated = ReviewThread(
            id: "another-run",
            path: original.threads[0].path,
            line: original.threads[0].line,
            isResolved: false,
            comments: original.threads[0].comments,
        )
        let rerun = LocalReview(
            reviewer: .codexCLI,
            snapshot: "tree",
            revision: "commit",
            threads: [repeated, AutofixFixture.thread("new")],
        )
        let next = try #require(AutofixCandidate.localReview(rerun, head: "commit", state: state))
        #expect(next.localThreadIDs == ["new"])
        #expect(next.text.contains("Fix old") == false)
    }

    @Test(arguments: [false, true])
    func `preparing feedback marks the thread before delivery and respects cancellation`(cancel: Bool) async throws {
        let fixture = try AutofixFixture()
        fixture.store.update { value in
            value.pullRequestAutomation[AutofixFixture.key]?.autofixReviews = true
            value.pullRequestAutomation[AutofixFixture.key]?.startLoop()
        }
        await fixture.update { state in
            state.comments = [AutofixFixture.thread("thread")]
            state.writers = ["human"]
        }
        var driver = await fixture.driver()
        driver.prepare = { _, _, candidate in
            let state = try #require(fixture.store.load().pullRequestAutomation[AutofixFixture.key])
            #expect(state.feedbackPhase == .preparing)
            #expect(state.preparingThreadIDs == ["thread"])
            #expect(state.handledEvents.isEmpty)
            if cancel {
                fixture.store.update { value in
                    value.pullRequestAutomation[AutofixFixture.key]?.preparingThreadIDs?.remove("thread")
                }
            }
            return candidate.text
        }
        let deliver = driver.deliver
        driver.deliver = { attempt, text in
            let state = try #require(fixture.store.load().pullRequestAutomation[AutofixFixture.key])
            #expect(state.feedbackPhase == .preparing)
            #expect(state.handledEvents.contains("comment:comment"))
            try await deliver(attempt, text)
        }
        await AutofixCoordinator().refresh(store: fixture.store, driver: driver)
        let state = try #require(fixture.store.load().pullRequestAutomation[AutofixFixture.key])
        #expect(state.feedbackPhase == .fixing)
        #expect(state.preparingThreadIDs == nil)
        #expect((state.resolutions["thread"] == nil) == cancel)
        #expect(state.handledEvents.contains("comment:comment"))
    }

    @Test(arguments: [false, true])
    func `optional failures follow the shared checks selection`(include: Bool) async throws {
        let fixture = try AutofixFixture()
        fixture.store.update { metadata in
            metadata.pullRequestAutomation[AutofixFixture.key]?.autofixCI = true
            metadata.pullRequestAutomation[AutofixFixture.key]?.startLoop()
        }
        var driver = await fixture.driver()
        driver.includesOptionalChecks = { _ in include }
        await fixture.update { state in
            state.checkConclusion = "SUCCESS"
            state.optionalConclusion = "FAILURE"
            state.checksComplete = false
        }
        await AutofixCoordinator().refresh(store: fixture.store, driver: driver)
        #expect(await fixture.state.deliveries.count == (include ? 1 : 0))
    }

    @Test(arguments: ["blocked", "stopped", "session", "head"])
    func `supplemental feedback rechecks the loop and target`(change: String) async throws {
        let fixture = try AutofixFixture()
        fixture.store.update { metadata in
            metadata.pullRequestAutomation[AutofixFixture.key]?.autofixReviews = true
            metadata.pullRequestAutomation[AutofixFixture.key]?.startLoop()
        }
        await fixture.update { state in
            state.comments = [AutofixFixture.thread("first")]
            state.writers = ["human"]
        }
        let coordinator = AutofixCoordinator()
        await coordinator.refresh(store: fixture.store, driver: fixture.driver())
        await fixture.update { state in
            state.activity = change == "blocked" ? .blocked : .working
            state.hasSession = change != "session"
            if change == "head" {
                state.freshHead = "different"
            }
            state.comments.append(AutofixFixture.thread("second", comment: "second"))
        }
        if change == "stopped" {
            fixture.store.update { $0.pullRequestAutomation[AutofixFixture.key]?.stopLoop() }
        }
        await coordinator.refresh(store: fixture.store, driver: fixture.driver())
        #expect(await fixture.state.deliveries.count == 1)
        #expect(fixture.store
            .load()
            .pullRequestAutomation[AutofixFixture.key]?
            .handledEvents
            .contains("comment:second") == false)
    }

    @Test
    func `available failures and reviews do not wait for other jobs or reviewers`() async throws {
        let fixture = try AutofixFixture()
        fixture.store.update { metadata in
            metadata.pullRequestAutomation[AutofixFixture.key]?.autofixCI = true
            metadata.pullRequestAutomation[AutofixFixture.key]?.autofixBots = true
            metadata.pullRequestAutomation[AutofixFixture.key]?.startLoop()
        }
        await fixture.update { state in
            state.checksComplete = false
            state.optionalComplete = false
            state.requestedReviewers = ["coderabbitai"]
            state.comments = [AutofixFixture.thread("review", author: "coderabbitai", type: "Bot")]
        }
        await AutofixCoordinator().refresh(store: fixture.store, driver: fixture.driver())
        #expect(await fixture.state.deliveries.count == 1)
        #expect(await fixture.state.deliveries.first?.sources == [.checks, .codeRabbit])
        #expect(fixture.store.load().pullRequestAutomation[AutofixFixture.key]?.resolutions["review"] != nil)
    }

    @Test
    func `new feedback joins a working attempt once and stale results cannot complete it`() async throws {
        let fixture = try AutofixFixture()
        fixture.store.update { metadata in
            metadata.pullRequestAutomation[AutofixFixture.key]?.autofixReviews = true
            metadata.pullRequestAutomation[AutofixFixture.key]?.startLoop()
        }
        await fixture.update { state in
            state.comments = [AutofixFixture.thread("first")]
            state.writers = ["human"]
        }
        let coordinator = AutofixCoordinator()
        await coordinator.refresh(store: fixture.store, driver: fixture.driver())
        let first = try #require(await fixture.state.deliveries.first)
        fixture.store.update { $0.pullRequestAutomation[AutofixFixture.key]?.resolutions["first"] = nil }
        await fixture.update { state in
            state.activity = .working
            state.isDirty = true
            state.comments.append(AutofixFixture.thread("second", comment: "second"))
        }
        await coordinator.refresh(store: fixture.store, driver: fixture.driver())
        await coordinator.refresh(store: fixture.store, driver: fixture.driver())
        #expect(await fixture.state.deliveries.count == 2)
        let latest = try #require(await fixture.state.deliveries.last)
        #expect(latest.id != first.id)
        #expect(Set(latest.threads.keys) == ["first", "second"])
        #expect(fixture.store.load().pullRequestAutomation[AutofixFixture.key]?.resolutions["first"] == nil)
        #expect(await fixture.state.prompts.last?.contains("Fix first") == false)
        await fixture.update { state in
            state.activity = .done
            state.isDirty = false
            state.result = AutofixResult(
                attemptID: first.id, head: first.head, commit: "head", addressedThreadIDs: ["first"],
            )
        }
        await coordinator.refresh(store: fixture.store, driver: fixture.driver())
        #expect(fixture.store.load().pullRequestAutomation[AutofixFixture.key]?.attempt?.id == latest.id)
        await fixture.complete(addressed: ["first", "second"])
        await coordinator.refresh(store: fixture.store, driver: fixture.driver())
        #expect(fixture.store.load().pullRequestAutomation[AutofixFixture.key]?.resolutions["first"] == nil)
    }
}
