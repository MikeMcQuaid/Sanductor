import Foundation

public extension GitClient {
    /// The private index must be rebuilt from the new tip before retrying.
    struct CommitChanged: LocalizedError {
        public var errorDescription: String? {
            "The last commit changed before the update could be saved."
        }
    }

    /// Amends only the reviewed commit, preserving staged and
    /// working changes and leaving excluded changes uncommitted.
    func amend(
        worktreePath: String,
        excluding paths: [String],
        message: String,
        expectedHead: String,
        excludingLines patch: String = "",
    ) async throws {
        let scratch = FileManager.default
            .temporaryDirectory
            .appendingPathComponent("sanductor-amend-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let environment = ["GIT_INDEX_FILE": scratch.appendingPathComponent("index").path]
        try await git(["read-tree", expectedHead], in: worktreePath, environment: environment)
        if paths.isEmpty == false {
            let parent = try await git(["show", "--no-patch", "--format=%P", expectedHead], in: worktreePath)
                .standardOutput
                .split(whereSeparator: \.isWhitespace)
                .first
                .map(String.init)
            let source: String =
                if let parent {
                    parent
                } else {
                    try await emptyTree(worktreePath: worktreePath)
                }
            try await git(
                ["--literal-pathspecs", "restore", "--staged", "--source=" + source, "--"]
                    + excludingRenames(paths, commit: expectedHead, worktreePath: worktreePath),
                in: worktreePath,
                environment: environment,
            )
        }
        if patch.isEmpty == false {
            let url = scratch.appendingPathComponent("selection.patch")
            try patch.write(to: url, atomically: true, encoding: .utf8)
            try await git(
                ["apply", "--cached", "--whitespace=nowarn", "-R", url.path],
                in: worktreePath,
                environment: environment,
            )
        }
        guard await commitHash(of: "HEAD", worktreePath: worktreePath) == expectedHead else {
            throw CommitChanged()
        }

        try await commitFromIndex(
            ["--amend", "-m", message], scratch: scratch, expectedHead: expectedHead, worktreePath: worktreePath,
        )
    }

    /// Let Git handle signing, author and parents against a private HEAD.
    /// Only update the real ref if it still points at the reviewed commit.
    internal func commitFromIndex(
        _ arguments: [String], scratch: URL, expectedHead: String, worktreePath: String,
    ) async throws {
        let common = try await git(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: worktreePath)
            .standardOutput
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let environment = ["GIT_DIR": scratch.path, "GIT_COMMON_DIR": common, "GIT_WORK_TREE": worktreePath]
        // An unborn HEAD must also name a ref local to the private directory.
        let head = expectedHead.isEmpty ? "ref: refs/worktree/initial" : expectedHead
        try (head + "\n").write(to: scratch.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
        try await git(["commit"] + arguments, in: worktreePath, environment: environment)
        let commit = try await git(["rev-parse", "--verify", "HEAD"], in: worktreePath, environment: environment)
            .standardOutput
            .trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await git(["update-ref", "-m", "Review", "HEAD", commit, expectedHead], in: worktreePath)
        } catch {
            if await commitHash(of: "HEAD", worktreePath: worktreePath) ?? "" != expectedHead {
                throw CommitChanged()
            }
            throw error
        }
    }

    private func excludingRenames(_ paths: [String], commit: String, worktreePath: String) async throws -> [String] {
        var paths = paths
        // Rename records are NUL-separated status, old path, new path.
        var renames = try await git(
            ["diff-tree", "--root", "--no-commit-id", "-r", "-M", "--diff-filter=R", "--name-status", "-z", commit],
            in: worktreePath,
        )
        .standardOutput
        .split(separator: "\0")
        .map(String.init)
        .makeIterator()
        while renames.next() != nil, let old = renames.next(), let new = renames.next() {
            if paths.contains(new) {
                paths.append(old)
            }
        }
        return paths
    }
}
