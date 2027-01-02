import Foundation
import SanductorDomain

/// Deleting worktrees. Deletion never touches transcripts in the
/// sandbox home, so every conversation stays readable and resumable
/// from the repository's sessions browser afterwards.
public extension SessionService {
    /// Sweeps unused merged branches without changing any worktree.
    func cleanUpBranches(repository: Repository) async throws -> (deleted: [String], failures: [String]) {
        try await fetchIfStale(repositoryPath: repository.path)
        guard let base = await git.defaultBaseRef(of: repository) else {
            throw SessionServiceError(repository.name + " has no default branch to check for merged branches.")
        }

        return try await git.deleteMergedBranches(worktreePath: repository.path, into: base)
    }

    /// Kills any session, records its resume id, then removes the
    /// worktree and its branch. The recorded session mapping
    /// survives, which is how the conversation stays attributed to
    /// the repository.
    func deleteWorktree(item: WorktreeItem) async throws {
        let worktree = item.worktree
        guard worktree.path != worktree.repositoryPath else {
            throw CommandError(
                command: "delete " + worktree.path,
                result: ProcessResult(
                    status: 1,
                    standardOutput: "",
                    standardError: "The main checkout cannot be deleted",
                ),
            )
        }

        await stopSession(of: item)

        let repository = Repository(name: worktree.repositoryName, path: worktree.repositoryPath)
        do {
            try await git.removeWorktree(
                repository: repository,
                worktreePath: worktree.path,
                branch: worktree.branch,
            )
        } catch {
            guard FileManager.default.fileExists(atPath: worktree.path) else {
                throw error
            }

            // Agents create files as the sandbox user (build
            // products, caches) that the host user cannot delete;
            // the removal runs again as their owner, then git
            // forgets the worktree.
            try await removeAsSandboxUser(path: worktree.path)
            try await git.forgetWorktree(repository: repository, branch: worktree.branch)
        }
        forgetRemovedWorktree(worktree)
        try await git.removeUnusedForkRemotes(repositoryPath: repository.path)
    }

    /// Records the resume id of a worktree's session and kills it, as
    /// deleting the worktree does first; a batch deletion stops every
    /// worktree's this way before removing any.
    func stopSession(of item: WorktreeItem) async {
        let worktree = item.worktree
        let sessionName = item.session?.name
            ?? SessionName.make(repository: worktree.repositoryName, branch: worktree.branch, agent: .claudeCode)
        rememberResumeID(sessionName: sessionName, worktreePath: worktree.path)
        await killSession(name: sessionName)
    }

