import AppKit
@testable import DashboardFeature
import SanductorData
import SanductorDomain
import SwiftUI
import Testing

@MainActor
extension SessionNavigationTests {
    @Test(arguments: [false, true])
    func `a saved out of office period can be switched off and on in Settings`(workingHours: Bool) async throws {
        let saved = AppSettings.workMode
        defer { AppSettings.workMode = saved }
        var mode = WorkMode()
        mode.isEnabled = workingHours
        mode.outOfOfficeUntil = Date().addingTimeInterval(3_600)
        AppSettings.workMode = mode
        let fixture = Fixture()
        defer { fixture.close() }
        let host = NSHostingView(rootView: WorkModeSettingsPane(dashboard: fixture.model))
        let window = Fixture.window(hosting: host)
        defer { window.close() }
        func switches(in view: NSView) -> [NSSwitch] {
            if let control = view as? NSSwitch {
                return [control]
            }
            return view.subviews.flatMap { switches(in: $0) }
        }
        for enabled in [false, true, false] {
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            let controls = switches(in: host)
            if enabled {
                #expect(controls.count == (workingHours ? 3 : 2))
            } else {
                #expect(controls.count == 1)
            }
            let control = try #require(controls.first)
            #expect(control.state == (enabled ? .off : .on))
            control.state = enabled ? .on : .off
            #expect(control.sendAction(control.action, to: control.target))
            host.layoutSubtreeIfNeeded()
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            #expect(AppSettings.workMode.isOutOfOffice(at: Date()) == enabled)
            #expect(AppSettings.workMode.isEnabled == workingHours)
        }
    }

    @Test
    func `work organisations exclude users and retain selected outside organisations`() async {
        let fixture = Fixture(runner: WorkOrganisationRunner())
        defer { fixture.close() }
        let found = await fixture.model.workModeOrganisations(selected: ["mikemcquaid", "OtherUser", "OutsideOrg"])
        #expect(found.choices == ["Homebrew", "OutsideOrg"])
        #expect(found.users == ["MikeMcQuaid", "OtherUser"])
    }

    @Test(arguments: [false, true])
    func `work mode hides repositories and selection without dropping running state`(individual: Bool) throws {
        let saved = AppSettings.workMode
        defer { AppSettings.workMode = saved }
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(atPath: fixture.root) }
        let model = fixture.model
        let original = try #require(model.groups.first)
        model.groups = [
            RepositoryGroup(
                repository: Repository(name: "repo", path: original.repository.path, fullName: "Work/repo"),
                items: original.items.map { item in item.with(session: AgentSession(
                    name: "session", agent: .codexCLI, status: .running, paneID: "pane",
                ))
                },
            ),
        ]
        model.selection = original.items.first
        var mode = WorkMode()
        mode.isEnabled = true
        mode.organisations = individual ? [] : ["work"]
        mode.repositories = individual ? ["work/repo"] : []
        mode.weekdays = []
        AppSettings.workMode = mode
        model.refreshWorkMode()
        #expect(model.visibleGroups.isEmpty)
        #expect(model.publishedSidebar.first?.isHidden == true)
        #expect(model.publishedSidebar.first?.entries.isEmpty == true)
        #expect(model.publishedSidebar.first?.worktrees.isEmpty == true)
        #expect(model.selection == nil)
        #expect(model.groups.first?.items.count == original.items.count)
        model.selection = original.items.first
        #expect(model.selection == nil)
        mode.isEnabled = false
        AppSettings.workMode = mode
        model.refreshWorkMode()
        #expect(model.visibleGroups == model.groups)
        #expect(model.publishedSidebar.first?.isHidden == false)
        #expect(model.publishedSidebar.first?.entries.count == original.items.count)
    }
}

// MARK: - WorkOrganisationRunner

private struct WorkOrganisationRunner: ProcessRunner {
    func run(
        _ arguments: [String], workingDirectory _: String?, environment _: [String: String], outputLimit _: Int?,
    ) -> ProcessResult {
        let output =
            if arguments.contains("user") {
                "MikeMcQuaid"
            } else if arguments.contains("user/orgs?per_page=100") {
                "Homebrew"
            } else if arguments.contains("users/OutsideOrg") {
                "Organization"
            } else {
                "User"
            }
        return ProcessResult(status: 0, standardOutput: output, standardError: "")
    }
}
