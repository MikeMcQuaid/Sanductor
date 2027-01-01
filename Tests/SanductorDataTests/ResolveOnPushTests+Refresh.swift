import Foundation
@testable import SanductorData
import SanductorDomain
import Synchronization
import Testing

extension ResolveOnPushTests {
    @Test(arguments: [false, true])
    func `an amended fix must retain its gitlink even with submodule log diffs`(retained: Bool) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        let git = world.service.git
        try await TestSupport.runGit(["config", "diff.submodule", "log"], in: path)
        let initial = try #require(await git.commitHash(of: "HEAD", worktreePath: path))
        let link = ["update-index", "--add", "--cacheinfo", "160000"]
        try await TestSupport.runGit(link + [initial, "library"], in: path)
        try await TestSupport.runGit(["commit", "-m", "Add library"], in: path)
        let base = try #require(await git.commitHash(of: "HEAD", worktreePath: path))
        try await TestSupport.runGit(link + [base, "library"], in: path)
        try "fixed\n".write(toFile: path + "/README.md", atomically: true, encoding: .utf8)
        try await TestSupport.runGit(["add", "README.md"], in: path)
        try await TestSupport.runGit(["commit", "-m", "Update library and readme"], in: path)
        let fix = try #require(await git.commitHash(of: "HEAD", worktreePath: path))
        if retained == false {
            try await TestSupport.runGit(link + [initial, "library"], in: path)
        }
        try "later\n".write(toFile: path + "/later", atomically: true, encoding: .utf8)
        try await TestSupport.runGit(["add", "later"], in: path)
        try await TestSupport.runGit(["commit", "--amend", "--no-edit"], in: path)
        let head = try #require(await git.commitHash(of: "HEAD", worktreePath: path))
        #expect(await git.containsFix(fix, since: base, in: head, worktreePath: path) == retained)
    }

    @Test(arguments: [false, true])
    func `an amended fix must survive in the intended routine even when lines shift`(retained: Bool) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        let git = world.service.git
        let original = "first()\na\nb\nc\nunsafe()\nd\ne\nf\nsecond()\na\nb\nc\nsafe()\nd\ne\nf\n"
        let fixed = original.replacing("unsafe()", with: "safe()")
        let file = path + "/README.md"
        try original.write(toFile: file, atomically: true, encoding: .utf8)
        try await TestSupport.runGit(["commit", "-am", "Add routines"], in: path)
        let base = try #require(await git.commitHash(of: "HEAD", worktreePath: path))
        try fixed.write(toFile: file, atomically: true, encoding: .utf8)
        try await TestSupport.runGit(["commit", "-am", "Fix first routine"], in: path)
        let fix = try #require(await git.commitHash(of: "HEAD", worktreePath: path))
        try ("intro\n" + (retained ? fixed : original)).write(toFile: file, atomically: true, encoding: .utf8)
        try await TestSupport.runGit(["commit", "-a", "--amend", "--no-edit"], in: path)
        let head = try #require(await git.commitHash(of: "HEAD", worktreePath: path))
        #expect(await git.containsFix(fix, since: base, in: head, worktreePath: path) == retained)
    }

    @Test(arguments: [false, true])
    func `an amended mode change only counts when the executable bit survives`(retained: Bool) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        let git = world.service.git
        let base = try #require(await git.commitHash(of: "HEAD", worktreePath: path))
        try await TestSupport.runGit(["update-index", "--chmod=+x", "README.md"], in: path)
        try await TestSupport.runGit(["commit", "-m", "Make executable"], in: path)
        let fix = try #require(await git.commitHash(of: "HEAD", worktreePath: path))
        if retained == false {
            try await TestSupport.runGit(["update-index", "--chmod=-x", "README.md"], in: path)
        }
        try "later\n".write(toFile: path + "/later", atomically: true, encoding: .utf8)
        try await TestSupport.runGit(["add", "later"], in: path)
        try await TestSupport.runGit(["commit", "--amend", "--no-edit"], in: path)
        let head = try #require(await git.commitHash(of: "HEAD", worktreePath: path))
        #expect(await git.containsFix(fix, since: base, in: head, worktreePath: path) == retained)
    }

    @Test(arguments: [false, true])
    func `an amended push resolves manual marks and only complete Autofix changes`(retained: Bool) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        let git = world.service.git
        let marked = try #require(await git.commitHash(of: "HEAD", worktreePath: path))
        let file = path + "/README.md"
        try "fixed\n".write(toFile: file, atomically: true, encoding: .utf8)
        try "also fixed\n".write(toFile: path + "/other", atomically: true, encoding: .utf8)
        try await TestSupport.runGit(["add", "README.md", "other"], in: path)
        try await TestSupport.runGit(["commit", "-m", "Fix both findings"], in: path)
        let fix = try #require(await git.commitHash(of: "HEAD", worktreePath: path))
        if retained == false {
            try "hello\n".write(toFile: file, atomically: true, encoding: .utf8)
        }
        try "later\n".write(toFile: path + "/later", atomically: true, encoding: .utf8)
        try await TestSupport.runGit(["add", "README.md", "later"], in: path)
        try await TestSupport.runGit(["commit", "--amend", "--no-edit"], in: path)
        let head = try #require(await git.commitHash(of: "HEAD", worktreePath: path))
        let runner = ResolutionRefreshRunner(fails: false, head: head)
        let service = world.service(herdr: world.herdr, github: GitHubClient(runner: runner) { true })
        let summary = reopeningSummary(number: 7, state: "OPEN")
        try service.pullRequests.updateAutomation(repositoryPath: path, summary: summary) { state in
            state.resolutions["first"] = .init(head: marked, commentID: "comment")
            state.resolutions["second"] = .init(head: marked, commentID: "comment", fixCommit: fix)
        }
        let tree = StackedSessionIntegrationTests.worktree("feature", at: path, in: world.repository)
        service.pullRequests.recordPush(in: tree, tips: ["feature": head])
        try await service.resolveMarkedReviews(
            repositoryPath: path,
            branches: ["feature"],
            number: nil,
            confirmingPush: true,
        ) {
            // No UI is attached.
        }
        #expect(runner.resolved.withLock { $0.sorted() } == (retained ? ["id=first", "id=second"] : ["id=first"]))
    }

    @Test
    func `an empty reopened summary cannot be remembered as a fresh head`() async throws {
        let root = try TestSupport.temporaryDirectory("empty-reopened-head")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let store = MetadataStore(file: root + "/state.json")
        let requests = PullRequestStore(
            github: GitHubClient(runner: ResolutionRefreshRunner(fails: false, empty: true)) { true }, store: store,
        )
        requests.rememberSummary(repositoryPath: "/repo", summary: reopeningSummary(number: 7, state: "CLOSED"))
        requests.rememberListing(
            repositoryPath: "/repo", scope: .branch("feature"), summaries: [reopeningSummary(number: 7, state: "OPEN")],
        )
        requests.recordPush(
            in: Worktree(repositoryName: "repo", repositoryPath: "/repo", branch: "feature", path: "/tree"),
            tips: ["feature": "new"],
        )
        #expect(try await requests.summary(repositoryPath: "/repo", number: 7) == nil)
        let cached = try #require(store.load().enrichedSummaryCache[
            PullRequestStore.summaryKey(repositoryPath: "/repo", number: 7),
        ])
        #expect(cached.requiresHeadRefresh)
        #expect(try JSONDecoder().decode(CachedSummary.self, from: JSONEncoder().encode(cached)).requiresHeadRefresh)
    }

    @Test(arguments: [false, true], ["listed", "listed-offline", "unlisted", "offline", "empty", "closed"])
    func `reopened marks refresh the head once before accepting threads`(bulk: Bool, state: String) async throws {
        let root = try TestSupport.temporaryDirectory("reopened-marks")
        defer { try? FileManager.default.removeItem(atPath: root) }
        let store = MetadataStore(file: root + "/state.json")
        let fails = ["listed-offline", "offline", "empty", "closed"].contains(state)
        let runner = ResolutionRefreshRunner(
            fails: state.contains("offline"), empty: state == "empty", state: state == "closed" ? "CLOSED" : "OPEN",
        )
        let requests = PullRequestStore(github: GitHubClient(runner: runner) { true }, store: store)
        requests.rememberSummary(repositoryPath: "/repo", summary: reopeningSummary(number: 7, state: "CLOSED"))
        let listed = reopeningSummary(number: 7, state: "OPEN")
        if state.hasPrefix("listed") {
            requests.rememberListing(repositoryPath: "/repo", scope: .branch("feature"), summaries: [listed])
        } else {
            store.update { metadata in
                metadata.fetchedAt[PullRequestStore.summaryKey(repositoryPath: "/repo", number: 7)] = Date()
            }
        }
        let threads = ["first", "second"].map { id in
            ReviewThread(id: id, path: "file", line: 1, isResolved: false, comments: [
                ReviewThreadComment(author: "reviewer", body: "Fix this", id: "comment"),
            ])
        }
        let local = LocalReview(reviewer: .codexCLI, snapshot: "s", revision: "r", threads: [
            ReviewThread(id: "local", path: "file", line: 1, isResolved: false, comments: [], resolveID: ""),
        ])
        store.update { $0.localReviews["/worktree"] = local }
        if bulk {
            let errors = await requests.resolveReviews(
                threads + local.threads,
                repositoryPath: "/repo",
                number: 7,
                summary: listed,
                local: ("/worktree", local),
            )
            #expect(errors.isEmpty == (fails == false))
            #expect(errors.count <= 1)
        } else {
            do {
                try await requests.markResolveOnPush(repositoryPath: "/repo", summary: listed, thread: threads[0])
                #expect(fails == false)
            } catch {
                #expect(fails)
            }
        }
        #expect(runner.calls.withLock { $0 } == 1)
        let marks = store.load().pullRequestAutomation[PullRequestAutomation.key(for: listed.url)]?.resolutions ?? [:]
        #expect(marks.count == (fails ? 0 : (bulk ? 2 : 1)))
        #expect(marks.values.allSatisfy { $0.head == "fresh-head" })
        #expect(store.load().localReviews["/worktree"]?.remaining == (bulk ? 0 : 1))
    }

    @Test(arguments: ["external", "in-app", "write failure"])
    func `a background push checks two marks once beside a thousand resolved threads`(push: String) async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let runner = ResolutionRefreshRunner(fails: false)
        let service = world.service(
            herdr: world.herdr, git: GitClient(runner: runner), github: GitHubClient(runner: runner) { true },
        )
        let path = world.repository.path
        let summary = reopeningSummary(number: 7, state: "OPEN")
        let key = AppMetadata.threadsKey(repositoryPath: path, number: summary.number)
        let history = (0 ..< 1_000).map { index in
            var thread = AutofixFixture.thread(String(index))
            thread.isResolved = true
            return thread
        }
        let marked = ["first", "second"].map { AutofixFixture.thread($0) }
        service.pullRequests.rememberSummary(repositoryPath: path, summary: summary)
        service.store.update { metadata in
            metadata.fetchedAt[PullRequestStore.summaryKey(repositoryPath: path, number: summary.number)] = Date()
            metadata.threadsCache[key] = CachedThreads(threads: history + marked)
        }
        for thread in marked {
            try await service.pullRequests.markResolveOnPush(repositoryPath: path, summary: summary, thread: thread)
        }
        if push != "external" {
            let tree = StackedSessionIntegrationTests.worktree("feature", at: path, in: world.repository)
            if push == "write failure" {
                try FileManager.default.removeItem(atPath: service.store.file)
                try FileManager.default.createDirectory(atPath: service.store.file, withIntermediateDirectories: false)
                let failures = Mutex([String]())
                let store = MetadataStore(file: service.store.file) { text in failures.withLock { $0.append(text) } }
                let requests = PullRequestStore(github: service.github, store: store)
                requests.recordPush(in: tree, tips: ["feature": "fresh-head"])
                #expect(failures.withLock { $0.count == 1 && $0[0].contains("Git push succeeded") })
                try FileManager.default.removeItem(atPath: service.store.file)
            } else {
                service.pullRequests.recordPush(in: tree, tips: ["feature": "fresh-head"])
            }
            #expect(service.pullRequests.pushedTip(for: tree) == "fresh-head")
            let repaints = Mutex(0)
            try await service.resolveMarkedReviews(
                repositoryPath: path, branches: ["feature"], number: nil, confirmingPush: true,
            ) { repaints.withLock { $0 += 1 } }
            #expect(repaints.withLock { $0 } == 1)
        } else {
            await service.autofixCoordinator.refresh(store: service.store, driver: service.automationDriver(groups: []))
        }
        #expect(runner.threadReads.withLock { $0 } == [["ids[]=first", "ids[]=second"]])
        #expect(runner.resolved.withLock { $0.sorted() } == ["id=first", "id=second"])
        #expect(service.store.load().threadsCache[key]?.threads.allSatisfy(\.isResolved) == true)
    }

    @Test
    func `refresh notifies both panes when a claimed mark is cancelled and recreated`() async throws {
        let world = try await World.make()
        defer { world.tearDown() }
        let path = world.repository.path
        let summary = reopeningSummary(number: 7, state: "OPEN")
        let thread = AutofixFixture.thread("first")
        let requests = PullRequestStore(
            github: GitHubClient(runner: RecordingRunner()) { true }, store: world.service.store,
        )
        requests.rememberSummary(repositoryPath: path, summary: summary)
        try await requests.markResolveOnPush(repositoryPath: path, summary: summary, thread: thread)
        let key = PullRequestAutomation.key(for: summary.url)
        let initial = try #require(world.service.store.load().pullRequestAutomation[key]?.resolutions)
        let runner = ResolutionRefreshRunner(fails: false) {
            #expect(world.service.store.load().pullRequestAutomation[key]?.resolutions[thread.id]?.requested == true)
            try await requests.toggleResolveOnPush(repositoryPath: path, summary: summary, thread: thread)
            try await requests.toggleResolveOnPush(repositoryPath: path, summary: summary, thread: thread)
        }
        let service = world.service(herdr: world.herdr, github: GitHubClient(runner: runner) { true })
        let repaints = Mutex(0)
        try await service.resolveMarkedReviews(repositoryPath: path, branches: [], number: 7, confirmingPush: false) {
            repaints.withLock { $0 += 1 }
        }
        #expect(service.store.load().pullRequestAutomation[key]?.resolutions == initial)
        let cached = requests.applyingCachedResolutions(to: [thread], repositoryPath: path, number: 7)
        #expect(cached.first?.isResolved == true)
        #expect(repaints.withLock { $0 } == 1)
    }

    private func reopeningSummary(number: Int, state: String) -> PullRequestSummary {
        PullRequestSummary(
            number: number,
            title: "Work",
            url: "https://github.com/o/r/pull/7",
            headBranch: "feature",
            mergeable: "",
            reviewDecision: "",
            checks: "",
            state: state,
            headCommit: "listed-head",
            checkDetails: [],
        )
    }
}

