import Foundation
import SanductorDomain
import Synchronization

// MARK: - SidebarReading

/// What one reading of the system already has in hand, travelling
/// together to every row rather than as three parameters each.
public struct SidebarReading: Sendable {
    let panes: [HerdrPane]
    let activity: [String: Date]
    let metadata: AppMetadata
}

/// The sidebar's reading of the system: every repository's worktrees
/// joined with their sessions. Read in parallel at every level, since
/// each worktree is a handful of git processes sharing nothing.
public extension SessionService {
    /// See `configureHerdrOnce`; process-wide on purpose.
    private static let herdrConfigured: Mutex = .init(false)

    /// The full dashboard state: every repository's worktrees joined
    /// with their sessions, plus foreign sessions.
    /// `scope` says whose git is read this time; the others come
    /// back as `kept` gave them, with their sessions brought up to
    /// date from the pane listing. `readingPanes` says whether that
    /// listing is asked for or the last one reused: asking is a
    /// `sudo` login shell, and the listing changes only when a
    /// session starts, ends or changes state, each of which wakes a
    /// reading that asks.
    @concurrent
    func overview(
        scope: GitReadScope = .all,
        kept: [RepositoryGroup] = [],
        readingPanes: Bool = true,
    ) async -> (groups: [RepositoryGroup], foreign: [AgentSession]) {
        await configureHerdrOnce()
        let panes =
            if readingPanes || lastPanes.hasAnswered == false {
                await panesOrLastAnswer()
            } else {
                lastPanes.last()
            }
        let activity = spool.activity()
        let metadata = store.load()
        let reading = SidebarReading(panes: panes, activity: activity, metadata: metadata)
        let keptByPath = Dictionary(kept.map { ($0.repository.path, $0) }) { first, _ in first }
        // Every repository is read at once, and every worktree within
        // one at once: each is a handful of git processes that share
        // nothing, and read one after another they were the seconds a
        // wide sidebar took to refresh. The order is put back after.
        let repositories = repositories()
        var groups = await withTaskGroup(of: (Int, RepositoryGroup).self) { tasks in
            for (index, repository) in repositories.enumerated() {
                // A repository not due keeps its last group, with only
                // the live session state, which is a pane listing
                // already in hand, brought up to date.
                tasks.addTask {
                    var unchanged = [Worktree: WorktreeItem]()
                    if scope.includes(repository.path) == false, let previous = keptByPath[repository.path] {
                        let current = await refreshingSessions(of: previous, reading: reading)
                        let idle = current.items.filter { scope.includes($0.worktree.path) == false }
                        if idle.count == current.items.count {
                            return (index, current)
                        }
                        unchanged = Dictionary(idle.map { ($0.worktree, $0) }) { first, _ in first }
                    }
                    return await (index, group(of: repository, reading: reading, unchanged: unchanged))
                }
            }
            var collected = [(Int, RepositoryGroup)]()
            for await result in tasks {
                collected.append(result)
            }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }
        // Repositories order by their worktrees' activity; the main
        // checkout's own churn deliberately does not count, except
        // while a session runs there, so resuming on the repository
        // page bumps its repository to the top like a worktree does.
        groups.sort { first, second in
            let firstActive = Self.hasActiveWork(of: first)
            let secondActive = Self.hasActiveWork(of: second)
            guard firstActive == secondActive else {
                return firstActive
            }

            let firstActivity = Self.repositoryActivity(of: first)
            let secondActivity = Self.repositoryActivity(of: second)
            return firstActivity == secondActivity
                ? first.repository.name < second.repository.name
                : firstActivity > secondActivity
        }
        let foreign = panes
            .filter { SessionName.isSanductor($0.sessionName) == false }
            .map(Self.foreignSession(of:))
        // The poll is the only thing running while a session is, so
        // it is what keeps the conversation copies current; the
        // schedule inside means this costs a dictionary lookup on
        // almost every tick.
        await backUpRunningConversations(groups)
        return (groups, foreign)
    }

    /// Once per run, on the first reading rather than the first
    /// launch: a `herdr worktree create` typed into a terminal
    /// should land right even before any session starts.
    internal func configureHerdrOnce() async {
        let first = Self.herdrConfigured.withLock { configured in
            let was = configured
            configured = true
            return was == false
        }
        guard first else {
            return
        }

        await herdr.configureWorktrees(directory: paths.worktreesDirectory)
    }

    /// A pane Sanductor did not create, shown rather than hidden.
    static func foreignSession(of pane: HerdrPane) -> AgentSession {
        AgentSession(
            name: pane.sessionName,
            agent: nil,
            status: pane.isFinished ? .finished : .running,
            paneID: pane.paneID,
            activity: pane.activity,
        )
    }

