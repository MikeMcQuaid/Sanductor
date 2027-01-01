import Foundation
@testable import SanductorData
import Testing

struct PullRequestTemplateTests {
    @Test
    func `missing defaults are cached by owner and transient failures are retried`() async throws {
        let root = try TestSupport.temporaryDirectory("templates")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let runner = RecordingRunner()
        let store = PullRequestStore(
            github: GitHubClient(runner: runner) { true }, store: MetadataStore(file: root + "/state.json"),
        )
        runner.status = 1
        runner.standardError = "gh: Could not resolve to a Repository with the name 'example/.github'."
        #expect(await store.defaultTemplate(owner: "example")?.isEmpty == true)
        runner.standardError = "Network unavailable"
        #expect(await store.defaultTemplate(owner: "another") == nil)
        runner.status = 0
        runner.standardOutput = "## Another template"
        #expect(await store.defaultTemplate(owner: "example")?.isEmpty == true)
        #expect(await store.defaultTemplate(owner: "another") == "## Another template")
        #expect(runner.commands.count == 3)
    }

    @Test
    func `the owner's default is a cached fallback behind the worktree and git`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        try await TestSupport.runGit(["remote", "add", "origin", "https://github.com/example/repo.git"], in: path)
        let runner = RecordingRunner()
        runner.standardOutput = "## Inherited\n"
        let service = world.service(herdr: world.herdr, github: GitHubClient(runner: runner) { true })
        #expect(await service.pullRequestTemplate(at: path, revision: "HEAD") == nil)
        #expect(runner.commands.isEmpty)
        #expect(await service.pullRequestTemplate(at: path) == "## Inherited")
        #expect(await service.pullRequestTemplate(at: path) == "## Inherited")
        #expect(runner.commands.count == 1)
        #expect(runner.commands.first?.contains("owner=example") == true)

        let file = path + "/PULL_REQUEST_TEMPLATE.md"
        try "Tracked".write(toFile: file, atomically: true, encoding: .utf8)
        try await TestSupport.runGit(["add", "PULL_REQUEST_TEMPLATE.md"], in: path)
        try await TestSupport.runGit(["commit", "-m", "Add template"], in: path)
        try "Edited".write(toFile: file, atomically: true, encoding: .utf8)
        #expect(await service.pullRequestTemplate(at: path) == "Edited")
        try FileManager.default.removeItem(atPath: file)
        #expect(await service.pullRequestTemplate(at: path) == "Tracked")
        #expect(runner.commands.count == 1)
    }
}
