import Foundation
@testable import ReviewFeature
import SanductorData
import SanductorDomain
import Testing

extension ReviewModelTests {
    @Test
    func `selecting a file toggles all changes across hunks and leaves other files selected`() throws {
        let model = ReviewModel(
            worktreePath: "/missing", repositoryName: "repo", git: GitClient(runner: FoundationProcessRunner()),
        )
        model.scope = .lastCommit
        model.lastCommitHash = "reviewed"
        let file = try #require(DiffParser.parse("""
        diff --git a/file b/file
        --- a/file
        +++ b/file
        @@ -1,2 +1,2 @@
         context
        -old
        +new
        @@ -20 +20,2 @@
         more context
        +added
        """)
        .first)
        let deleted = DiffSelection(hunkIndex: 0, lineIndex: 1)
        let other = DiffFile(path: "other", hunks: file.hunks)
        model.toggle(file: other, selection: deleted)
        model.toggleAllLines(in: file)
        #expect(model.selections[file.path] == [
            deleted, DiffSelection(hunkIndex: 0, lineIndex: 2), DiffSelection(hunkIndex: 1, lineIndex: 1),
        ])
        model.toggle(file: file, selection: deleted)
        #expect(model.selections[file.path]?.count == 2)
        model.toggleAllLines(in: file)
        #expect(model.selections[file.path]?.count == 3)
        model.toggleAllLines(in: file)
        #expect(model.selections == [other.path: [deleted]])
        model.setCommitting(false, path: file.path)
        model.toggleAllLines(in: file)
        #expect(model.selections[file.path] == nil)
    }

    @Test
    func `discarding one unstaged line leaves its neighbour and the index alone`() async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/discard-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        let file = path + "/README.md"
        try "hello\nkeep\ndiscard\n".write(toFile: file, atomically: true, encoding: .utf8)
        let git = GitClient(runner: FoundationProcessRunner())
        let model = ReviewModel(worktreePath: path, repositoryName: "repo", git: git)
        model.scope = .uncommitted
        await model.reload()
        try model.toggle(file: #require(model.files.first), selection: DiffSelection(hunkIndex: 0, lineIndex: 2))
        await model.rejectSelected()
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "hello\nkeep\n")
        #expect(await git.trackedFile(worktreePath: path, path: "README.md", revision: "") == "hello\n")
        #expect(model.selections.isEmpty)
    }

    @Test(arguments: [true, false])
    func `committing lines only includes selected staged neighbours`(includeStaged: Bool) async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/partial-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        let file = path + "/README.md"
        let git = GitClient(runner: FoundationProcessRunner())
        let model = ReviewModel(worktreePath: path, repositoryName: "repo", git: git)
        try "hello\nfirst\n".write(toFile: file, atomically: true, encoding: .utf8)
        try await runGit(["add", "--", "README.md"], in: path)
        let working = "hello\nfirst\nsecond\nthird\n"
        try working.write(toFile: file, atomically: true, encoding: .utf8)
        model.scope = .uncommitted
        await model.reload()
        #expect(model.files.map(\.path) == ["README.md"])
        let readme = try #require(model.files.first)
        model.toggle(file: readme, selection: DiffSelection(hunkIndex: 1, lineIndex: 2))
        if includeStaged {
            model.toggle(file: readme, selection: DiffSelection(hunkIndex: 0, lineIndex: 1))
        }
        #expect(model.hasSomethingToCommit)
        await model.commitSelected()
        let expected = includeStaged ? "hello\nfirst\nsecond\n" : "hello\nsecond\n"
        #expect(await git.trackedFile(worktreePath: path, path: "README.md") == expected)
        #expect(await git.trackedFile(worktreePath: path, path: "README.md", revision: "") == "hello\nfirst\nsecond\n")
        #expect(try String(contentsOfFile: file, encoding: .utf8) == working)
    }

    @Test
    func `committing a staged addition leaves a later file deletion alone`() async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/deleted-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        let file = path + "/README.md"
        let git = GitClient(runner: FoundationProcessRunner())
        let model = ReviewModel(worktreePath: path, repositoryName: "repo", git: git)
        try "hello\nfirst\n".write(toFile: file, atomically: true, encoding: .utf8)
        try await runGit(["add", "--", "README.md"], in: path)
        try FileManager.default.removeItem(atPath: file)
        model.scope = .uncommitted
        await model.reload()
        try model.toggle(file: #require(model.files.first), selection: DiffSelection(hunkIndex: 0, lineIndex: 1))
        await model.commitSelected()
        #expect(await git.trackedFile(worktreePath: path, path: "README.md") == "hello\nfirst\n")
        #expect(FileManager.default.fileExists(atPath: file) == false)
    }

    @Test(arguments: [true, false], [true, false])
    func `line commits and amendments keep other staged and unstaged work`(staged: Bool, amend: Bool) async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/commit-lines-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        let git = GitClient(runner: FoundationProcessRunner())
        let model = ReviewModel(worktreePath: path, repositoryName: "repo", git: git)
        let name = "new file\twith spaces.txt"
        let file = path + "/" + name
        let working = "later\r\nchosen"
        try working.write(toFile: file, atomically: true, encoding: .utf8)
        try "elsewhere\n".write(toFile: path + "/README.md", atomically: true, encoding: .utf8)
        try await runGit(["add", "--", "README.md"], in: path)
        if staged {
            try await runGit(["add", "--", name], in: path)
        }
        model.scope = .uncommitted
        await model.reload()
        let added = try #require(model.files.first { $0.path == name })
        model.toggle(file: added, selection: DiffSelection(hunkIndex: 0, lineIndex: 1))
        model.commitMessage = "Just one line"
        await model.commitSelected(amending: amend)
        let message = try await git.commitMessage(worktreePath: path, commit: "HEAD")
        #expect(message == (amend ? "Initial commit" : "Just one line"))
        #expect(model.commitMessage == (amend ? "Just one line" : ""))
        #expect(await (git.commitHash(of: "HEAD^", worktreePath: path) == nil) == amend)
        #expect(await git.trackedFile(worktreePath: path, path: name) == "chosen")
        #expect(await git.trackedFile(worktreePath: path, path: name, revision: "") == (staged ? working : "chosen"))
        #expect(await git.trackedFile(worktreePath: path, path: "README.md") == "hello\n")
        #expect(await git.trackedFile(worktreePath: path, path: "README.md", revision: "") == "elsewhere\n")
        #expect(try String(contentsOfFile: file, encoding: .utf8) == working)
    }

    @Test
    func `a stale selection cannot discard a newer edit`() async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/stale-lines-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        let model = ReviewModel(
            worktreePath: path, repositoryName: "repo", git: GitClient(runner: FoundationProcessRunner()),
        )
        let file = path + "/README.md"
        try "hello\nfirst\n".write(toFile: file, atomically: true, encoding: .utf8)
        model.scope = .uncommitted
        await model.reload()
        try model.toggle(file: #require(model.files.first), selection: DiffSelection(hunkIndex: 0, lineIndex: 1))
        try "hello\nfirst\nsecond\n".write(toFile: file, atomically: true, encoding: .utf8)
        await model.rejectSelected()
        #expect(model.selections.isEmpty)
        #expect(model.files.first?.additions == 2)
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "hello\nfirst\nsecond\n")
    }

    @Test
    func `line selections survive unchanged refreshes and replace file ticks`() async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/refresh-lines-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        let git = GitClient(runner: FoundationProcessRunner())
        let model = ReviewModel(worktreePath: path, repositoryName: "repo", git: git)
        for name in ["README.md", "new.txt"] {
            try "hello\nchosen\nother\n".write(toFile: path + "/" + name, atomically: true, encoding: .utf8)
        }
        model.scope = .uncommitted
        await model.reload()
        for file in model.files {
            model.setCommitting(false, path: file.path)
            model.toggle(file: file, selection: DiffSelection(hunkIndex: 0, lineIndex: 1))
        }
        await model.reload()
        #expect(model.hasSomethingToCommit)
        #expect(model.selectedLinesLabel == "2 lines")
        #expect(model.commitTitle("Commit") == "Commit")
        #expect(model.commitTitle("Amend") == "Amend")
        await model.commitSelected()
        #expect(model.selections.isEmpty)
        #expect(await git.trackedFile(worktreePath: path, path: "README.md") == "hello\nchosen\n")
        #expect(await git.trackedFile(worktreePath: path, path: "new.txt") == "chosen\n")
        #expect(try await git.stagedDiff(worktreePath: path).isEmpty)
    }

    @Test
    func `restoring one deleted line keeps the remaining deletion unstaged`() async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/deletion-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        let git = GitClient(runner: FoundationProcessRunner())
        let file = path + "/README.md"
        try "first\nsecond\n".write(toFile: file, atomically: true, encoding: .utf8)
        try await git.commitAll(worktreePath: path, message: "Two lines")
        try FileManager.default.removeItem(atPath: file)
        let model = ReviewModel(worktreePath: path, repositoryName: "repo", git: git)
        model.scope = .uncommitted
        await model.reload()
        try model.toggle(file: #require(model.files.first), selection: DiffSelection(hunkIndex: 0, lineIndex: 1))
        await model.rejectSelected()
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "second\n")
        #expect(model.files.first?.deletions == 1)
        #expect(try await git.stagedDiff(worktreePath: path).isEmpty)
    }

    @Test(arguments: [false, true])
    func `amending lines and files preserves the index and working tree`(selectFile: Bool) async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/amend-lines-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        let git = GitClient(runner: FoundationProcessRunner())
        let file = path + "/README.md"
        try "keep\nremove\n".write(toFile: file, atomically: true, encoding: .utf8)
        try "other\n".write(toFile: path + "/other", atomically: true, encoding: .utf8)
        try await git.commitAll(worktreePath: path, message: "Both files")
        let model = ReviewModel(worktreePath: path, repositoryName: "repo", git: git)
        model.scope = .lastCommit
        await model.reload()
        if selectFile {
            try model.toggleAllLines(in: #require(model.files.first { $0.path == "other" }))
        } else {
            model.setCommitting(false, path: "other")
        }
        let readme = try #require(model.files.first { $0.path == "README.md" })
        for index in [0, 2] {
            model.toggle(file: readme, selection: DiffSelection(hunkIndex: 0, lineIndex: index))
        }
        await model.reload()
        #expect(model.isRemovingLinesOnly == selectFile)
        #expect(model.canUpdateLastCommit)
        #expect(model.selections["README.md"]?.count == 2)
        if selectFile == false {
            model.commitMessage = "Only keep"
        }
        try "staged\n".write(toFile: file, atomically: true, encoding: .utf8)
        try await runGit(["add", "--", "README.md"], in: path)
        try "working\n".write(toFile: file, atomically: true, encoding: .utf8)
        await model.amendLastCommit(removingLinesOnly: selectFile)
        #expect(model.selections.isEmpty)
        #expect(model.commitMessage == (selectFile ? "Both files" : "Only keep"))
        #expect(await git.trackedFile(worktreePath: path, path: "README.md") == "hello\nkeep\n")
        #expect(await git.trackedFile(worktreePath: path, path: "other") == nil)
        #expect(await git.trackedFile(worktreePath: path, path: "README.md", revision: "") == "staged\n")
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "working\n")
    }

    @Test(arguments: [false, true])
    func `removing a line requires an explicit action and never retargets a changed commit`(stale: Bool) async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/amend-tip-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        let git = GitClient(runner: FoundationProcessRunner())
        let file = path + "/README.md"
        try "hello\none\ntwo\n".write(toFile: file, atomically: true, encoding: .utf8)
        try await git.commitAll(worktreePath: path, message: "Add two lines")
        let model = ReviewModel(worktreePath: path, repositoryName: "repo", git: git)
        model.scope = .lastCommit
        await model.reload()
        let readme = try #require(model.files.first)
        let first = DiffSelection(hunkIndex: 0, lineIndex: 1)
        model.toggleAllLines(in: readme)
        #expect(model.canAmendLastCommit == false)
        #expect(model.canDiscardLines == false)
        model.toggle(file: readme, selection: first)
        #expect(model.selectedLinesLabel == "1 line")
        #expect(model.canAmendLastCommit == false)
        #expect(model.isRemovingLinesOnly)
        #expect(model.canDiscardLines)
        await model.amendLastCommit()
        #expect(model.selections["README.md"]?.count == 1)
        #expect(await git.trackedFile(worktreePath: path, path: "README.md") == "hello\none\ntwo\n")
        model.commitMessage = "Keep this draft"
        #expect(model.canAmendLastCommit)
        #expect(model.isRemovingLinesOnly == false)
        if stale {
            try "hello\nthree\nfour\n".write(toFile: file, atomically: true, encoding: .utf8)
            try await runGit(["commit", "-a", "--amend", "-m", "Replaced"], in: path)
        } else {
            model.commitMessage = "Add two lines"
        }
        await model.amendLastCommit(removingLinesOnly: stale == false)
        #expect(model.selections.isEmpty)
        #expect(model.commitMessage == (stale ? "Keep this draft" : "Add two lines"))
        let message = try await git.commitMessage(worktreePath: path, commit: "HEAD")
        #expect(message == (stale ? "Replaced" : "Add two lines"))
        let expected = stale ? "hello\nthree\nfour\n" : "hello\none\n"
        #expect(await git.trackedFile(worktreePath: path, path: "README.md") == expected)
        let working = stale ? expected : "hello\none\ntwo\n"
        #expect(await git.trackedFile(worktreePath: path, path: "README.md", revision: "") == working)
        #expect(try String(contentsOfFile: file, encoding: .utf8) == working)
    }

    @Test
    func `unmerged files still show working lines without allowing partial writes`() async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/conflict-lines-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        let git = GitClient(runner: FoundationProcessRunner())
        let file = path + "/README.md"
        for edit in ["ours", "theirs"] {
            try (edit + "\n").write(toFile: file, atomically: true, encoding: .utf8)
            try await git.commitAll(worktreePath: path, message: edit)
        }
        try await runGit(["read-tree", "-i", "-m", "HEAD^^", "HEAD", "HEAD^"], in: path)
        try "resolving\n".write(toFile: file, atomically: true, encoding: .utf8)
        let model = ReviewModel(worktreePath: path, repositoryName: "repo", git: git)
        model.scope = .uncommitted
        await model.reload()
        let readme = try #require(model.files.first)
        #expect(readme.hunks.first?.lines.last?.content == "resolving")
        #expect(model.canSelectLines(in: readme) == false)
    }

    @Test(arguments: [true, false])
    func `discarding a staged or committed line removes it from the working file too`(committed: Bool) async throws {
        let path = FileManager.default.currentDirectoryPath + "/.test-scratch/discard-staged-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: path) }
        try await makeRepository(at: path)
        let git = GitClient(runner: FoundationProcessRunner())
        let file = path + "/README.md"
        try "hello\nfirst\nsecond\n".write(toFile: file, atomically: true, encoding: .utf8)
        if committed {
            try await git.commitAll(worktreePath: path, message: "Add two lines")
        } else {
            try await runGit(["add", "--", "README.md"], in: path)
        }
        let model = ReviewModel(worktreePath: path, repositoryName: "repo", git: git)
        model.scope = committed ? .lastCommit : .uncommitted
        await model.reload()
        let readme = try #require(model.files.first)
        model.toggleAllLines(in: readme)
        model.toggle(file: readme, selection: DiffSelection(hunkIndex: 0, lineIndex: 2))
        #expect(model.selectionIsStaged == !committed)
        await model.rejectSelected()
        let expected = committed ? "hello\nsecond\n" : "hello\n"
        #expect(await git.trackedFile(worktreePath: path, path: "README.md") == expected)
        #expect(await git.trackedFile(worktreePath: path, path: "README.md", revision: "") == "hello\nsecond\n")
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "hello\nsecond\n")
    }
}
