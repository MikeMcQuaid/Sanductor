@testable import DashboardFeature
import Foundation
import SanductorDomain
import Synchronization
import Testing

@MainActor
extension SessionNavigationTests {
    @Test
    func `the repository finder follows the highlighted name as listings and suggestions arrive`() {
        let search = RepositorySearch("owner/tool")
        let suggestions = ["owner/toolkit"]
        var selection = RepositoryFinderSelection()
        let initial = selection.visible(search.results(suggestions: suggestions))
        #expect(initial == ["owner/tool", "owner/toolkit"])
        selection[initial] = 1

        let listed = selection.visible(search.results(suggestions: suggestions, repositories: ["owner/other"]))
        #expect(listed == ["owner/toolkit", "owner/tool"])
        #expect(selection[listed] == 0)
        let refreshed = selection.visible(search.results(suggestions: ["Owner/Toolkit", "Owner/tool"]))
        #expect(refreshed[selection[refreshed]] == "Owner/Toolkit")
        #expect(selection[["other/repo"]] == 0)
    }

    @Test
    func `a highlighted repository stays visible when new suggestions fill the list`() {
        var selection = RepositoryFinderSelection()
        selection[["owner/tool"]] = 0
        let results = selection.visible((1 ... 20).map { "owner/project-\($0)" } + ["owner/tool"])
        #expect(results.count == 15)
        #expect(results[selection[results]] == "owner/tool")
    }

    @Test
    func `repository choices use the loaded sidebar without touching the filesystem`() {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(atPath: fixture.root) }
        let model = fixture.model
        #expect(FileManager.default.fileExists(atPath: fixture.repository.path) == false)
        #expect(model.repositories == [fixture.repository])
        model.groups = []
        #expect(model.repositories.isEmpty)
    }

    @Test
    func `git safety checks read the power source once for all repositories`() {
        let fixture = Fixture()
        defer { try? FileManager.default.removeItem(atPath: fixture.root) }
        let model = fixture.model
        model.hasLoaded = true
        model.groups += [RepositoryGroup(repository: Repository(name: "second", path: "/second"), items: [])]
        let reads = Mutex(0)
        model.isOnBattery = { reads.withLock { $0 += 1 }; return true }
        _ = model.gitReadScope(forcing: [])
        #expect(reads.withLock { $0 } == 1)
    }
}
