@testable import DashboardFeature
import Foundation
import SanductorData
import SanductorDomain
import Testing

extension PromptsModelTests {
    @Test
    func `out of office pauses only work schedules and manual starts until return`() async throws {
        let fixture = SessionNavigationTests.Fixture()
        defer { fixture.close() }
        let (work, personal) = saveWorkAndPersonalPrompts(in: fixture)
        let model = makeModel(fixture)
        var mode = WorkMode()
        let until = try #require(work.schedule?.nextRun(after: model.now()))
        mode.repositories = ["work/project"]
        mode.outOfOfficeUntil = until
        model.workMode = { mode }
        var launches = [UUID]()
        model.launch = { prompt, _ in launches.append(prompt.id); return "session" }
        await model.runDue()
        #expect(launches == [personal.id])
        #expect(model.prompts.first?.lastRun == nil)
        #expect(model.prompts.first?.nextRun == until)
        await model.start(work)
        await model.start(personal)
        #expect(launches == [personal.id, personal.id])
        model.now = { until }
        await model.runDue()
        #expect(launches == [personal.id, personal.id, work.id, personal.id])
    }

    @Test(arguments: [false, true])
    func `only work schedules catch up from the return time`(dueSinceReturn: Bool) async throws {
        let fixture = SessionNavigationTests.Fixture()
        defer { fixture.close() }
        let (work, personal) = saveWorkAndPersonalPrompts(in: fixture)
        let model = makeModel(fixture)
        let firstRunBack = try #require(work.schedule?.nextRun(after: model.now()))
        var mode = WorkMode()
        mode.organisations = ["work"]
        mode.outOfOfficeUntil = dueSinceReturn ? firstRunBack : firstRunBack.addingTimeInterval(1)
        model.workMode = { mode }
        model.now = { firstRunBack.addingTimeInterval(60) }
        var launches = [UUID: Date]()
        model.launch = { prompt, due in launches[prompt.id] = due; return "session" }
        await model.runDue()
        #expect(launches[work.id] == (dueSinceReturn ? firstRunBack : nil))
        #expect(launches[personal.id] == personal.nextRun)
        #expect(try #require(model.prompts.first?.nextRun) > model.now())
    }

    @Test(arguments: [false, true])
    func `outside working hours schedules run with or without a snooze`(snoozed: Bool) async throws {
        let fixture = SessionNavigationTests.Fixture()
        defer { fixture.close() }
        _ = saveWorkAndPersonalPrompts(in: fixture)
        let model = makeModel(fixture)
        var mode = WorkMode()
        mode.isEnabled = true
        mode.weekdays = []
        mode.organisations = ["work"]
        mode.snoozeUntil = snoozed ? .distantFuture : nil
        model.workMode = { mode }
        var launched = [String]()
        model.launch = { prompt, _ in launched.append(prompt.repositoryPath); return "session" }
        await model.runDue()
        #expect(launched == ["/work", "/personal"])
        #expect(try #require(model.prompts.first?.nextRun) > model.now())
        #expect(model.prompts.first?.lastRun == model.now())
    }

    private func saveWorkAndPersonalPrompts(in fixture: SessionNavigationTests.Fixture) -> (SavedPrompt, SavedPrompt) {
        var work = prompt()
        work.repositoryPath = "/work"
        var personal = prompt()
        personal.repositoryPath = "/personal"
        var workRepo = CachedRepository()
        workRepo.path = work.repositoryPath
        workRepo.fullName = "Work/Project"
        var personalRepo = CachedRepository()
        personalRepo.path = personal.repositoryPath
        personalRepo.fullName = "Home/Project"
        fixture.model.store.update { metadata in
            metadata.savedPrompts = [work, personal]
            metadata.cachedSidebar = [workRepo, personalRepo]
        }
        return (work, personal)
    }
}