    /// Worktrees in the repository's container that its checkout
    /// does not list: an agent can clone a base of its own beside
    /// them and cut worktrees from that, and those deserve rows,
    /// sessions and deletion like any other. Each carries its
    /// owning checkout as its repository path, so branch work and
    /// removal land on the clone that actually holds the branch.
    /// One directory listing per poll is what makes a manual
    /// worktree appear without a restart.
    func strayWorktrees(of repository: Repository) -> [Worktree] {
        let container = worktreeContainer(repository: repository)
        let manager = FileManager.default
        let names = (try? manager.contentsOfDirectory(atPath: container)) ?? []
        return names.sorted().compactMap { name in
            let path = container + "/" + name
            guard name.hasPrefix(".") == false,
                  manager.fileExists(atPath: path + "/.git"),
                  let owner = GitClient.owningCheckout(of: path)
            else {
                return nil
            }

            return Worktree(
                repositoryName: repository.name,
                repositoryPath: owner,
                branch: GitClient.headFileBranch(worktreePath: path, includingRebase: true)
                    ?? Worktree.directoryBranch(at: path),
                path: path,
            )
        }
    }

    /// herdr's panes, or the listing it last answered with when the
    /// reading failed. See `LastPanes`: a listing that could not be
    /// read is not a listing of nothing.
    func panesOrLastAnswer() async -> [HerdrPane] {
        guard let panes = try? await herdr.panes() else {
            return lastPanes.kept()
        }

        lastPanes.remember(panes)
        return lastPanes.last()
    }

    /// The repository's own checkout as a worktree: its branch is
    /// whatever is actually checked out, so a feature branch in the
    /// main checkout still matches its pull request in the listing.
    func mainCheckout(of repository: Repository, baseRef: String?) async -> Worktree {
        await Worktree(
            repositoryName: repository.name,
            repositoryPath: repository.path,
            branch: git.currentBranch(worktreePath: repository.path)
                ?? GitClient.headFileBranch(worktreePath: repository.path, includingRebase: true)
                ?? baseRef.map(Self.branchName(fromBaseRef:)) ?? "main",
            path: repository.path,
        )
    }

    private func listedWorktrees(of repository: Repository, metadata: AppMetadata) async -> [Worktree] {
        do {
            return try await git.worktrees(of: repository)
        } catch is GitClient.ConfigurationError {
            let saved = metadata.cachedSidebar.first { $0.path == repository.path }
            return (saved?.worktrees ?? []).compactMap { row in
                guard row.isHostDirectory == false, row.path != repository.path,
                      FileManager.default.fileExists(atPath: row.path + "/.git")
                else {
                    return nil
                }

                return Worktree(
                    repositoryName: repository.name,
                    repositoryPath: repository.path,
                    branch: row.branch,
                    path: row.path,
                )
            }
        } catch {
            return []
        }
    }

    /// A kept group with each row's session re-read from the pane
    /// listing: what runs where can change between full readings,
    /// and the listing is free.
    private func refreshingSessions(of group: RepositoryGroup, reading: SidebarReading) async -> RepositoryGroup {
        var refreshed = group
        for (index, item) in group.items.enumerated() {
            refreshed.items[index] = await item.with(session: liveSession(of: item.worktree, reading: reading))
        }
        return refreshed
    }

    /// One repository's group: its checkout and every worktree,
    /// each read beside the others.
    func group(
        of repository: Repository,
        reading: SidebarReading,
        unchanged: [Worktree: WorktreeItem] = [:],
    ) async -> RepositoryGroup {
        async let fullName = git.fullName(of: repository)
        async let worktrees = listedWorktrees(of: repository, metadata: reading.metadata)
        let baseRef = await git.defaultBaseRef(of: repository)
        // One read for every branch's tip, counts and dates.
        let facts = await git.branchFacts(repositoryPath: repository.path, baseRef: baseRef)
        pullRequests.reconcile(repositoryPath: repository.path, facts: facts, previous: reading.metadata)
        // The main checkout always appears, so repositories show
        // with no worktrees and orphaned conversations stay
        // reachable.
        let mainCheckout = await mainCheckout(of: repository, baseRef: baseRef)
        var seenPaths: Set = [mainCheckout.path]
        var candidates = await [mainCheckout] + worktrees.filter { worktree in
            worktree.isAgentToolWorktree == false && seenPaths.insert(worktree.path).inserted
        }
        candidates += strayWorktrees(of: repository).filter { worktree in
            worktree.isAgentToolWorktree == false && seenPaths.insert(worktree.path).inserted
        }
        let items = await withTaskGroup(of: (Int, WorktreeItem).self) { tasks in
            for (index, worktree) in candidates.enumerated() {
                tasks.addTask {
                    if let kept = unchanged[worktree], let revision = facts[worktree.branch]?.revision,
                       kept.revision?.hasPrefix(revision + "\n") == true
                    {
                        return (index, kept)
                    }
                    return await (index, item(
                        worktree: worktree,
                        baseRef: baseRef,
                        facts: facts[worktree.branch],
                        reading: reading,
                    ))
                }
            }
            var collected = [(Int, WorktreeItem)]()
            for await result in tasks {
                collected.append(result)
            }
            return collected.sorted { $0.0 < $1.0 }.map(\.1)
        }
        // The main checkout stays pinned first; worktrees order by
        // recency of their own work. Directories of your own come
        // last: they have no activity to order by and are not what
        // the sidebar is mostly about.
        var sorted = [items[0]] + items.dropFirst().sorted { first, second in
            guard first.isActive == second.isActive else {
                return first.isActive
            }

            return first.lastActivityAt > second.lastActivityAt
        }
        sorted += await hostItems(of: repository, metadata: reading.metadata)
        return await RepositoryGroup(
            repository: Repository(name: repository.name, path: repository.path, fullName: fullName),
            items: sorted,
            defaultBranch: baseRef.map(Self.branchName(fromBaseRef:)),
            localBranches: git.recentBranches(in: repository.path, facts: facts),
        )
    }

