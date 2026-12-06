@testable import SanductorData
import Testing

extension AutofixStreamingTests {
    @Test
    func `combining feedback marks new threads and retains cancellations`() async throws {
        let fixture = try AutofixFixture()
        fixture.store.update { value in
            value.pullRequestAutomation[AutofixFixture.key]?.autofixReviews = true
            value.pullRequestAutomation[AutofixFixture.key]?.autofixLocalReviews = true
            value.pullRequestAutomation[AutofixFixture.key]?.startLoop()
        }
        await fixture.update { state in
            state.comments = [AutofixFixture.thread("first")]
            state.writers = ["human"]
        }
        var driver = await fixture.driver()
        driver.feedbackChanged = {
            guard fixture.store.load().pullRequestAutomation[AutofixFixture.key]?.preparingThreadIDs == ["first"] else {
                return
            }

            fixture.store.update { $0.pullRequestAutomation[AutofixFixture.key]?.preparingThreadIDs?.remove("first") }
            await fixture.update { $0.comments.append(AutofixFixture.thread("second", comment: "another")) }
        }
        await AutofixCoordinator().refresh(store: fixture.store, driver: driver)
        let state = try #require(fixture.store.load().pullRequestAutomation[AutofixFixture.key])
        #expect(state.resolutions["first"] == nil)
        #expect(state.resolutions["second"]?.commentID == "another")
        #expect(state.handledEvents.contains("comment:another"))
    }
}
