import Foundation
import SanductorDomain

public extension GitClient {
    /// Where the selected lines should change. Git checks the complete
    /// patch before writing any of its files.
    enum LineAction {
        /// Reverse only in the working tree.
        case discard([DiffFile])
        /// Reverse in both the index and the working tree.
        case reject
        /// A nil message amends the tip without changing its message.
        case commit(message: String?, indexPatch: String)
    }

    /// A single patch covers all the selected files.
    func apply(patch: String, action: LineAction, worktreePath: String) async throws {
        let scratch = FileManager.default
            .temporaryDirectory
            .appendingPathComponent("sanductor-lines-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let url = scratch.appendingPathComponent("selection.patch")
        try patch.write(to: url, atomically: true, encoding: .utf8)
        let apply = ["apply", "--whitespace=nowarn"]
        let environment = ["GIT_INDEX_FILE": scratch.appendingPathComponent("index").path]
        switch action {
        case let .discard(files):
            try await discard(files, patch: url, worktreePath: worktreePath, environment: environment)

        case .reject:
            // A cached apply leaves no stat data. Refresh it so --index
            // accepts a matching working file without staging edits.
            try await git(["update-index", "-q", "--refresh"], in: worktreePath)
            try await git(apply + ["-R", "--index", url.path], in: worktreePath)

        case let .commit(message, indexPatch):
            let base = try await lineCommitBase(worktreePath)
            if message == nil, base.isEmpty {
                throw CommitChanged()
            }
            try await git(["read-tree", base.isEmpty ? "--empty" : base], in: worktreePath, environment: environment)
            try await git(apply + ["--cached", url.path], in: worktreePath, environment: environment)
            guard try await lineCommitBase(worktreePath) == base else {
                throw CommitChanged()
            }

            if indexPatch.isEmpty == false {
                // Keep the real index in step with the new tip. If signing
                // fails the lines stay staged, just like a file commit.
                if indexPatch.utf8.elementsEqual(patch.utf8) == false {
                    try indexPatch.write(to: url, atomically: true, encoding: .utf8)
                }
                try await git(apply + ["--cached", url.path], in: worktreePath)
            }
            let arguments = message.map { ["-m", $0] } ?? ["--amend", "--no-edit"]
            try await commitFromIndex(arguments, scratch: scratch, expectedHead: base, worktreePath: worktreePath)
        }
    }

    /// Binary patches require the exact original blob. Text patches can
    /// move to another block and --index can recreate a missing file.
    private func discard(
        _ files: [DiffFile], patch: URL, worktreePath: String, environment: [String: String],
    ) async throws {
        guard files.isEmpty == false, files.allSatisfy({ $0.indexLine != nil }),
              let tree = try await indexTree(worktreePath: worktreePath)
        else {
            throw DiscardUnavailable()
        }

        try await git(["read-tree", tree], in: worktreePath, environment: environment)
        try await git(
            ["--literal-pathspecs", "add", "--all", "--"] + files.flatMap(\.paths),
            in: worktreePath,
            environment: environment,
        )
        let diff = try await git(
            ["diff", "--cached", "--full-index"] + diffOptions(ignoringWhitespace: false) + [tree],
            in: worktreePath,
            environment: environment,
        )
        guard Set(DiffParser.parse(diff.standardOutput)) == Set(files) else {
            throw DiscardUnavailable()
        }

        let snapshot = try await git(["write-tree"], in: worktreePath, environment: environment)
            .standardOutput
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try await git(
            ["apply", "--whitespace=nowarn", "-R", "--cached", patch.path],
            in: worktreePath,
            environment: environment,
        )
        let attributes = patch.appendingPathExtension("attributes")
        try "* -diff\n".write(to: attributes, atomically: true, encoding: .utf8)
        let changes = try await git(
            [
                "--attr-source=" + emptyTree(worktreePath: worktreePath),
                "-c", "core.attributesFile=" + attributes.path,
                "diff", "--cached", "--binary", "--no-renames", "--no-textconv", snapshot,
            ],
            in: worktreePath,
            environment: environment,
        ).standardOutput
        guard changes.ranges(of: "\nGIT binary patch\n").count == files.count else {
            throw DiscardUnavailable()
        }

        try changes.write(to: patch, atomically: true, encoding: .utf8)
        try await git(["apply", patch.path], in: worktreePath)
    }

    private struct DiscardUnavailable: LocalizedError {
        var errorDescription: String? {
            "Git could not verify every selected file. No changes were discarded."
        }
    }

    /// Only an unborn branch may start with an empty index.
    private func lineCommitBase(_ path: String) async throws -> String {
        let head = try await git(["rev-parse", "--verify", "--quiet", "HEAD"], in: path, allowFailure: true)
        if head.status == 1 {
            return ""
        }
        guard head.succeeded else {
            throw CommandError(command: "git rev-parse HEAD", result: head)
        }

        return head.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