// MARK: - ResolutionRefreshRunner

private final class ResolutionRefreshRunner: ProcessRunner, Sendable {
    // MARK: Lifecycle

    init(
        fails: Bool,
        empty: Bool = false,
        state: String = "OPEN",
        head: String = "fresh-head",
        onResolve: (@Sendable () async throws -> Void)? = nil,
    ) {
        self.head = head
        self.onResolve = onResolve
        self.fails = fails
        self.empty = empty
        self.state = state
    }

    deinit {
        // No resources to release.
    }

    // MARK: Internal

    let threadReads: Mutex = .init([[String]]())
    let resolved: Mutex = .init([String]())
    let calls: Mutex = .init(0)
    let fails: Bool
    let empty: Bool
    let state: String
    let head: String
    let onResolve: (@Sendable () async throws -> Void)?

    func run(
        _ arguments: [String], workingDirectory _: String?, environment _: [String: String], outputLimit _: Int?,
    ) async throws -> ProcessResult {
        if arguments.contains("feature@{upstream}") {
            Issue.record("An in-app push already recorded the published head")
        }
        if arguments.contains(where: { $0.contains("nodes(ids:") }) {
            threadReads.withLock { $0.append(arguments.filter { $0.hasPrefix("ids[]=") }) }
            let response = """
            {"data":{"nodes":[
              {"id":"first","isResolved":false,"comments":{"nodes":[{"id":"comment"}]},
               "pullRequest":{"url":"https://github.com/o/r/pull/7"}},
              {"id":"second","isResolved":false,"comments":{"nodes":[{"id":"comment"}]},
               "pullRequest":{"url":"https://github.com/o/r/pull/7"}}]}}
            """
            return ProcessResult(status: 0, standardOutput: response, standardError: "")
        }
        if let id = arguments.first(where: { $0.hasPrefix("id=") }) {
            try await onResolve?()
            resolved.withLock { $0.append(id) }
            return ProcessResult(status: 0, standardOutput: "{}", standardError: "")
        }
        guard arguments.contains("view") else {
            return ProcessResult(status: 0, standardOutput: "git@github.com:o/r.git\n", standardError: "")
        }

        calls.withLock { $0 += 1 }
        return ProcessResult(
            status: fails ? 1 : 0,
            standardOutput: empty ? "null" : #"""
            {"number":7,"title":"Work","url":"https://github.com/o/r/pull/7","headRefName":"feature",
             "headRefOid":"\#(head)","state":"\#(state)","statusCheckRollup":[]}
            """#,
            standardError: fails ? "Offline" : "",
        )
    }
}
