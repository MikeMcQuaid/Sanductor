@testable import DashboardFeature
import Foundation
import SanductorData
import SanductorDomain
import TerminalUI
import Testing

extension SessionNavigationTests {
    @Test
    func `a failed fetch still tries each other selected repository once`() async throws {
        let runner = BatchRunner()
        let fixture = Fixture(runner: runner)
        defer { fixture.close() }
        let first = try #require(fixture.model.groups.first?.items.first)
        let linked = Fixture.item("linked", repository: fixture.repository)
        let other = Fixture.item("other", repository: Repository(name: "other", path: fixture.root + "/other"))
        let items = [first, linked, other]
        fixture.model.groups[0].items = items
        await fixture.model.performBatch(.fetch, items: items)
        #expect(await runner.commands.map(\.path) == [first.worktree.repositoryPath, other.worktree.repositoryPath])
        #expect(fixture.model.batchAction == nil)
        #expect(fixture.model.batchProgress == nil)
    }

    @Test
    func `batch cleanup continues past dirty and unmerged work without forcing`() async {
        let runner = BatchRunner()
        let fixture = Fixture(runner: runner)
        defer { fixture.close() }
        let dirty = Fixture.item("dirty", repository: fixture.repository)
        let unmerged = Fixture.item("unmerged", repository: fixture.repository)
        fixture.model.groups = [
            RepositoryGroup(repository: fixture.repository, items: [dirty, unmerged], defaultBranch: "main"),
        ]
        await fixture.model.performBatch(.cleanUp, items: [dirty, unmerged])
        let commands = await runner.commands
        #expect(commands.filter { $0.arguments.contains("status") }.map(\.path) == [dirty.id, unmerged.id, unmerged.id])
        #expect(commands.filter { $0.arguments.contains("fetch") }.map(\.path) == [fixture.repository.path])
        #expect(commands.filter { $0.arguments.contains("merge-base") }.map(\.path) == [unmerged.id, unmerged.id])
        #expect(commands.contains { $0.arguments.contains("remove") || $0.arguments.contains("--force") } == false)
        #expect(fixture.model.groups[0].items == [dirty, unmerged])
        #expect(fixture.model.batchAction == nil)
    }

    @Test
    func `batch delete forces every selected worktree without locking the sidebar`() async throws {
        let runner = BatchRunner()
        let fixture = Fixture(runner: runner)
        defer { fixture.close() }
        let main = try #require(fixture.model.groups.first?.items.first)
        let dirty = Fixture.item("dirty", repository: fixture.repository, ahead: nil, isDirty: true)
        let unmerged = Fixture.item("unmerged", repository: fixture.repository)
        let items = [main, dirty, unmerged]
        try fixture.listRepository(items)
        let model = fixture.model
        model.select(dirty)
        model.selectSidebar(unmerged, extending: true)
        await runner.observeBranchDeletion { @MainActor in
            #expect(model.deletingPaths.contains(unmerged.id))
            #expect(model.selectedWorktreePaths == nil)
            #expect(model.selection?.id != dirty.id)
            #expect(model.batchAction == nil)
            model.selectSidebar(main, extending: false)
        }
        await model.performBatch(.delete, items: items)
        let deleted = await runner.commands.filter { $0.arguments.contains("-D") }.compactMap(\.arguments.last)
        #expect(deleted == ["dirty", "unmerged"])
        #expect(model.deletingPaths.isEmpty)
        #expect(model.selection?.id == main.id)
    }

