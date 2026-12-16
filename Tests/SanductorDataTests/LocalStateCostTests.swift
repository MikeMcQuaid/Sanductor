import Foundation
@testable import SanductorData
import SanductorDomain
import Testing

// MARK: - LocalStateCostTests

struct LocalStateCostTests {
    @Test(arguments: [false, true])
    func `a reflog reapplication matches its ancestor only once`(repeated: Bool) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        let origin = world.root + "/origin.git"
        let runner = LocalStateRunner()
        let git = GitClient(runner: runner)
        try await TestSupport.runGit(["clone", "--bare", path, origin], in: path)
        try await TestSupport.runGit(["remote", "add", "origin", origin], in: path)
        try await TestSupport.runGit(["checkout", "-b", "feature"], in: path)
        try await TestSupport.runGit(["commit", "--allow-empty", "-m", "fix"], in: path)
        try await BranchStackIntegrationTests.commit("fix", in: path)
        let first = try #require(await git.tip(of: "feature", worktreePath: path))
        if repeated {
            try await TestSupport.runGit(["revert", "--no-edit", "feature"], in: path)
            try await TestSupport.runGit(["cherry-pick", first], in: path)
        }
        try await TestSupport.runGit(["push", "origin", "feature"], in: path)
        try await TestSupport.runGit(["revert", "--no-edit", "feature"], in: path)
        try await TestSupport.runGit(["reflog", "expire", "--expire=now", "--all"], in: path)
        try await TestSupport.runGit(["cherry-pick", first], in: path)
        try await TestSupport.runGit(["checkout", "main"], in: path)
        try await BranchStackIntegrationTests.commit("new base", in: path)
        try await TestSupport.runGit(["push", "origin", "main"], in: path)
        try await TestSupport.runGit(["remote", "set-head", "origin", "main"], in: path)
        try await TestSupport.runGit(["checkout", "-B", "feature", "main"], in: path)
        try await TestSupport.runGit(["commit", "--allow-empty", "-m", "fix"], in: path)
        try "edited".write(toFile: path + "/README.md", atomically: true, encoding: .utf8)
        try await TestSupport.runGit(["commit", "-am", "fix"], in: path)

