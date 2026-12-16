import Foundation
import SanductorDomain

extension GitClient {
    /// The server checks this lease even when the tracking ref came from an earlier fetch.
    func pushKnownTip(
        branch: String, remote: String, worktreePath: String, onPushed: PushHandler?,
    ) async throws -> Bool {
        let tip = await commitHash(of: "refs/remotes/" + remote + "/" + branch, worktreePath: worktreePath) ?? ""
        if tip.isEmpty == false, await isAncestor(tip, of: branch, worktreePath: worktreePath) == false,
           await refWasBranchTip(worktreePath: worktreePath, branch: branch, ref: tip) == false
        {
            return false
        }
        do {
            try await sendBranch(
                branch, sourceCommit: nil, destination: (remote, tip), worktreePath: worktreePath, onPushed: onPushed,
            )
            return true
        } catch let error as CommandError where error.result.standardOutput.contains("[rejected] (stale info)") {
            return false
        }
    }

    func sendBranch(
        _ branch: String,
        sourceCommit: String?,
        destination: (remote: String, lease: String),
        worktreePath: String,
        onPushed: PushHandler?,
    ) async throws {
        let (remote, lease) = destination
        let ref = "refs/heads/" + branch
        guard let commit = await commitHash(of: sourceCommit ?? ref, worktreePath: worktreePath) else {
            throw SessionServiceError("Cannot read the tip of " + branch)
        }

        try await git(
            ["push", "--porcelain", "--force-with-lease=" + ref + ":" + lease, remote, commit + "^{commit}:" + ref],
            in: worktreePath,
            remote: remote,
        )
        guard sourceCommit == nil else {
            onPushed?(commit, nil)
            return
        }

        try await setUpstreams(leases: [branch: lease], remote: remote, in: worktreePath) { stale in
            onPushed?(commit, stale[branch])
        }
    }

    /// A single-branch clone may never fetch the ref required by `branch --set-upstream-to`.
    func setUpstreams(
        leases: [String: String], remote: String, in path: String, onPushed: ([String: String]) -> Void,
    ) async throws {
        var stale = leases
        defer { onPushed(stale) }
        // A restricted fetch refspec can leave the destination at the pre-push lease.
        let prefix = "refs/remotes/" + remote + "/"
        let output = try await git(
            [
                "for-each-ref",
                "--format=%(refname)%09%(upstream:remotename)%09%(upstream:remoteref)%0a%(refname)%09%(objectname)",
            ]
                + leases.keys.flatMap { ["refs/heads/" + $0, prefix + $0] },
            in: path,
        )
        let tracking = Set(output.standardOutput.split(separator: "\n"))
        stale = leases.filter { branch, lease in tracking.contains(prefix + branch + "\t" + lease) }
        // Rewriting existing tracking settings wakes every worktree that shares the config.
        let branches = leases.keys.filter { branch in
            tracking.contains("refs/heads/" + branch + "\t" + remote + "\trefs/heads/" + branch) == false
        }
        guard branches.isEmpty == false else {
            return
        }

        let rebase = try await git(["config", "--get", "branch.autoSetupRebase"], in: path, allowFailure: true)
            .standardOutput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        for branch in branches {
            let key = "branch." + branch
            try await git(["config", "--local", "--replace-all", key + ".remote", remote], in: path)
            try await git(["config", "--local", "--replace-all", key + ".merge", "refs/heads/" + branch], in: path)
            if rebase == "remote" || rebase == "always" {
                try await git(["config", "--local", "--replace-all", key + ".rebase", "true"], in: path)
            }
        }
    }

    /// Captures the lease before rebasing, so later background fetches cannot change it.
    func preparePush(
        worktreePath: String,
        branch: String,
        remote: String,
        parent: String? = nil,
        fetchedTip: String? = nil,
        busyWorktrees: @Sendable () async -> Set<String> = { [] },
    ) async throws -> String {
        let tip: String
        if let fetchedTip {
            tip = fetchedTip
        } else {
            try await git(["fetch", "--prune", remote], in: worktreePath, remote: remote)
            tip = await commitHash(of: "refs/remotes/" + remote + "/" + branch, worktreePath: worktreePath) ?? ""
        }
        guard tip.isEmpty == false else {
            return ""
        }
        guard await isAncestor(tip, of: branch, worktreePath: worktreePath) == false,
              await refWasBranchTip(worktreePath: worktreePath, branch: branch, ref: tip) == false
        else {
            return tip
        }

        let base = await defaultBaseRef(of: Repository(name: "", path: worktreePath))
        if let currentParent = parent ?? base,
           await isAncestor(currentParent, of: branch, worktreePath: worktreePath),
           await isAncestor(currentParent, of: tip, worktreePath: worktreePath) == false
        {
            let unseen = try await unseenCommits(tip: tip, base: base, branch: branch, remote: remote, in: worktreePath)
            if unseen.isEmpty {
                return tip
            }
            throw SessionServiceError(
                "Remote branch `\(remote)/\(branch)` has unseen commits "
                    + "and does not contain `\(currentParent)`.\n"
                    + unseen.joined(separator: "\n") + "\n"
                    + "Integrate or explicitly resolve the remote history before pushing.",
            )
        }

        try await rebaseForPush(
            worktreePath: worktreePath, branch: branch, onto: tip, from: nil, busyWorktrees: busyWorktrees,
        )
        return tip
    }

