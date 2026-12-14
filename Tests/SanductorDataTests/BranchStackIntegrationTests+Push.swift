@testable import SanductorData
import Testing

extension BranchStackIntegrationTests {
    @Test(arguments: [(false, false), (true, false), (false, true)])
    func `a stack publishes all its refs in one remote transaction`(rejectTip: Bool, narrow: Bool) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        let origin = world.root + "/origin.git"
        try await Self.signable(path)
        try await TestSupport.runGit(["clone", "--bare", path, origin], in: path)
        try await TestSupport.runGit(["remote", "add", "origin", origin], in: path)
        if narrow {
            try await TestSupport.runGit(["remote", "set-branches", "origin", "main"], in: path)
        }
        try await TestSupport.runGit(["fetch", "origin"], in: path)
        try await TestSupport.runGit(["remote", "set-head", "origin", "main"], in: path)
        let branches = ["lower", "middle", "upper"]
        for branch in branches {
            try await TestSupport.runGit(["checkout", "-b", branch], in: path)
            try await Self.signedCommit(branch, in: path)
        }
        let worktree = StackedSessionIntegrationTests.worktree("upper", at: path, in: world.repository)
        if rejectTip {
            try await TestSupport.runGit(["push", "origin", "upper"], in: path)
            let original = try await Self.tip(of: "upper", in: origin)
            try await TestSupport.runGit(["commit", "--amend", "-S", "-m", "rewritten"], in: path)
            try await TestSupport.runGit(["config", "receive.denyNonFastForwards", "true"], in: origin)
            await #expect(throws: (any Error).self) {
                try await world.service.pushStack(worktree: worktree)
            }
            #expect(world.service.pullRequests.pushedTip(for: worktree) == nil)
            #expect(try await Self.tip(of: "upper", in: origin) == original)
            for branch in branches.dropLast() {
                #expect(await world.service.git.refExists(worktreePath: origin, ref: "refs/heads/" + branch) == false)
            }
        } else {
            let tip = try #require(await world.service.git.tip(of: "upper", worktreePath: path))
            try await TestSupport.runGit(["branch", tip, "main"], in: path)
            #expect(try await world.service.pushStack(worktree: worktree) == branches)
            for branch in branches {
                let entry = StackedSessionIntegrationTests.worktree(branch, at: path, in: world.repository)
                let published = try await Self.tip(of: branch, in: origin)
                #expect(try await Self.tip(of: branch, in: path) == published)
                #expect(world.service.pullRequests.pushedTip(for: entry) == published.trimmingCharacters(in: .newlines))
            }
        }
    }

    @Test(arguments: [false, true], ["local", "published", "deleted"])
    func `pushing a stack includes published higher branches and leaves unpublished ones local`(
        unsignedTop: Bool, middleState: String,
    ) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        try await Self.signable(path)
        try await Self.signedCommit("base", in: path)
        let origin = world.root + "/origin.git"
        try await TestSupport.runGit(["clone", "-q", "--bare", path, origin], in: path)
        try await TestSupport.runGit(["remote", "add", "origin", origin], in: path)
        try await TestSupport.runGit(["fetch", "origin"], in: path)
        try await TestSupport.runGit(["symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main"], in: path)
        for branch in ["lower", "middle", "upper"] {
            try await TestSupport.runGit(["checkout", "-b", branch], in: path)
            if unsignedTop, branch == "upper" {
                try await Self.commit(branch + " work", in: path)
            } else {
                try await Self.signedCommit(branch + " work", in: path)
            }
        }
        let worktree = StackedSessionIntegrationTests.worktree("lower", at: path, in: world.repository)
        #expect(try await world.service.pushStack(worktree: worktree) == ["lower"])
        #expect(await world.service.git.refExists(worktreePath: origin, ref: "refs/heads/middle") == false)

        if middleState != "local" {
            try await TestSupport.runGit(["push", "--set-upstream", "origin", "middle"], in: path)
        }
        try await TestSupport.runGit(["checkout", "lower"], in: path)
        try await Self.signedCommit("lower update", in: path)
        try await TestSupport.runGit(["checkout", "upper"], in: path)
        #expect(try await world.service.restack(worktree: worktree) == ["middle", "upper"])
        if middleState == "deleted" {
            try await TestSupport.runGit(["update-ref", "-d", "refs/heads/middle"], in: origin)
        }
        #expect(
            try await world.service.pushStack(worktree: worktree)
                == (middleState == "published" ? ["lower", "middle"] : ["lower"]),
        )
        #expect(try await Self.tip(of: "lower", in: origin) == Self.tip(of: "lower", in: path))
        if middleState == "published" {
            #expect(try await Self.tip(of: "middle", in: origin) == Self.tip(of: "middle", in: path))
        } else {
            #expect(await world.service.git.refExists(worktreePath: origin, ref: "refs/heads/middle") == false)
        }
        #expect(await world.service.git.refExists(worktreePath: origin, ref: "refs/heads/upper") == false)

        let middle = StackedSessionIntegrationTests.worktree("middle", at: path, in: world.repository)
        #expect(try await world.service.pushStack(worktree: middle) == ["lower", "middle"])
        #expect(try await Self.tip(of: "middle", in: origin) == Self.tip(of: "middle", in: path))
        #expect(await world.service.git.refExists(worktreePath: origin, ref: "refs/heads/upper") == false)
        #expect(try await Self.branch(in: path) == "upper")

        let upper = StackedSessionIntegrationTests.worktree("upper", at: path, in: world.repository)
        #expect(try await world.service.pushStack(worktree: upper) == ["lower", "middle", "upper"])
        #expect(try await Self.tip(of: "upper", in: origin) == Self.tip(of: "upper", in: path))
    }
}