    /// Deletes a repository's checkout from disk, refusing while the
    /// dashboard's rule (`RepositoryGroup.deletionBlocker`) would:
    /// the rule is re-read here from a fresh reading so a stale
    /// sidebar can never delete work. The checkout goes as the host
    /// user first and as the sandbox user when its files are owned
    /// there, then the repository's empty worktree container and any
    /// symlink in the home directory that pointed at the checkout.
    /// Conversations stay readable: transcripts live in the sandbox
    /// home and the recorded session mapping survives.
    func deleteRepository(_ repository: Repository) async throws {
        let group = await overview().groups.first { $0.repository.path == repository.path }
        let blocker: String? =
            if let group {
                group.deletionBlocker
            } else {
                "the repository is no longer listed"
            }
        if let blocker {
            throw CommandError(
                command: "delete " + repository.path,
                result: ProcessResult(status: 1, standardOutput: "", standardError: "Not deleted: " + blocker),
            )
        }

        do {
            try FileManager.default.removeItem(atPath: repository.path)
        } catch {
            try await removeAsSandboxUser(path: repository.path)
        }
        try? FileManager.default.removeItem(atPath: worktreeContainer(repository: repository))
        // The symlink this app made sits at the top of the home
        // directory and nowhere else. Guarded folders are skipped by
        // name rather than read and discarded: reading one is what
        // asks the user for permission to see their Documents.
        let home = FileManager.default.homeDirectoryForCurrentUser
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        for entry in entries where Self.guardedFolders.contains(entry) == false {
            let link = home.appending(path: entry).path
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: link)) == repository.path {
                try? FileManager.default.removeItem(atPath: link)
            }
        }
    }

    /// Adds the worktree a new session works in, under the
    /// repository's own directory, on `base` or the default branch.
    func createWorktreePath(
        repository: Repository, branch: String, base: String? = nil, restoring originalPath: String? = nil,
    ) async throws -> String {
        try await fetchIfStale(repositoryPath: repository.path, maxAge: Self.worktreeFetchInterval)
        if let base {
            // It may have been deleted since the form listed it.
            guard await git.commitHash(of: "refs/heads/" + base, worktreePath: repository.path) != nil else {
                throw SessionServiceError("`" + base + "` no longer exists; choose another base branch.")
            }
        } else if let defaultBase = await git.defaultBaseRef(of: repository),
                  await git.commitHash(of: defaultBase, worktreePath: repository.path) == nil
        {
            // A default branch GitHub renamed leaves `origin/HEAD`
            // naming a branch the pruning fetch has just removed, and
            // a worktree cannot start from a ref that is gone: origin
            // is asked where its HEAD points now, the way an explicit
            // fetch asks, rather than failing where a hand-run `git
            // remote set-head` was the only way on.
            await progress("`" + defaultBase + "` is gone from origin; asking where its HEAD points now")
            if let move = try await git.followDefaultBranch(of: repository) {
                await progress("The default branch moved from `" + move.previous + "` to `" + move.current + "`")
            }
        }
        let container = worktreeContainer(repository: repository) + "/"
        let restored = try originalPath.flatMap { path -> String? in
            let name = URL(filePath: path).lastPathComponent
            guard path == container + name, name.hasPrefix(".") == false,
                  name.contains(where: \.isNewline) == false,
                  try LocalTemporaryFileReader().attributes(path, relativeTo: AT_FDCWD) == nil
            else {
                return nil
            }

            return path
        }
        let path = restored ?? container + branch.replacing("/", with: "-")
        await progress("Running `git worktree add " + path + "`" + (base.map { " on `" + $0 + "`" } ?? ""))
        try await git.createWorktree(
            repository: repository, branch: branch, at: path, base: base, replacingMissing: restored != nil,
        )
        await progress("Worktree ready at `" + path + "`")
        return path
    }

    /// Names a free branch after `name` and adds its worktree, one
    /// launch at a time per repository: launches started together
    /// all found the same name free, and their fetches and worktree
    /// additions raced on the same refs. A launch queued behind
    /// another finds that one's fetch fresh and skips its own.
    internal func createWorktree(
        repository: Repository,
        named name: String,
        base: String? = nil,
        restoring originalPath: String? = nil,
    ) async throws -> WorktreeSlot {
        try await git.withRemoteOperation(worktreePath: repository.path, onWait: progress) {
            let branch = await availableBranch(repository: repository, base: name)
            let path = try await createWorktreePath(
                repository: repository, branch: branch, base: base, restoring: originalPath,
            )
            return WorktreeSlot(repository: repository, branch: branch, path: path)
        }
    }

    /// Adds a detached worktree, letting `gh pr checkout` create the
    /// branch afterwards.
    func createDetachedWorktreePath(repository: Repository, name: String) async throws -> String {
        let path = worktreeContainer(repository: repository) + "/" + name
        try await git.addDetachedWorktree(repository: repository, at: path)
        return path
    }

    /// Fetches and prunes the repository's remotes.
    /// An explicit fetch, which also follows the default branch when
    /// GitHub has moved it; the poll's fetches never do, since a
    /// move is rare and the check is a round trip.
    @discardableResult
    func fetch(repository: Repository) async throws -> GitClient.DefaultBranchMove? {
        try await git.fetch(repositoryPath: repository.path)
        rememberFetch(repositoryPath: repository.path)
        return try await git.followDefaultBranch(of: repository)
    }

    /// A tracked file's committed content; see `GitClient`.
    func trackedFile(worktreePath: String, path: String, revision: String = "HEAD") async -> String? {
        await git.trackedFile(worktreePath: worktreePath, path: path, revision: revision)
    }

    /// Why a merge-safe cleanup refused a worktree, so the caller can
    /// name what a forced deletion would destroy.
    enum CleanupRefusal: Equatable, Sendable {
        /// Uncommitted changes would be lost.
        case dirty
        /// Commits not on the base branch would be lost.
        case unmerged
        /// Other stack branches still have unmerged work.
        case unfinishedStack([String])
        case unverified
    }

    /// The merge-safe cleanup of a real worktree: refused outright
    /// when the worktree is dirty or its branch has commits the base
    /// branch lacks, so nothing this path does can lose work; the
    /// force delete is a separate, confirmed action. Returns the
    /// refusal, nil when the worktree was removed.
    func cleanUpMergedWorktree(
        item: WorktreeItem,
        baseRef: String,
        knownBranches: [String] = [],
        reportFailure: @Sendable (String) async -> Void = { PerformanceLog.recordMessage($0, isError: true) },
    ) async throws -> CleanupRefusal? {
        let worktree = item.worktree
        func checkMerge() async throws -> CleanupRefusal? {
            try await mergeCleanupRefusal(for: worktree, baseRef: baseRef, knownBranches: knownBranches)
        }
        var refusal = try await checkMerge()
        if refusal == .unmerged, baseRef.hasPrefix("origin/") {
            let branch = Self.branchName(fromBaseRef: baseRef)
            try await git.git(
                ["fetch", "origin", "+refs/heads/\(branch):refs/remotes/\(baseRef)"],
                in: worktree.repositoryPath,
                remote: "origin",
            )
            refusal = try await checkMerge()
        }
        if let refusal {
            return refusal
        }
        let repository = Repository(name: worktree.repositoryName, path: worktree.repositoryPath)
        let sessionName = item.session?.name
            ?? SessionName.make(repository: worktree.repositoryName, branch: worktree.branch, agent: .claudeCode)
        rememberResumeID(sessionName: sessionName, worktreePath: worktree.path)
        await killSession(name: sessionName)
        try await git.removeMergedWorktree(
            repository: repository, worktreePath: worktree.path, removeAsSandboxUser: removeAsSandboxUser(path:),
        )
        forgetRemovedWorktree(worktree)
        do {
            let cleanup = try await git.deleteMergedBranches(worktreePath: repository.path, into: baseRef)
            for failure in cleanup.failures {
                await reportFailure(failure)
            }
        } catch {
            await reportFailure("Deleting merged branches failed: " + error.localizedDescription)
        }
        do {
            try await git.removeUnusedForkRemotes(repositoryPath: repository.path)
        } catch {
            await reportFailure("Removing unused fork remotes failed: " + error.localizedDescription)
        }
        return nil
    }

    private func forgetRemovedWorktree(_ worktree: Worktree) {
        store.update { $0.keptMerges = $0.keptMerges.filter { $0.key.path != worktree.path } }
        ConversationBackup(paths: paths).forget(worktree: worktree)
        StackSelection.remember(nil, for: worktree.path)
    }

    /// Deletes a path as the sandbox user through the launcher, for
    /// files the host user does not own.
    private func removeAsSandboxUser(path: String) async throws {
        let command = launcher.command(
            payload: "/bin/rm -rf -- " + path.shellQuoted,
            initialDirectory: launcher.sharedWorkspace,
            sessionID: UUID().uuidString,
            sessionName: "sanductor-delete",
        )
        let failure: String?
        do {
            let result = try await processes.run(command, workingDirectory: nil, environment: [:])
            failure = result.succeeded ? nil : CommandError(command: "rm -rf " + path, result: result).errorDescription
        } catch {
            failure = error.localizedDescription
        }
        if try LocalTemporaryFileReader().attributes(path, relativeTo: AT_FDCWD) != nil {
            throw SessionServiceError(
                "Manual cleanup with sudo is required for " + path + " after both " + paths.hostUser
                    + " and " + sandboxUser + " tried to delete it." + (failure.map { "\n" + $0 } ?? ""),
            )
        }
    }

    /// Every conversation attributable to the repository, whichever
    /// worktree it ran in, including worktrees that no longer exist.
    /// Newest first.
    func repositorySessions(
        for repository: Repository,
    ) async -> [(session: TranscriptSession, worktreePath: String)] {
        var candidates = [repository.path]
        var known = Set(candidates)
        let worktrees = await (try? git.worktrees(of: repository)) ?? []
        let slug = SessionName.slug(repository.name)
        let recorded = store.load()
            .sessionsByWorktree
            .filter { _, sessionName in SessionName.repositorySlug(of: sessionName) == slug }
            .map(\.key)
        for path in worktrees.map(\.path) + recorded.sorted() where known.insert(path).inserted {
            candidates.append(path)
        }
        // Decoding a transcript directory's name cannot tell a dash
        // from the underscore or dot it replaced, so a discovered
        // path that encodes the same as a known worktree is that
        // worktree; only a genuinely unknown one becomes a candidate.
        let encodedKnown = Set(candidates.compactMap(encodedTranscriptName))
        let discovered = transcriptWorktreePaths(under: worktreeContainers(of: candidates))
        for path in discovered where known.insert(path).inserted {
            if let encoded = encodedTranscriptName(path), encodedKnown.contains(encoded) {
                continue
            }

            candidates.append(path)
        }

        var seen = Set<String>()
        var results = [(session: TranscriptSession, worktreePath: String)]()
        for path in candidates {
            let sessions = await sessionsInDirectories(of: path, liveSession: nil)
            for session in sessions where seen.insert(session.id).inserted {
                results.append((session, path))
            }
        }
        return results.sorted { $0.session.modifiedAt > $1.session.modifiedAt }
    }

    // MARK: Internal

    /// How Claude Code names a working directory's transcript
    /// directory, for telling two spellings of one path apart.
    internal func encodedTranscriptName(_ path: String) -> String? {
        runners
            .first(where: \.scopesTranscriptsByWorkingDirectory)?
            .transcriptDirectory(workingDirectory: path, sandboxHome: paths.sandboxHome)
            .map { URL(filePath: $0).lastPathComponent }
    }

    /// The `worktrees/<repository>` directories the paths live
    /// under: a repository's worktrees share their container, so
    /// the containers attribute conversations to the repository.
    internal func worktreeContainers(of worktreePaths: [String]) -> [String] {
        let prefix = paths.worktreesDirectory + "/"
        var containers = [String]()
        for path in worktreePaths where path.hasPrefix(prefix) {
            guard let group = path.dropFirst(prefix.count).split(separator: "/").first else {
                continue
            }

            let container = prefix + group
            if containers.contains(container) == false {
                containers.append(container)
            }
        }
        return containers
    }

    private static let worktreeFetchInterval: TimeInterval = 3_600

    /// Worktree paths reconstructed from transcript directory names
    /// under the containers, so conversations survive worktrees that
    /// were deleted without ever being recorded. Directory names
    /// encode the working directory, so a name extending a
    /// container's encoding locates a conversation inside it.
    internal func transcriptWorktreePaths(under containers: [String]) -> [String] {
        var found = [String]()
        for runner in runners where runner.scopesTranscriptsByWorkingDirectory {
            for container in containers {
                guard let encoded = runner.transcriptDirectory(
                    workingDirectory: container,
                    sandboxHome: paths.sandboxHome,
                ) else {
                    continue
                }

                let root = URL(filePath: encoded).deletingLastPathComponent().path
                let prefix = URL(filePath: encoded).lastPathComponent + "-"
                let entries = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
                for entry in entries.sorted() where entry.hasPrefix(prefix) {
                    found.append(container + "/" + entry.dropFirst(prefix.count))
                }
            }
        }
        return found
    }
}
