import Foundation
@testable import ReviewFeature
import SanductorData
import SanductorDomain
import Testing

extension ReviewModelTests {
    @Test
    func `discard and commit can select lines before the first commit`() async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/initial-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        try await runGit(["update-ref", "-d", "refs/heads/main", "HEAD"], in: path)
        try await runGit(["read-tree", "--empty"], in: path)
        let git = GitClient(runner: FoundationProcessRunner())
        let model = ReviewModel(worktreePath: path, repositoryName: "repo", git: git)
        let file = path + "/README.md"
        try "keep\ndiscard\nlater\n".write(toFile: file, atomically: true, encoding: .utf8)
        model.scope = .uncommitted
        await model.reload()
        try model.toggle(file: #require(model.files.first), selection: DiffSelection(hunkIndex: 0, lineIndex: 1))
        await model.rejectSelected()
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "keep\nlater\n")
        #expect(try await git.stagedDiff(worktreePath: path).isEmpty)
        try model.toggle(file: #require(model.files.first), selection: DiffSelection(hunkIndex: 0, lineIndex: 0))
        await model.commitSelected()
        #expect(await git.trackedFile(worktreePath: path, path: "README.md") == "keep\n")
        #expect(await git.commitHash(of: "HEAD^", worktreePath: path) == nil)
        #expect(try await git.stagedDiff(worktreePath: path).isEmpty)
    }

    @Test(arguments: [true, false])
    func `a cancelling file still updates the index when another file contributes lines`(amend: Bool) async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/cancel-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        let git = GitClient(runner: FoundationProcessRunner())
        let model = ReviewModel(worktreePath: path, repositoryName: "repo", git: git)
        let file = path + "/README.md"
        try "hello\nextra\n".write(toFile: file, atomically: true, encoding: .utf8)
        try await runGit(["add", "--", "README.md"], in: path)
        try "hello\n".write(toFile: file, atomically: true, encoding: .utf8)
        try "chosen\n".write(toFile: path + "/other", atomically: true, encoding: .utf8)
        model.scope = .uncommitted
        await model.reload()
        try model.toggleAllLines(in: #require(model.files.first { $0.path == "README.md" }))
        await model.commitSelected(amending: amend)
        #expect(model.status == "The selected changes cancel each other out.")
        #expect(await git.trackedFile(worktreePath: path, path: "README.md", revision: "") == "hello\nextra\n")
        try model.toggleAllLines(in: #require(model.files.first { $0.path == "other" }))
        await model.commitSelected(amending: amend)
        #expect(await git.trackedFile(worktreePath: path, path: "other") == "chosen\n")
        #expect(await git.trackedFile(worktreePath: path, path: "README.md") == "hello\n")
        #expect(try await git.stagedDiff(worktreePath: path).isEmpty)
    }

    @Test
    func `showing whitespace cannot retarget a last commit selection`() async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/whitespace-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        let git = GitClient(runner: FoundationProcessRunner())
        let model = ReviewModel(worktreePath: path, repositoryName: "repo", git: git)
        try "hello  \nadded\n".write(toFile: path + "/README.md", atomically: true, encoding: .utf8)
        try await git.commitAll(worktreePath: path, message: "Whitespace and a line")
        model.scope = .lastCommit
        model.hidesWhitespace = true
        await model.reload()
        let filtered = try #require(model.files.first)
        #expect(filtered.deletions == 0)
        model.hidesWhitespace = false
        model.toggleAllLines(in: filtered)
        await model.reload()
        #expect(model.files.first?.deletions == 1)
        #expect(model.selections.isEmpty)
    }

    @Test
    func `zero configured context still allows committing an insertion`() async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/context-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        let git = GitClient(runner: FoundationProcessRunner())
        let file = path + "/README.md"
        try "A\nB\nC\nD\n".write(toFile: file, atomically: true, encoding: .utf8)
        try await git.commitAll(worktreePath: path, message: "Four lines")
        try await runGit(["config", "diff.context", "0"], in: path)
        let inserted = "A\nB\nX\nC\nD\n"
        try inserted.write(toFile: file, atomically: true, encoding: .utf8)
        try await runGit(["add", "--", "README.md"], in: path)
        let model = ReviewModel(worktreePath: path, repositoryName: "repo", git: git)
        model.scope = .uncommitted
        await model.reload()
        try model.toggleAllLines(in: #require(model.files.first))
        await model.commitSelected()
        #expect(await git.trackedFile(worktreePath: path, path: "README.md") == inserted)
    }