    /// Nothing to count against without a base ref.
    private func aheadBehind(of worktree: Worktree, baseRef: String?) async -> (ahead: Int, behind: Int)? {
        guard let baseRef else {
            return nil
        }

        return await git.aheadBehind(worktreePath: worktree.path, baseRef: baseRef)
    }

    /// One worktree's row: its session, activity and git counts.
    func item(
        worktree: Worktree,
        baseRef: String?,
        facts: BranchFacts?,
        reading: SidebarReading,
    ) async -> WorktreeItem {
        let session = await liveSession(of: worktree, reading: reading)
        let past = await pastSessions(of: worktree, liveSession: session)

        var lastEvent = Date.distantPast
        if let session, let spooled = reading.activity[session.name] {
            lastEvent = spooled
        }
        if let newest = past.first {
            lastEvent = max(lastEvent, Date(timeIntervalSince1970: TimeInterval(newest.modifiedAt)))
        }
        // The counts and the date came with the repository's own
        // read; only uncommitted work is the worktree's to answer,
        // and only a detached head has to be asked the rest.
        async let state = git.localState(worktreePath: worktree.path)
        var known = facts
        if known == nil {
            known = await detachedFacts(of: worktree, baseRef: baseRef)
        }
        let local = await state
        // Work happening right now is `isActive`, never a "now"
        // stamp: stamping the moment in changed every active row on
        // every poll, and an unchanged row is what a tick may skip.
        let lastActivity = max(known?.committedAt ?? 0, Int(lastEvent.timeIntervalSince1970))
        return await WorktreeItem(
            worktree: worktree,
            session: session,
            isDirty: local.isDirty,
            aheadOfUpstream: known?.aheadOfUpstream,
            pastSessions: past,
            aheadOfDefault: known?.ahead,
            behindDefault: known?.behind,
            behindUpstream: known?.behindUpstream,
            lastActivityAt: lastActivity,
            revision: (known?.revision ?? "") + "\n" + (local.revision ?? ""),
            onlyPublishedChanges: git.onlyPublishedChanges(in: worktree, facts: known, base: baseRef),
            configurationError: local.configurationError,
            hasRebaseConflict: local.hasRebaseConflict,
        )
    }

    /// The session running in a worktree, matched by the recorded
    /// session name first: the pane's current path drifts when the
    /// agent changes directory, which made live sessions vanish from
    /// the UI.
    private func liveSession(of worktree: Worktree, reading: SidebarReading) async -> AgentSession? {
        let recorded = reading.metadata.sessionsByWorktree[worktree.path]
        guard let pane = reading.panes.first(where: { pane in
            SessionName.isSanductor(pane.sessionName)
                && (pane.sessionName == recorded || pane.currentPath == worktree.path)
        }) else {
            return nil
        }

        let agent = agentKind(of: pane.sessionName)
        var lastActivity = [reading.activity[pane.sessionName], pane.stateChangedAt].compactMap(\.self).max()
        var transcriptPath: String?
        if let agent {
            let resumeID = agent == .codexCLI ? nil : reading.metadata.resumeIDs[pane.sessionName]
            let transcripts = await sessionsInDirectories(of: worktree.path, liveSession: nil, agent: agent)
            transcriptPath = transcripts.first?.path
            if let newest = transcripts.first(where: { resumeID == nil || $0.resumeID == resumeID }) {
                lastActivity = max(
                    lastActivity ?? .distantPast, Date(timeIntervalSince1970: TimeInterval(newest.modifiedAt)),
                )
            }
        }
        return AgentSession(
            name: pane.sessionName,
            agent: agent,
            status: pane.isFinished ? .finished : .running,
            paneID: pane.paneID,
            activity: pane.activity,
            version: reading.metadata.agentVersions[pane.sessionName],
            transcriptPath: transcriptPath,
            lastActivityAt: lastActivity,
        )
    }

    /// The same facts for a worktree no branch name covers, which is
    /// one on a detached head: asked of the worktree itself, the way
    /// every worktree used to be.
    private func detachedFacts(of worktree: Worktree, baseRef: String?) async -> BranchFacts {
        async let counts = aheadBehind(of: worktree, baseRef: baseRef)
        async let committedAt = git.lastCommitDate(worktreePath: worktree.path)
        async let aheadOfUpstream = git.aheadOfUpstream(worktreePath: worktree.path)
        async let behindUpstream = git.behindUpstream(worktreePath: worktree.path)
        return await BranchFacts(
            ahead: counts?.ahead,
            behind: counts?.behind,
            aheadOfUpstream: aheadOfUpstream,
            behindUpstream: behindUpstream,
            committedAt: committedAt,
        )
    }
}
