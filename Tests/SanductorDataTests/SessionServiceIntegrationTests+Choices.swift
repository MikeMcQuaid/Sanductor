import Foundation
@testable import SanductorData
import SanductorDomain
import Testing

extension SessionServiceIntegrationTests {
    @Test
    func `invalid saved model choices fail before creating a worktree`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        await #expect(throws: SessionServiceError.self) {
            try await world.service.createSession(
                repository: world.repository,
                prompt: "Invalid effort",
                agent: .claudeCode,
                options: AgentLaunchOptions(model: "fable", effort: "ultra"),
            )
        }
        #expect(FileManager.default.fileExists(atPath: world.paths.worktreesDirectory) == false)
    }

    @Test
    func `undiscovered models start on the CLI's own defaults`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let options = try world.service.validate(AgentLaunchOptions(model: "gpt-6-sol", effort: "max"), for: .codexCLI)
        #expect(options.model == nil)
        #expect(options.effort == nil)
    }

    @Test
    func `an agent launched without a prompt waits for one in its worktree`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = try await world.service.createWorktreePath(repository: world.repository, branch: "feature")
        let worktree = try #require(await world.service.git.worktrees(of: world.repository).first { $0.path == path })

        let name = try await world.service.launchAgent(
            in: worktree, prompt: "", agent: .claudeCode, options: AgentLaunchOptions(model: "fable", effort: "max"),
        )

        let arguments = path + "/agent-arguments.txt"
        #expect(await TestSupport.poll {
            (try? String(contentsOfFile: arguments, encoding: .utf8)) == "--model fable --effort max"
        })
        #expect(await world.service.hasLiveSession(worktreePath: path))
        let metadata = world.service.store.load()
        #expect(metadata.sessionsByWorktree[path] == name)
        #expect(metadata.temporaryPromptFiles.isEmpty)
    }
}