    @Test
    func `a partial selection cannot append to an unterminated line`() async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/newline-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        let git = GitClient(runner: FoundationProcessRunner())
        let file = path + "/README.md"
        try "A".write(toFile: file, atomically: true, encoding: .utf8)
        try await git.commitAll(worktreePath: path, message: "No newline")
        try "A\nB\n".write(toFile: file, atomically: true, encoding: .utf8)
        let model = ReviewModel(worktreePath: path, repositoryName: "repo", git: git)
        model.scope = .uncommitted
        await model.reload()
        let readme = try #require(model.files.first)
        model.toggle(file: readme, selection: DiffSelection(hunkIndex: 0, lineIndex: 2))
        await model.commitSelected()
        #expect(model.status?.contains("newline") == true)
        #expect(await git.trackedFile(worktreePath: path, path: "README.md") == "A")
        #expect(try await git.stagedDiff(worktreePath: path).isEmpty)
        model.toggleAllLines(in: readme)
        await model.commitSelected()
        #expect(await git.trackedFile(worktreePath: path, path: "README.md") == "A\nB\n")
    }

    @Test(arguments: ["--literal-pathspecs", "apply"], [true, false])
    func `discard refuses moved edits and missing files after validation`(trigger: String, removed: Bool) async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/moved-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        let file = path + "/README.md"
        let block = "a\nb\nc\nd\ne\nf\n"
        let changed = "a\nb\nc\nnew\nd\ne\nf\n"
        try ("first\n" + block + "second\n" + block).write(toFile: file, atomically: true, encoding: .utf8)
        try await runGit(["commit", "-am", "Repeated context"], in: path)
        try ("first\n" + changed + "second\n" + block).write(toFile: file, atomically: true, encoding: .utf8)
        let moved = "first\n" + block + "second\n" + changed
        let git = GitClient(runner: LineWriteRunner(commands: [trigger]) {
            if removed {
                try FileManager.default.removeItem(atPath: file)
            } else {
                try moved.write(toFile: file, atomically: true, encoding: .utf8)
            }
        })
        let model = ReviewModel(worktreePath: path, repositoryName: "repo", git: git)
        model.scope = .uncommitted
        await model.reload()
        try model.toggleAllLines(in: #require(model.files.first))
        await model.rejectSelected()
        if removed {
            #expect(FileManager.default.fileExists(atPath: file) == false)
        } else {
            #expect(try String(contentsOfFile: file, encoding: .utf8) == moved)
        }
        #expect(try await git.stagedDiff(worktreePath: path).isEmpty)
    }

    @Test(arguments: [true, false])
    func `a concurrent commit cannot be overwritten by a selected write`(amend: Bool) async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/concurrent-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        try "hello\nselected\n".write(toFile: path + "/README.md", atomically: true, encoding: .utf8)
        let git = GitClient(runner: LineWriteRunner(commands: ["commit", "update-ref"]) {
            try "agent\n".write(toFile: path + "/other", atomically: true, encoding: .utf8)
            try await GitClient(runner: FoundationProcessRunner()).commit(
                worktreePath: path, paths: ["other"], message: "Concurrent",
            )
        })
        let model = ReviewModel(worktreePath: path, repositoryName: "repo", git: git)
        model.scope = .uncommitted
        await model.reload()
        try model.toggleAllLines(in: #require(model.files.first))
        await model.commitSelected(amending: amend)
        #expect(try await git.commitMessage(worktreePath: path, commit: "HEAD") == "Concurrent")
        #expect(await git.trackedFile(worktreePath: path, path: "other") == "agent\n")
        #expect(await git.trackedFile(worktreePath: path, path: "README.md") == "hello\n")
    }
}

// MARK: - LineWriteRunner

private actor LineWriteRunner: ProcessRunner {
    // MARK: Lifecycle

    init(commands: Set<String>, change: @escaping @Sendable () async throws -> Void) {
        self.commands = commands
        self.change = change
    }

    // MARK: Internal

    func run(
        _ arguments: [String], workingDirectory: String?, environment: [String: String], outputLimit: Int?,
    ) async throws -> ProcessResult {
        if arguments.contains("--cached") == false, commands.isDisjoint(with: arguments) == false {
            commands = []
            try await change()
        }
        return try await FoundationProcessRunner().run(
            arguments, workingDirectory: workingDirectory, environment: environment, outputLimit: outputLimit,
        )
    }

    // MARK: Private

    private var commands: Set<String>
    private let change: @Sendable () async throws -> Void
}