        if repeated {
            let tip = try #require(await git.tip(of: "feature", worktreePath: origin))
            let error = await #expect(throws: SessionServiceError.self) {
                try await git.push(worktreePath: path, branch: "feature")
            }
            #expect(error?.message.contains(first) == false)
            #expect(error?.message.contains(tip) == true)
        } else {
            try await git.push(worktreePath: path, branch: "feature")
            #expect(await git.tip(of: "feature", worktreePath: origin) == git.tip(of: "feature", worktreePath: path))
        }
        let commands = await runner.commands
        #expect(commands.count { $0.contains("diff-tree") && $0.contains("--patch") } == 1)
        #expect(commands.count { $0.contains("patch-id") && $0.contains("--stable") } == 1)
        #expect(commands.contains { $0.contains("--cherry-mark") } == false)
    }

    @Test
    func `overlapping stack reads share ancestry and check a common fork once`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        for branch in ["sibling-one", "sibling-two", "feature"] {
            try await TestSupport.runGit(["checkout", "-b", branch, "main"], in: path)
            try await TestSupport.runGit(["commit", "--allow-empty", "-m", branch], in: path)
        }
        let worktree = Worktree(repositoryName: "repo", repositoryPath: path, branch: "feature", path: path)
        let runner = LocalStateRunner()
        let service = world.service(herdr: world.herdr, git: GitClient(runner: runner))
        async let sidebar = service.stack(for: worktree)
        async let review = service.stack(for: worktree)
        async let pullRequest = service.stackFacts(for: worktree)
        let results = await [sidebar, review, pullRequest.stack]
        #expect(results.allSatisfy { $0.branches == ["feature"] })
        let ancestry = await runner.commands.filter { $0.contains("--is-ancestor") }
        #expect(ancestry.isEmpty == false)
        #expect(ancestry.count == Set(ancestry).count)
        let counts = await runner.commands.filter { $0.contains("rev-list") && $0.contains("--count") }
        #expect(counts.count == Set(counts).count)
    }

    @Test
    func `linked worktrees share ref reads and retain their own dirty state`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let repository = world.repository
        let linked = world.root + "/linked"
        try await TestSupport.runGit(["worktree", "add", "-b", "topic", linked, "main"], in: repository.path)
        let runner = LocalStateRunner()
        let git = GitClient(runner: runner)
        let service = world.service(herdr: world.herdr, git: git)
        let main = Worktree(
            repositoryName: repository.name, repositoryPath: repository.path, branch: "main", path: repository.path,
        )
        let topic = Worktree(
            repositoryName: repository.name, repositoryPath: repository.path, branch: "topic", path: linked,
        )
        let gate = AsyncStream<Void>.makeStream()
        await runner.holdRefListing(until: gate.stream)
        let first = await service.refReading(at: main.repositoryPath)
        let second = await service.refReading(at: topic.repositoryPath)
        gate.continuation.finish()
        #expect(first == second)
        let refs = await first.value.get()
        #expect(await runner.refDirectories == [repository.path])

        let before = await service.stackReading(for: main)
        let sibling = await service.stackReading(for: topic)
        #expect(before.refs == refs)
        #expect(before.refs == sibling.refs)
        #expect(before.fingerprint != sibling.fingerprint)
        #expect(await runner.refDirectories == Array(repeating: repository.path, count: 3))

        try "untracked".write(toFile: linked + "/note", atomically: true, encoding: .utf8)
        #expect(await git.localState(worktreePath: linked).isDirty)
        #expect(await git.localState(worktreePath: repository.path).isDirty == false)
        #expect(await service.stackReading(for: topic).fingerprint == sibling.fingerprint)
        try await TestSupport.runGit(["update-ref", "refs/remotes/origin/topic", "main"], in: repository.path)
        #expect(await service.stackReading(for: topic).fingerprint != sibling.fingerprint)
    }

    @Test
    func `readers after a fetch see its refs while a previous listing is outstanding`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        let runner = LocalStateRunner()
        let service = world.service(herdr: world.herdr, git: GitClient(runner: runner))
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        let captured = AsyncStream<Void>.makeStream()
        await runner.holdRefListing(until: release.stream, captured: captured.continuation)
        let before = await service.refReading(at: path)
        var events = captured.stream.makeAsyncIterator()
        _ = await events.next()
        try await TestSupport.runGit(["update-ref", "refs/remotes/origin/fetched", "HEAD"], in: path)
        service.rememberFetch(repositoryPath: path)
        let after = await service.refReading(at: path)
        release.continuation.finish()
        #expect(await before.value.get().contains("refs/remotes/origin/fetched") == false)
        #expect(await after.value.get().contains("refs/remotes/origin/fetched"))
    }

    @Test
    func `sidebar branch names and counts share a ref listing and merged tips skip the stack scan`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        try await TestSupport.runGit(["branch", "topic", "main"], in: path)
        try await TestSupport.runGit(["update-ref", "refs/remotes/origin/other", "main"], in: path)
        let runner = LocalStateRunner()
        let service = world.service(herdr: world.herdr, git: GitClient(runner: runner))
        let group = await service.group(
            of: world.repository, reading: SidebarReading(panes: [], activity: [:], metadata: service.store.load()),
        )
        #expect(group.localBranches == ["main", "topic"])
        let refReads = await runner.commands.count { $0.contains("for-each-ref") }
        #expect(refReads == 1)
        let main = try #require(group.items.first?.worktree)
        #expect(await service.stack(for: main).branches.isEmpty)
        let ancestryReads = await runner.commands.count { $0.contains("merge-base") }
        #expect(ancestryReads <= 1)
    }

    @Test
    func `changed submodule commits refresh an already dirty gitlink`() async throws {
        let path = try TestSupport.temporaryDirectory("local-state-submodule")
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await TestSupport.makeRepository(at: path)
        let module = path + "/module"
        try await TestSupport.makeRepository(at: module)
        let git = GitClient(runner: FoundationProcessRunner())
        let head = try #require(await git.commitHash(of: "HEAD", worktreePath: module))
        try await TestSupport.runGit(["update-index", "--add", "--cacheinfo", "160000", head, "module"], in: path)
        try await TestSupport.runGit(["commit", "-m", "Track module"], in: path)
        try await TestSupport.runGit(["commit", "--allow-empty", "-m", "First"], in: module)
        let first = await git.localState(worktreePath: path)

        try await TestSupport.runGit(["commit", "--allow-empty", "-m", "Second"], in: module)
        let edited = await git.localState(worktreePath: path)
        #expect(first.isDirty && edited.isDirty)
        #expect(edited.revision != first.revision)
        let current = try #require(await git.commitHash(of: "HEAD", worktreePath: module))
        #expect(try await git.uncommittedDiff(worktreePath: path).contains("+Subproject commit " + current))
    }

    @Test
    func `symlink revisions track the link without following its target`() async throws {
        let root = try TestSupport.temporaryDirectory("local-state-link")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let path = root + "/repo"
        try await TestSupport.makeRepository(at: path)
        let target = root + "/outside.txt"
        try "first\n".write(toFile: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: path + "/link", withDestinationPath: target)
        let git = GitClient(runner: FoundationProcessRunner())
        let first = await git.localState(worktreePath: path)

        try "other\n".write(toFile: target, atomically: true, encoding: .utf8)
        #expect(await git.localState(worktreePath: path).revision == first.revision)
        try FileManager.default.removeItem(atPath: path + "/link")
        try FileManager.default.createSymbolicLink(atPath: path + "/link", withDestinationPath: root + "/missing")
        #expect(await git.localState(worktreePath: path).revision != first.revision)
    }

    @Test(arguments: ["tracked", "untracked", "binary"])
    func `local revisions detect edits with one status process per reading`(kind: String) async throws {
        let path = try TestSupport.temporaryDirectory("local-state-cost")
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await TestSupport.makeRepository(at: path)
        let file = kind == "untracked" ? path + "/nested/new file\nname.txt" : path + "/README.md"
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: file).deletingLastPathComponent(), withIntermediateDirectories: true,
        )
        try (kind == "binary" ? Data([0, 1, 2]) : Data("first\n".utf8)).write(to: URL(fileURLWithPath: file))
        let modified = try #require(FileManager.default.attributesOfItem(atPath: file)[.modificationDate] as? Date)
        let runner = LocalStateRunner()
        let git = GitClient(runner: runner)
        let first = await git.localState(worktreePath: path)

        try (kind == "binary" ? Data([0, 1, 3]) : Data("other\n".utf8)).write(to: URL(fileURLWithPath: file))
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file)
        let edited = await git.localState(worktreePath: path)
        #expect(first.isDirty && edited.isDirty)
        #expect(edited.revision != first.revision)
        #expect(await runner.commands.count == 2)
    }
}

