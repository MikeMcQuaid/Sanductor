// MARK: - WorktreeItem

/// One worktree with everything the dashboard shows about it.
public struct WorktreeItem: Identifiable, Hashable, Sendable {
    // MARK: Lifecycle

    /// Creates a dashboard item.
    public init(
        worktree: Worktree,
        session: AgentSession?,
        isDirty: Bool,
        aheadOfUpstream: Int?,
        pastSessions: [TranscriptSession] = [],
        aheadOfDefault: Int? = nil,
        behindDefault: Int? = nil,
        behindUpstream: Int? = nil,
        lastActivityAt: Int = 0,
        revision: String? = nil,
        onlyPublishedChanges: Bool = false,
        configurationError: String? = nil,
        hasRebaseConflict: Bool = false,
    ) {
        self.worktree = worktree
        self.session = session
        self.pastSessions = pastSessions
        self.isDirty = isDirty
        self.aheadOfUpstream = aheadOfUpstream
        self.aheadOfDefault = aheadOfDefault
        self.behindDefault = behindDefault
        self.behindUpstream = behindUpstream
        self.lastActivityAt = lastActivityAt
        self.revision = revision
        self.hasRebaseConflict = hasRebaseConflict
        self.configurationError = configurationError
        self.onlyPublishedChanges = onlyPublishedChanges
    }

    // MARK: Public

    /// The worktree itself.
    public private(set) var worktree: Worktree

    /// The agent session running in it, when one exists.
    public private(set) var session: AgentSession?

    /// Earlier conversations discovered from transcripts, newest
    /// first, excluding the live session's own transcript.
    public let pastSessions: [TranscriptSession]

    /// Whether the worktree has uncommitted changes.
    public let isDirty: Bool

    public let hasRebaseConflict: Bool

    /// Why Git could not safely read the working tree.
    public let configurationError: String?

    /// Commits not yet pushed to the upstream, nil without one.
    public private(set) var aheadOfUpstream: Int?

    /// Commits on this branch missing from the default branch.
    public let aheadOfDefault: Int?

    /// Commits on the default branch missing from this branch.
    public let behindDefault: Int?

    /// Commits on the upstream missing from this branch, nil without
    /// one: with `aheadOfUpstream`, how far the branch and what was
    /// pushed have drifted apart.
    public private(set) var behindUpstream: Int?

    /// Whether Git confirmed that apparent local commits are already published.
    public let onlyPublishedChanges: Bool

    /// When the worktree last saw work: a commit, agent output, a
    /// running session or uncommitted edits. Seconds since 1970.
    public let lastActivityAt: Int

    /// The refs and local changes, including the shared default and detached HEAD.
    public let revision: String?

    /// Git state shared by the sidebar, PR pane and Review pane.
    public var branchStatus: BranchStatus {
        BranchStatus(
            worktreePath: worktree.path,
            branch: worktree.branch,
            isDirty: isDirty,
            aheadOfUpstream: aheadOfUpstream,
            aheadOfDefault: aheadOfDefault,
            behindDefault: behindDefault,
            behindUpstream: behindUpstream,
            revision: revision,
        )
    }

    /// Whether work is happening right now: a session with the run
    /// light on, or a session whose worktree holds uncommitted
    /// edits. Ordering reads this beside `lastActivityAt` rather
    /// than the moment being stamped into it: a "now" timestamp
    /// changed every active row on every poll, and row equality is
    /// what lets a tick redraw nothing.
    public var isActive: Bool {
        session != nil && (session?.status == .running || isDirty)
    }

    /// The stable identity, the worktree path.
    public var id: String {
        worktree.id
    }

    /// A newly created branch has no upstream until its first push.
    public func needsPush(hasPullRequest: Bool) -> Bool {
        if onlyPublishedChanges {
            return false
        }
        if let aheadOfUpstream {
            return aheadOfUpstream > 0
        }
        return hasPullRequest == false && (aheadOfDefault ?? 0) > 0
    }

    public func afterPush() -> Self {
        var item = self
        item.aheadOfUpstream = 0
        item.behindUpstream = 0
        return item
    }

    /// The same row with its session re-read: what runs where is a
    /// pane listing already in hand, where the rest of the row is
    /// git the idle repository was not asked again.
    public func with(session: AgentSession?) -> Self {
        var item = self
        item.session = session
        return item
    }

    /// The same row on a different branch, for a checkout that has
    /// just moved: the sidebar says so before the next full reading
    /// comes back.
    public func renamed(branch: String) -> Self {
        var item = self
        item.worktree = Worktree(
            repositoryName: worktree.repositoryName,
            repositoryPath: worktree.repositoryPath,
            branch: branch,
            path: worktree.path,
            isHostDirectory: worktree.isHostDirectory,
        )
        return item
    }

    /// The same row with no session running in it, for a close that
    /// should show on screen before herdr has been asked again.
    public func withoutSession() -> Self {
        with(session: nil)
    }
}

// MARK: - RepositoryGroup

/// A repository with its dashboard-ready worktrees.
public struct RepositoryGroup: Identifiable, Hashable, Sendable {
    // MARK: Lifecycle

    /// Creates a group; `defaultBranch` is nil when the repository
    /// has no resolvable default (never pushed, no `main`).
    public init(
        repository: Repository, items: [WorktreeItem], defaultBranch: String? = nil, localBranches: [String] = [],
    ) {
        self.repository = repository
        self.items = items
        self.defaultBranch = defaultBranch
        self.localBranches = localBranches
    }

    // MARK: Public

    /// The repository.
    public let repository: Repository

    /// Its worktrees in branch order.
    public var items: [WorktreeItem]

    /// The bare default branch name (`main`, never `origin/main`),
    /// so the sidebar can tell a main checkout off its default branch
    /// without asking git.
    public let defaultBranch: String?

    /// Local branches in newest-first order, read with the repository's other git state.
    public let localBranches: [String]

    /// The stable identity, the repository's.
    public var id: String {
        repository.id
    }

    public func canSwitchBranch(in worktree: Worktree) -> Bool {
        guard worktree.repositoryPath == repository.path, let defaultBranch, localBranches.isEmpty == false else {
            return true
        }

        let branches = Set(localBranches + [worktree.branch] + items
            .filter { $0.worktree.isHostDirectory == false && $0.worktree.repositoryPath == repository.path }
            .map(\.worktree.branch))
        return branches != [defaultBranch]
    }
}

public extension [RepositoryGroup] {
    /// The group an item belongs to: by membership first, since an
    /// adopted worktree's repository path names the clone that owns
    /// its branch, which no group is keyed by. Falling back to the
    /// repository path covers items from readings these groups have
    /// not caught up with yet.
    func group(holding item: WorktreeItem) -> RepositoryGroup? {
        group(holding: item.worktree)
    }

    /// See `group(holding:)` for an item.
    func group(holding worktree: Worktree) -> RepositoryGroup? {
        first { group in group.items.contains { $0.worktree.path == worktree.path } }
            ?? first { $0.repository.path == worktree.repositoryPath }
    }
}
