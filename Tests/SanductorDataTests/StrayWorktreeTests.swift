import Foundation
@testable import SanductorData
import SanductorDomain
import Testing

/// Which worktrees reach the sidebar: those a person or Sanductor
/// made, wherever their checkout lists them, but never the build
/// worktrees Claude Code and Codex make for themselves.
struct StrayWorktreeTests {
    @Test(arguments: ["--merge", "--apply"], [false, true])
    func `a sidebar refresh keeps the branch being rebased in a differently named directory`(
        backend: String, mainCheckout: Bool,
    ) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let repo = world.repository
        let branch = "renamed/feature"
        let path = mainCheckout ? repo.path : world.service.worktreeContainer(repository: repo) + "/pr-123"
        try await TestSupport.runGit(["branch", branch, "main"], in: repo.path)
        try "base\n".write(toFile: repo.path + "/README.md", atomically: true, encoding: .utf8)
        try await TestSupport.runGit(["commit", "-am", "Change base"], in: repo.path)
        try await TestSupport.runGit(
            mainCheckout ? ["switch", branch] : ["worktree", "add", path, branch], in: repo.path,
        )
        try "feature\n".write(toFile: path + "/README.md", atomically: true, encoding: .utf8)
        try await TestSupport.runGit(["commit", "-am", "Change feature"], in: path)

        let git = world.service.git
        let result = try await git.git(["rebase", backend, "main", branch], in: path, allowFailure: true)
        try #require(result.status == 1)
        #expect(await git.currentBranch(worktreePath: path) == nil)
        if mainCheckout {
            #expect(await world.service.mainCheckout(of: repo, baseRef: "origin/main").branch == branch)
        } else {
            #expect(try await git.worktrees(of: repo).map(\.branch) == [branch])
            #expect(world.service.strayWorktrees(of: repo).map(\.branch) == [branch])
        }
        try await TestSupport.runGit(["rebase", "--skip"], in: path)
        #expect(await git.currentBranch(worktreePath: path) == branch)
    }

    @Test
    func `a stray worktree from a foreign base clone is listed`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let container = world.paths.worktreesDirectory + "/repo"
        let base = container + "/.base"
        try FileManager.default.createDirectory(atPath: container, withIntermediateDirectories: true)
        try await TestSupport.runGit(["clone", "-q", world.repository.path, base], in: world.root)
        try await TestSupport.runGit(
            ["worktree", "add", "-q", "-b", "stray_work", container + "/stray_work"],
            in: base,
        )

        let overview = await world.service.overview()
        let item = overview.groups.first?.items.first { $0.worktree.branch == "stray_work" }
        #expect(item != nil)
        #expect(item?.worktree.path == container + "/stray_work")
        // Branch work and deletion must land on the owning clone,
        // not the canonical checkout that never heard of the branch.
        #expect(item?.worktree.repositoryPath == base)
    }

    @Test
    func `agent tools' own worktrees are not listed`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let paths = [
            world.root + "/home/.codex/worktrees/9868/repo",
            world.repository.path + "/.claude/worktrees/build",
            world.root + "/elsewhere/by_hand",
        ]
        for (index, path) in paths.enumerated() {
            try await TestSupport.runGit(
                ["worktree", "add", "-q", "-b", "work_" + String(index), path],
                in: world.repository.path,
            )
        }

        let overview = await world.service.overview()
        let listed = Set(overview.groups.first?.items.map(\.worktree.path) ?? [])
        #expect(listed.contains(paths[0]) == false)
        #expect(listed.contains(paths[1]) == false)
        #expect(listed.contains(paths[2]))
    }
}
