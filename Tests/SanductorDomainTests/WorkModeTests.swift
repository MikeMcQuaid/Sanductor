import Foundation
import SanductorDomain
import Testing

struct WorkModeTests {
    @Test(arguments: [false, true], [0, 2_000, 4_000])
    func `legacy holidays carry over to a single return date`(enabled: Bool, returnTime: Int) throws {
        let data = Data("""
        {"isEnabled":\(enabled),"organisations":[],"weekdays":[],"startMinute":540,"endMinute":1020,
         "holidayUntil":3000,"outOfOfficeUntil":\(returnTime == 0 ? "null" : String(returnTime))}
        """.utf8)
        let mode = try JSONDecoder().decode(WorkMode.self, from: data)
        let expected = enabled ? max(returnTime, 3_000) : returnTime
        #expect(mode.outOfOfficeUntil == (expected == 0 ? nil : Date(timeIntervalSinceReferenceDate: Double(expected))))
        let encoded = try JSONEncoder().encode(mode)
        #expect(try #require(String(data: encoded, encoding: .utf8)).contains("holidayUntil") == false)
    }

    @Test(arguments: [false, true])
    func `out of office hides and silences work regardless of working hours`(filterEnabled: Bool) throws {
        let date = Date(timeIntervalSince1970: 1_000)
        let until = date.addingTimeInterval(900)
        var mode = WorkMode()
        mode.isEnabled = filterEnabled
        mode.startMinute = 0
        mode.endMinute = 0
        mode.weekdays = Set(1 ... 7)
        mode.organisations = ["Work"]
        mode.repositories = ["Other/Project"]
        mode.snoozeUntil = date.addingTimeInterval(60)
        mode.outOfOfficeUntil = until

        let work = Repository(name: "Project", path: "/work", fullName: "Other/Project")
        let personal = Repository(name: "Home", path: "/personal", fullName: "Other/Home")
        #expect(try JSONDecoder().decode(WorkMode.self, from: JSONEncoder().encode(mode)) == mode)
        #expect(mode.isOutOfOffice(at: date))
        #expect(mode.hiddenOrganisations(at: date) == ["work"])
        #expect(mode.hiddenRepositories(at: date) == ["other/project"])
        #expect(mode.silences(work, at: date))
        #expect(mode.silences(personal, at: date) == false)
        #expect(mode.nextBoundary(after: date) == until)
        #expect(mode.isOutOfOffice(at: until) == false)
        #expect(mode.hiddenOrganisations(at: until).isEmpty)
        #expect(mode.silences(work, at: until) == false)
    }

    @Test
    func `snooze expires after fifteen minutes outside working hours`() {
        let date = Date(timeIntervalSince1970: 1_000)
        var mode = WorkMode()
        mode.isEnabled = true
        mode.weekdays = []
        mode.organisations = ["Work"]
        mode.snoozeUntil = date.addingTimeInterval(900)
        #expect(mode.hiddenOrganisations(at: date).isEmpty)
        #expect(mode.nextBoundary(after: date) == mode.snoozeUntil)
        #expect(mode.hiddenOrganisations(at: date.addingTimeInterval(900)) == ["work"])
    }

    @Test
    func `individual work repositories leave other repositories of their owner visible`() {
        var mode = WorkMode()
        mode.isEnabled = true
        mode.repositories = ["MikeMcQuaid/WebCoyote"]
        mode.weekdays = []
        #expect(mode.hiddenRepositories(at: Date()) == ["mikemcquaid/webcoyote"])
    }

    @Test
    func `disabled working hours ignore a saved snooze`() {
        var mode = WorkMode()
        mode.organisations = ["Work"]
        mode.snoozeUntil = .distantFuture
        #expect(mode.hiddenOrganisations(at: Date()).isEmpty)
        #expect(mode.nextBoundary(after: Date()) == nil)
    }

    @Test
    func `snoozing work visibility never restores notifications`() {
        let date = Date()
        var mode = WorkMode()
        mode.isEnabled = true
        mode.weekdays = []
        mode.repositories = ["Work/Project"]
        mode.snoozeUntil = date.addingTimeInterval(900)
        let work = Repository(name: "Project", path: "/work", fullName: "work/project")
        let personal = Repository(name: "Other", path: "/personal", fullName: "work/other")
        #expect(mode.hiddenRepositories(at: date).isEmpty)
        #expect(mode.silences(work, at: date))
        #expect(mode.silences(personal, at: date) == false)
        mode.isEnabled = false
        #expect(mode.silences(work, at: date) == false)
    }

    @Test
    func `existing work settings decode with new settings unset`() throws {
        let data = Data(
            #"{"isEnabled":true,"organisations":["Work"],"weekdays":[2],"startMinute":540,"endMinute":1020}"#.utf8,
        )
        let mode = try JSONDecoder().decode(WorkMode.self, from: data)
        #expect(mode.organisations == ["Work"])
        #expect(mode.repositories.isEmpty)
        #expect(mode.outOfOfficeUntil == nil)
        #expect(mode.snoozeUntil == nil)
    }

    @Test(arguments: [
        ("2026-10-30T08:59:00Z", false), ("2026-10-30T09:00:00Z", true),
        ("2026-10-30T16:59:00Z", true), ("2026-10-30T17:00:00Z", false),
        ("2026-10-31T12:00:00Z", false),
    ])
    func `working hours include the start and exclude the end`(instant: String, working: Bool) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let date = try #require(ISO8601DateFormatter().date(from: instant))
        var mode = WorkMode()
        mode.organisations = ["Example"]
        #expect(mode.hiddenOrganisations(at: date, calendar: calendar).isEmpty)
        mode.isEnabled = true
        #expect(mode.isWorking(at: date, calendar: calendar) == working)
        #expect(mode.hiddenOrganisations(at: date, calendar: calendar) == (working ? [] : ["example"]))
        #expect(try #require(mode.nextBoundary(after: date, calendar: calendar)) > date)
    }

    @Test
    func `a Friday overnight work extends into Saturday`() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        var mode = WorkMode()
        mode.startMinute = 22 * 60
        mode.endMinute = 2 * 60
        let early = try #require(ISO8601DateFormatter().date(from: "2026-10-31T01:00:00Z"))
        let late = try #require(ISO8601DateFormatter().date(from: "2026-10-31T22:00:00Z"))
        #expect(mode.isWorking(at: early, calendar: calendar))
        #expect(mode.isWorking(at: late, calendar: calendar) == false)
    }
}
