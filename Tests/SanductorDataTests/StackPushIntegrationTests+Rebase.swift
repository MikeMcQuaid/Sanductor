import Foundation
@testable import SanductorData
import Testing

extension StackPushIntegrationTests {
    enum RemoteRebase: CaseIterable {
        case unchanged
        case pushReflogOnly
        case localReflogOnly
        case extraCommit
        case changedPatch
        case changedMessage
    }

    @Test(arguments: RemoteRebase.allCases)
    func `pushing a locally edited stack recognises only equivalent remote rebases`(
        rewrite: RemoteRebase,
    ) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        let origin = world.root + "/origin.git"
        let git = world.service.git
        try await BranchStackIntegrationTests.signable(path)
        try await TestSupport.runGit(["clone", "--bare", path, origin], in: path)
        try await TestSupport.runGit(["remote", "add", "origin", origin], in: path)
        try await TestSupport.runGit(["fetch", "origin"], in: path)
        try await TestSupport.runGit(["remote", "set-head", "origin", "main"], in: path)
        for branch in ["lower", "upper"] {
            try await TestSupport.runGit(["checkout", "-b", branch], in: path)
            try await BranchStackIntegrationTests.commit(branch, in: path)
        }
        try await TestSupport.runGit(["push", "origin", "lower", "upper"], in: path)
        try await rebaseStack(rewrite, in: world)
        try await TestSupport.runGit(["fetch", "--prune", "origin"], in: path)
        for (branch, parent) in [("lower", "origin/main"), ("upper", "lower")] {
            try await TestSupport.runGit(["checkout", "-B", branch, "--no-track", parent], in: path)
            try await BranchStackIntegrationTests.signedCommit("edited " + branch, in: path)
            #expect(await git.refWasBranchTip(worktreePath: path, branch: branch, ref: "origin/" + branch) == false)
            if rewrite == .pushReflogOnly || rewrite == .localReflogOnly {
                let prefix = rewrite == .pushReflogOnly ? "refs/heads/" : "refs/remotes/origin/"
                try await TestSupport.runGit(["reflog", "expire", "--expire=now", prefix + branch], in: path)
            }
        }

        let worktree = StackedSessionIntegrationTests.worktree("upper", at: path, in: world.repository)
        let upper = try #require(await git.tip(of: "origin/upper", worktreePath: path))
        let lower = try #require(await git.tip(of: "origin/lower", worktreePath: path))
        let tips = ["rev-parse", "lower", "upper"]
        let local = try await TestSupport.runGit(tips, in: path).standardOutput
        switch rewrite {
        case .localReflogOnly,
             .pushReflogOnly,
             .unchanged:
            #expect(try await world.service.pushStack(worktree: worktree) == ["lower", "upper"])
            #expect(try await TestSupport.runGit(tips, in: origin).standardOutput == local)

        case .changedMessage,
             .changedPatch,
             .extraCommit:
            let error = await #expect(throws: SessionServiceError.self) {
                try await world.service.pushStack(worktree: worktree)
            }
            let parent = try #require(await git.tip(of: "origin/upper^", worktreePath: path))
            #expect(error?.message.contains(rewrite == .changedMessage ? parent : upper) == true)
            #expect(error?.message.contains(lower) == false)
            #expect(await git.tip(of: "lower", worktreePath: origin) == lower)
            #expect(await git.tip(of: "upper", worktreePath: origin) == upper)
        }
        #expect(try await TestSupport.runGit(tips, in: path).standardOutput == local)
    }

    private func rebaseStack(_ rewrite: RemoteRebase, in world: World) async throws {
        let other = world.root + "/other"
        try await TestSupport.runGit(["clone", world.root + "/origin.git", other], in: world.root)
        try await TestSupport.runGit(["config", "user.name", "GitHub"], in: other)
        try await TestSupport.runGit(["config", "user.email", "noreply@example.com"], in: other)
        try await BranchStackIntegrationTests.commit("merged", in: other)
        try await TestSupport.runGit(["branch", "upper", "origin/upper"], in: other)
        try await TestSupport.runGit(["rebase", "--onto", "main", "origin/main", "upper"], in: other)
        try await TestSupport.runGit(["branch", "lower", "upper^"], in: other)
        switch rewrite {
        case .localReflogOnly,
             .pushReflogOnly,
             .unchanged:
            break

        case .extraCommit:
            // Even a patch in the local reflog cannot increase the number pushed.
            try await BranchStackIntegrationTests.commit("extra", in: world.repository.path)
            try await BranchStackIntegrationTests.commit("extra", in: other)

        case .changedPatch:
            try "foreign".write(toFile: other + "/upper.txt", atomically: true, encoding: .utf8)
            try await TestSupport.runGit(["commit", "--amend", "--no-edit", "-a"], in: other)

        case .changedMessage:
            // Only the upper branch carries the reworded parent beneath its unchanged patch.
            try await TestSupport.runGit(["checkout", "-B", "upper", "lower"], in: other)
            try await TestSupport.runGit(["commit", "--amend", "-m", "lower", "-m", "New body"], in: other)
            try await TestSupport.runGit(["cherry-pick", "origin/upper"], in: other)
        }
        try await TestSupport.runGit(["checkout", "main"], in: other)
        try await BranchStackIntegrationTests.commit("later", in: other)
        try await TestSupport.runGit(["push", "origin", "main", "+lower", "+upper"], in: other)
    }
}