// MARK: - LocalStateRunner

private actor LocalStateRunner: ProcessRunner {
    // MARK: Internal

    private(set) var commands: [[String]] = []
    private(set) var refDirectories: [String?] = []

    func holdRefListing(until gate: AsyncStream<Void>, captured: AsyncStream<Void>.Continuation? = nil) {
        refGate = gate
        capturedRefs = captured
    }

    func run(
        _ arguments: [String], workingDirectory: String?, environment: [String: String], outputLimit: Int?,
    ) async throws -> ProcessResult {
        try await run(
            arguments,
            workingDirectory: workingDirectory,
            environment: environment,
            outputLimit: outputLimit,
            standardInput: nil,
        )
    }

    func run(
        _ arguments: [String],
        workingDirectory: String?,
        environment: [String: String],
        outputLimit: Int?,
        standardInput: URL?,
    ) async throws -> ProcessResult {
        commands.append(arguments)
        let result = try await FoundationProcessRunner().run(
            arguments,
            workingDirectory: workingDirectory,
            environment: environment,
            outputLimit: outputLimit,
            standardInput: standardInput,
        )
        if arguments.contains("--format=%(refname) %(objectname)") {
            refDirectories.append(workingDirectory)
            if let gate = refGate {
                refGate = nil
                capturedRefs?.finish()
                var events = gate.makeAsyncIterator()
                _ = await events.next()
            }
        }
        if arguments.contains("merge-base") {
            try await Task.sleep(for: .milliseconds(Self.overlapMilliseconds))
        }
        return result
    }

    // MARK: Private

    private static let overlapMilliseconds = 50

    private var refGate: AsyncStream<Void>?
    private var capturedRefs: AsyncStream<Void>.Continuation?
}