    @Test
    func `batch delete stops every agent before removing any worktree`() async throws {
        let runner = BatchRunner()
        let fixture = Fixture(runner: runner)
        defer { fixture.close() }
        let main = try #require(fixture.model.groups.first?.items.first)
        let targets = ["first", "second"].map { Fixture.item($0, repository: fixture.repository, ahead: 0) }
        try fixture.listRepository([main] + targets)
        for branch in ["first", "second"] {
            let label = SessionName.make(repository: "repo", branch: branch, agent: .claudeCode)
            await runner.hold("w-" + branch, label: label)
        }
        await fixture.model.performBatch(.delete, items: targets)
        let commands = await runner.commands.map(\.arguments)
        let closed = commands.indices.filter { commands[$0].starts(with: ["herdr", "workspace", "close"]) }
        let removed = try #require(commands.firstIndex { $0.contains("prune") })
        #expect(closed.count == 2)
        #expect(closed.allSatisfy { $0 < removed })
        #expect(commands.filter { $0.contains("-D") }.compactMap(\.last) == ["first", "second"])
    }

    @Test(arguments: [false, true])
    func `a held path is left to the deletion or cleanup holding it`(mainCheckout: Bool) async throws {
        let runner = BatchRunner()
        let fixture = Fixture(runner: runner)
        defer { fixture.close() }
        let held = try mainCheckout
            ? #require(fixture.model.groups.first?.items.first)
            : Fixture.item("held", repository: fixture.repository)
        fixture.model.groups = [RepositoryGroup(repository: fixture.repository, items: [held], defaultBranch: "main")]
        fixture.model.deletingPaths.insert(held.id)
        #expect(await fixture.model.cleanUp(item: held) == .unverified)
        if mainCheckout {
            let lastID = ErrorLog.shared.entries.last?.id ?? 0
            await fixture.model.deleteRepository(fixture.repository)
            #expect(ErrorLog.shared.entries.contains { entry in
                entry.id > lastID && entry.isError && entry.repository == fixture.repository.name
                    && entry.message.contains("cleanup is in progress")
            })
        } else {
            await fixture.model.delete(item: held)
        }
        #expect(fixture.model.deletingPaths == [held.id])
        #expect(await runner.commands.isEmpty)
    }

    @Test
    func `a batch deletion dialog reads its rows from the latest sidebar`() {
        let fixture = Fixture()
        defer { fixture.close() }
        let confirmed = Fixture.item("edited", repository: fixture.repository, ahead: 0)
        let edited = Fixture.item("edited", repository: fixture.repository, ahead: 0, isDirty: true)
        let gone = Fixture.item("gone", repository: fixture.repository, ahead: 0)
        fixture.model.groups = [RepositoryGroup(repository: fixture.repository, items: [edited], defaultBranch: "main")]
        #expect(fixture.model.currentRows([confirmed, gone]) == [edited, gone])
    }

    @Test
    func `a batch deletion warning names the branch behind each loss`() {
        let fixture = Fixture()
        defer { fixture.close() }
        let clean = Fixture.item("clean", repository: fixture.repository, ahead: 0)
        let dirty = Fixture.item("dirty", repository: fixture.repository, ahead: 0, isDirty: true)
        let ahead = Fixture.item("ahead", repository: fixture.repository, ahead: 2)
        let unknown = Fixture.item("unknown", repository: fixture.repository)
        #expect(fixture.model.deletionWarning(for: [clean, dirty, ahead]) == "This permanently discards "
            + "uncommitted changes in dirty and commits not on the default branch in ahead. "
            + "Conversations stay readable on the repository page.")
        #expect(fixture.model.deletionWarning(for: [clean, clean]) == "The worktrees and their branches are removed. "
            + "Conversations stay readable on the repository page.")
        #expect(fixture.model.deletionWarning(for: [dirty]) == "This permanently discards its uncommitted changes. "
            + "Conversations stay readable on the repository page.")
        #expect(fixture.model.deletionWarning(for: [clean, unknown]) == "The worktrees and their branches are removed. "
            + "Commits outside the default branch could not be checked in unknown. "
            + "Conversations stay readable on the repository page.")
        #expect(fixture.model.deletionWarning(for: [unknown]) == "The worktree and its branch are removed. "
            + "Whether it has commits outside the default branch could not be checked. "
            + "Conversations stay readable on the repository page.")
        #expect(fixture.model.deletionWarning(for: [unknown], refusal: .unmerged) == "This permanently discards "
            + "commits not on the default branch. Conversations stay readable on the repository page.")
    }
}