    /// A server-side restack changes every hash above the merge, including the branch's parents.
    private func unseenCommits(
        tip: String, base: String?, branch: String, remote: String, in path: String,
    ) async throws -> [String] {
        guard let base, let fork = await mergeBase(tip, base, worktreePath: path) else {
            return [tip]
        }

        let commits = try await pushCommits(["--reverse", fork + ".." + tip], in: path)
        guard commits.last?.hash == tip else {
            return [tip]
        }

        let pushed = try await git(
            [
                "reflog", "show", "--no-show-signature", "--format=%H", "--grep-reflog=^update by push$", "-1",
                "refs/remotes/" + remote + "/" + branch, "--",
            ],
            in: path,
        )
        .standardOutput
        .split(separator: "\n")
        .first
        var known = Set<PushCommit>()
        if let pushed {
            known = try await Set(pushCommits(["--no-merges", fork + ".." + pushed], in: path))
        }
        // Several local amends must never justify more commits than we pushed.
        if pushed == nil || commits.count <= known.count {
            try await known.formUnion(pushCommits(
                ["--walk-reflogs", "--no-merges", "--min-parents=1", "refs/heads/" + branch], in: path,
            ))
        }

        let messages = Set(commits.map(\.message)).intersection(known.map(\.message))
        let hashes = Set(known.union(commits).filter { messages.contains($0.message) }.map(\.hash))
        let ids = try await patchIDs(for: hashes, in: path)
        var remaining = [Data: Int]()
        for candidate in known {
            if let patch = candidate.patch(in: ids) {
                remaining[patch, default: 0] += 1
            }
        }
        return commits.compactMap { commit in
            if let patch = commit.patch(in: ids), remaining[patch, default: 0] > 0 {
                remaining[patch, default: 0] -= 1
                return nil
            }
            return commit.hash + " " + commit.message.prefix { $0.isNewline == false }
        }
    }

    private struct PushCommit: Hashable {
        let hash: String
        let message: Substring

        /// Keep the complete message byte-for-byte, including whitespace and Unicode spelling.
        func patch(in ids: [String: String]) -> Data? {
            ids[hash].map { Data(($0 + "\0" + message).utf8) }
        }
    }

    private func patchIDs(for hashes: Set<String>, in path: String) async throws -> [String: String] {
        guard hashes.isEmpty == false else {
            return [:]
        }

        let revisions = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let patches = revisions.appendingPathExtension("patch")
        defer {
            try? FileManager.default.removeItem(at: revisions)
            try? FileManager.default.removeItem(at: patches)
        }
        try (hashes.joined(separator: "\n") + "\n").write(to: revisions, atomically: true, encoding: .utf8)
        try await git(
            [
                "diff-tree", "--stdin", "--patch", "--no-color", "--no-ext-diff", "--no-textconv", "--no-renames",
                "--full-index", "--output=" + patches.path, "--",
            ],
            in: path,
            standardInput: revisions,
        )
        let result = try await git(["patch-id", "--stable"], in: path, standardInput: patches)
        var ids = [String: String]()
        for line in result.standardOutput.split(separator: "\n") {
            let fields = line.split(separator: " ")
            if let id = fields.first, let hash = fields.dropFirst().first {
                ids[String(hash)] = String(id)
            }
        }
        // patch-id skips empty commits. Confirm that no parent differs before matching them.
        let missing = hashes.subtracting(ids.keys)
        if missing.isEmpty == false {
            let changed = try await git(
                ["diff-tree", "--stdin", "--no-patch", "--root", "-m", "--format=%H", "--"],
                in: path,
                standardInput: revisions,
            )
            for hash in missing.subtracting(changed.standardOutput.split(separator: "\n").map(String.init)) {
                ids[hash] = "empty"
            }
        }
        return ids
    }

    private func pushCommits(_ revisions: [String], in path: String) async throws -> [PushCommit] {
        try await git(["log", "-z", "--no-show-signature", "--format=%H %B"] + revisions + ["--"], in: path)
            .standardOutput
            .split(separator: "\0")
            .map { record in
                let hash = record.prefix { $0 != " " }
                return PushCommit(hash: String(hash), message: record.dropFirst(hash.count + 1))
            }
    }

    func integratePushParent(
        _ parent: (branch: String, previousTip: String)?,
        branch: String,
        worktreePath: String,
        busyWorktrees: @Sendable () async -> Set<String>,
    ) async throws {
        if let parent, await commitHash(of: parent.branch, worktreePath: worktreePath) != parent.previousTip,
           await isAncestor(parent.branch, of: branch, worktreePath: worktreePath) == false
        {
            try await rebaseForPush(
                worktreePath: worktreePath,
                branch: branch,
                onto: parent.branch,
                from: parent.previousTip,
                busyWorktrees: busyWorktrees,
            )
        }
    }

    /// Integrates in the branch's own worktree and restores whichever branch was selected.
    func rebaseForPush(
        worktreePath: String,
        branch: String,
        onto tip: String,
        from oldBase: String?,
        busyWorktrees: @Sendable () async -> Set<String>,
    ) async throws {
        let path = await branchHolders(worktreePath: worktreePath)[branch] ?? worktreePath
        guard await busyWorktrees().contains(where: { busy in
            URL(fileURLWithPath: busy).resolvingSymlinksInPath().path
                == URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        }) == false else {
            throw SessionServiceError("`" + branch + "`'s agent is busy; push again once it is idle or done.")
        }

        let held = await currentBranch(worktreePath: path)
        guard let held else {
            throw SessionServiceError("Check out a branch before integrating remote work.")
        }

        try await preservingChanges(in: [path]) {
            do {
                try await rebaseSigned(worktreePath: path, branch: branch, onto: tip, from: oldBase)
            } catch {
                if held != branch {
                    try? await checkout(branch: held, worktreePath: path)
                }
                throw error
            }
            if held != branch {
                try await checkout(branch: held, worktreePath: path)
            }
        }
    }
}