// MARK: - SessionNavigationTests.Fixture

extension SessionNavigationTests.Fixture {
    static func item(_ branch: String, repository: Repository, ahead: Int?, isDirty: Bool = false) -> WorktreeItem {
        WorktreeItem(
            worktree: item(branch, repository: repository).worktree,
            session: nil,
            isDirty: isDirty,
            aheadOfUpstream: nil,
            aheadOfDefault: ahead,
        )
    }

    /// Shows the items as the sidebar and puts the repository on disk:
    /// the refresh after each deletion lists it from there, so later
    /// targets have to survive the earlier ones'.
    func listRepository(_ items: [WorktreeItem]) throws {
        model.groups = [RepositoryGroup(repository: repository, items: items, defaultBranch: "main")]
        try FileManager.default.createDirectory(atPath: repository.path + "/.git", withIntermediateDirectories: true)
    }
}

// MARK: - BatchRunner

private actor BatchRunner: ProcessRunner {
    // MARK: Internal

    var commands: [(arguments: [String], path: String?)] = []
    var deleted: Set<String> = []
    var branchDeletionObserver: (@Sendable @MainActor () -> Void)?
    var workspaces: [String: String] = [:]

    func observeBranchDeletion(_ observer: @escaping @Sendable @MainActor () -> Void) {
        branchDeletionObserver = observer
    }

    /// Lists a live herdr workspace under a label until it is closed.
    func hold(_ workspace: String, label: String) {
        workspaces[workspace] = label
    }

    func run(
        _ arguments: [String],
        workingDirectory: String?,
        environment _: [String: String],
        outputLimit _: Int?,
    ) async -> ProcessResult {
        commands.append((arguments, workingDirectory))
        if let answer = herdr(arguments) {
            return answer
        }
        if arguments.contains("status") {
            return Self.success(workingDirectory?.hasSuffix("/dirty") == true ? "? file\u{0}" : "")
        }
        if arguments.contains("-D"), let branch = arguments.last {
            deleted.insert(branch)
            if let branchDeletionObserver {
                await branchDeletionObserver()
            }
            return Self.success()
        }
        if arguments.contains("prune") || arguments.contains("fetch") {
            return Self.success()
        }
        if arguments.contains("--porcelain"), arguments.contains("list"), let repository = workingDirectory {
            let worktrees = ["dirty", "unmerged", "first", "second"].filter { deleted.contains($0) == false }
            let listing = (["main"] + worktrees)
                .map { branch in
                    let path = branch == "main" ? repository : repository + "/" + branch
                    return "worktree " + path + "\nHEAD tip\nbranch refs/heads/" + branch + "\n"
                }
            return Self.success(listing.joined(separator: "\n"))
        }
        if arguments.contains("rev-parse") {
            return Self.success("tip\n")
        }
        return ProcessResult(status: 1, standardOutput: "", standardError: "Unavailable")
    }

    // MARK: Private

    private static func success(_ output: String = "") -> ProcessResult {
        ProcessResult(status: 0, standardOutput: output, standardError: "")
    }

    private func herdr(_ arguments: [String]) -> ProcessResult? {
        if arguments == ["herdr", "api", "snapshot"] {
            let ids = workspaces.keys.sorted()
            let listed = ids.map { #"{"workspace_id":""# + $0 + #"","label":""# + (workspaces[$0] ?? "") + #""}"# }
            let panes = ids.map { #"{"workspace_id":""# + $0 + #"","pane_id":""# + $0 + #":p1"}"# }
            return Self.success(#"{"result":{"snapshot":{"workspaces":["# + listed.joined(separator: ",")
                + #"],"panes":["# + panes.joined(separator: ",") + "]}}}")
        }
        if arguments.starts(with: ["herdr", "workspace", "close"]), let workspace = arguments.last {
            workspaces[workspace] = nil
            return Self.success()
        }
        return nil
    }
}
