import Foundation
import SanductorData
import SanductorDomain
import TerminalUI

/// GitHub pull request polling, tiered by attention: the selected
/// worktree refreshes far more often than its repository's other
/// worktrees, which refresh more often than other expanded
/// repositories; repositories collapsed in the sidebar poll rarely.
/// GitHub rate limits, and attention rarely spans everything.
extension DashboardModel {
    /// The pull request a worktree's branch is showing, when the
    /// last fetch found one.
    public func pullRequest(for item: WorktreeItem) -> PullRequestSummary? {
        // Read so a bump repaints every row: the pane that fetched a
        // fresher summary bumps it through the storage bus.
        _ = pullRequestCacheGeneration
        let cached = pullRequests.summary(for: item.worktree)
        // Through the same choice the fetch makes, so a cache
        // holding a long-finished pull request stops speaking for
        // the branch the moment it is read, not at the next poll.
        let summary = cached.flatMap { Self.displayed([$0]) }
        return summary.map { stamped($0, repositoryPath: item.worktree.repositoryPath) }
    }

    /// A push can overtake a count already on its way to the sidebar and Review.
    public func publishedItem(_ item: WorktreeItem) -> WorktreeItem {
        _ = pullRequestCacheGeneration
        return pullRequests.pushedTip(for: item.worktree) == nil ? item : item.afterPush()
    }

    /// Refreshes which pull requests are in each repository's merge
    /// queue. One query per repository names every entry, which no
    /// per-pull-request field can answer, and it runs on the poll
    /// rather than per row.
    func refreshMergeQueues() async {
        // One query for every repository due, not one each.
        // While anything is queued the queue is what is about to
        // change, so it is asked about as often as the pull request.
        let previous = store.load().queuedCache
        let anythingQueued = previous.values.contains { $0.isEmpty == false }
            || groups.flatMap(\.items).contains { item in
                pullRequests.mergeRequestedRecently(
                    repositoryPath: item.worktree.repositoryPath,
                    branch: item.worktree.branch,
                )
            }
        _ = await pullRequests.queuedNumbers(
            repositoryPaths: groups.map(\.repository.path),
            interval: anythingQueued ? Self.inFlightInterval : Self.queueInterval,
        )
        if previous != store.load().queuedCache {
            UtilityTabTarget.pullRequestCacheChanged()
        }
    }

    /// The summary as the sidebar shows it: queued from the
    /// repository's own queue, and its unresolved conversations
    /// counted from the cache the conversation pane fills. GitHub only counts
    /// them through GraphQL, which the listing query cannot ask for
    /// and which is far too expensive to ask per branch per poll, so
    /// the row shows what the app has already read rather than
    /// fetching to find out.
    private func stamped(_ summary: PullRequestSummary, repositoryPath: String) -> PullRequestSummary {
        let key = AppMetadata.threadsKey(repositoryPath: repositoryPath, number: summary.number)
        let threads = store.load().threadsCache[key]?.threads ?? []
        let unresolved = threads.count { $0.isResolved == false }
        let queued = summary.state == "OPEN"
            && (store.load().queuedCache[repositoryPath]?.contains(summary.number) ?? summary.isQueued)
        // Copied rather than rebuilt field by field: a rebuild
        // silently drops whatever field it forgets, as it did with
        // the date a pull request closed.
        var stamped = summary
        stamped.unresolvedComments = unresolved
        stamped.isQueued = queued
        return stamped
    }

    /// One narrow query per due worktree branch instead of whole
    /// repositories: 200-row list queries timed out GitHub's GraphQL
    /// gateway on very large repositories. Failures keep the last
    /// cached answer, and a branch whose cached result is green and
    /// approved for its current commit is final and never refetched.
    func refreshStalePullRequests(forcing repositoryPaths: Set<String>) async {
        await refreshMergeQueues()
        let saved = UserDefaults.standard.string(forKey: "collapsedRepositories") ?? ""
        let collapsed = Set(saved.split(separator: "\n").map(String.init))
        for group in groups {
            let path = group.repository.path
            // An outage answers every branch identically, so one
            // branch probes for a recovery and the rest wait; the
            // repository a refresh was asked for keeps asking.
            let ridesOutOutage = ServiceStatus.shared.isUnavailable
                && repositoryPaths.contains(path) == false
            // The repository's own checkout is asked about too when
            // it is off its default branch: work done there has a
            // pull request like any other, and skipping the row left
            // it blank however often the poll came round.
            let rows = group.items.filter { $0.worktree.path != path || isOffDefaultBranch($0) }
            for item in rows {
                if ridesOutOutage, item.id != selection?.id {
                    continue
                }

                let previous = pullRequests.branchSummary(repositoryPath: path, branch: item.worktree.branch)
                do {
                    // Another pane can be the first to fetch the merged listing.
                    guard let summaries = try await pullRequests.listingIfDue(
                        repositoryPath: path,
                        scope: .branch(item.worktree.branch),
                        interval: interval(for: item, collapsed: collapsed),
                    ) else {
                        try await handleCachedMerge(for: item, previous: previous)
                        continue
                    }

                    // The listing says which pull request the branch has;
                    // its checks, review and mergeability come from the
                    // one-pull-request query, on its own stamp, since the
                    // listing's conditional REST carries none of them.
                    var summary = Self.displayed(summaries)
                    if let open = summary, open.state == "OPEN" {
                        let enriched = try? await pullRequests.summary(
                            repositoryPath: path,
                            number: open.number,
                            interval: interval(for: item, collapsed: collapsed),
                        )
                        summary = enriched ?? summary
                        summary?.stackStanding = open.stackStanding
                    }
                    try await fetchIfMerged(item, previous: previous, fresh: summaries)
                    persist(summary, previous: previous, worktree: item.worktree)
                    ServiceStatus.shared.recordSuccess(doing: "Pull requests for " + group.repository.name)
                } catch {
                    ServiceStatus.shared.record(
                        failure: error,
                        doing: "Pull requests for " + group.repository.name,
                    )
                    if error is GitClient.ConfigurationError {
                        break
                    }
                }
            }
            if ridesOutOutage == false {
                await refreshStackChecks(in: path, excluding: Set(rows.map(\.worktree.branch)), collapsed: collapsed)
            }
        }
    }

    private func refreshStackChecks(
        in repositoryPath: String, excluding branches: Set<String>, collapsed: Set<String>,
    ) async {
        let pending = pullRequests.pushedChecksDue(repositoryPath: repositoryPath, excluding: branches) { summary in
            isInFlight(summary, in: repositoryPath) ? Self.inFlightInterval
                : interval(for: repositoryPath, collapsed: collapsed)
        }
        for previous in pending {
            do {
                if let fresh = try await pullRequests.summary(
                    repositoryPath: repositoryPath, number: previous.number, interval: Self.inFlightInterval,
                ), fresh != previous {
                    UtilityTabTarget.pullRequestCacheChanged()
                }
            } catch {
                pullRequests.deferStackChecks(repositoryPath: repositoryPath, number: previous.number)
            }
        }
    }

    /// How many pull requests stack under this branch's, following
    /// base branches that are other cached pull requests' heads.
    /// 1 means unstacked.
    public func stackDepth(for item: WorktreeItem) -> Int {
        var byHead = [String: PullRequestSummary]()
        // Stacking is a question about open pull requests; a merged
        // one's base is history.
        for summary in stackCandidates(for: item) {
            byHead[summary.headBranch] = summary
        }
        guard var current = byHead[item.worktree.branch] else {
            return 1
        }

        var depth = 1
        var seen = Set([current.headBranch])
        while let next = byHead[current.baseBranch], seen.insert(next.headBranch).inserted {
            depth += 1
            current = next
        }
        return depth
    }

    /// Where the branch stands, using GitHub's reported membership
    /// or the cached pull request chain, including unpublished branches.
    public func stackStanding(for item: WorktreeItem) -> StackStanding {
        var byHead = [String: PullRequestSummary]()
        var byBase = [String: PullRequestSummary]()
        for summary in stackCandidates(for: item) {
            byHead[summary.headBranch] = summary
            byBase[summary.baseBranch] = summary
        }
        // Nothing open on GitHub chains to this branch, which is
        // the ordinary case before the pull requests exist; git
        // knows what is stacked here either way.
        guard let own = byHead[item.worktree.branch] else {
            return derivedStanding(for: item) ?? StackStanding(position: 1, height: 1)
        }

        let position = stackDepth(for: item)
        var height = position
        var current = own
        var seen = Set([current.headBranch])
        while let next = byBase[current.headBranch], seen.insert(next.headBranch).inserted {
            height += 1
            current = next
        }
        // GitHub's chain only reaches as far as the pull requests
        // that exist: a stack whose top is not pushed yet, or whose
        // entries all still target the default branch, measures
        // short or not at all. git sees the whole thing, so the
        // taller answer wins.
        let chained = own.stackStanding ?? StackStanding(position: position, height: height, base: own.baseBranch)
        guard let derived = derivedStanding(for: item), derived.height > chained.height else {
            return chained.isStacked
                ? chained
                : derivedStanding(for: item) ?? chained
        }

        return derived
    }

    // MARK: Private

    private func stackCandidates(for item: WorktreeItem) -> [PullRequestSummary] {
        let group = groups.group(holding: item)
        return pullRequests.cachedOpenPullRequests(in: item.worktree.repositoryPath)
            .filter { $0.isStackCandidate(in: group?.repository.fullName, defaultBranch: group?.defaultBranch) }
    }

    private static let selectedInterval: TimeInterval = 60
    /// While nothing is queued the queue changes only through a
    /// merge, which invalidates it, so the idle question is asked at
    /// the pace of an expanded repository: asked every minute it
    /// was the app's most expensive idle call, a second of GraphQL
    /// for an empty answer.
    private static let queueInterval: TimeInterval = 300

    /// A requested merge, queued pull request or running check uses
    /// the shortest cadence; branch listings keep the minute floor.
    private static let inFlightInterval: TimeInterval = 30

    /// Checks running longer than this are a stalled run or GitHub
    /// itself, not a result on its way, and the row goes back to
    /// its tier rather than asking twice a minute for hours.
    private static let pendingPatience: TimeInterval = 3_600

    /// Whether a pull request is about to change: queued, recently
    /// requested to merge or with checks running less than an hour.
    private func isInFlight(_ pullRequest: PullRequestSummary, in repositoryPath: String) -> Bool {
        if store.load().queuedCache[repositoryPath]?.contains(pullRequest.number) == true
            || pullRequests.mergeRequestedRecently(repositoryPath: repositoryPath, branch: pullRequest.headBranch)
        {
            return true
        }
        guard pullRequest.checks == "PENDING",
              let pending = pullRequests.pendingFor(repositoryPath: repositoryPath, number: pullRequest.number)
        else {
            return false
        }

        return pending < Self.pendingPatience
    }

    /// How long after merging or closing a pull request still speaks
    /// for a branch of the same name: thirty days.
    private static let collisionAge: TimeInterval = 2_592_000

    private func handleCachedMerge(for item: WorktreeItem, previous: PullRequestSummary?) async throws {
        let worktree = item.worktree
        guard previous?.state == "OPEN",
              let cached = pullRequests.cachedListing(
                  repositoryPath: worktree.repositoryPath, scope: .branch(worktree.branch),
              ),
              Self.observedMerge(previous: previous, fresh: cached)
        else {
            return
        }

        try await fetchIfMerged(item, previous: previous, fresh: cached)
        persist(Self.displayed(cached), previous: previous, worktree: worktree)
    }

    /// Fetch the new remote tip even when a pre-merge fetch is still fresh.
    private func fetchIfMerged(
        _ item: WorktreeItem,
        previous: PullRequestSummary?,
        fresh: [PullRequestSummary],
    ) async throws {
        guard Self.observedMerge(previous: previous, fresh: fresh),
              deletingPaths.contains(item.worktree.path) == false,
              let merged = fresh.first(where: { $0.number == previous?.number })
        else {
            return
        }

        try await service.fetchIfStale(repositoryPath: item.worktree.repositoryPath, maxAge: 0)
        pendingImmediateGitRead = true
        followUpDue = true
        await advanceMergedStack(item, merged: merged)
    }

    /// What a branch shows: its open pull request, or failing that
    /// its most recent recently-finished one, so a branch whose pull
    /// request merged reads as merged rather than as never having
    /// had one. Branch names get reused, and a pull request that
    /// finished long ago is a name collision rather than this
    /// branch's work, so it is ignored. Pure so the choice tests
    /// without GitHub.
    static func displayed(_ summaries: [PullRequestSummary], now: Date = Date()) -> PullRequestSummary? {
        if let open = summaries.first(where: { $0.state == "OPEN" }) {
            return open
        }

        let recent = summaries.filter { summary in
            guard let closed = summary.closedAt else {
                return false
            }

            return now.timeIntervalSince(closed) < Self.collisionAge
        }
        return recent.max { $0.number < $1.number }
    }

    /// Whether a poll observed the branch's pull request go from
    /// open to merged: the same number, open before, merged now. Pure
    /// so the rule tests without GitHub.
    static func observedMerge(previous: PullRequestSummary?, fresh: [PullRequestSummary]) -> Bool {
        guard let previous, previous.state == "OPEN", fresh.contains(where: { $0.state == "OPEN" }) == false else {
            return false
        }

        return fresh.contains { $0.number == previous.number && $0.state == "MERGED" }
    }

    private static let selectedRepositoryInterval: TimeInterval = 120
    private static let expandedInterval: TimeInterval = 300
    private static let collapsedInterval: TimeInterval = 1_800

    /// Records the branch's summary where the pane reads it too and,
    /// when it changed, tells the pane now: its header changes with
    /// the row rather than on its own next fetch.
    private func persist(_ summary: PullRequestSummary?, previous: PullRequestSummary?, worktree: Worktree) {
        pullRequests.rememberBranchSummary(summary, repositoryPath: worktree.repositoryPath, branch: worktree.branch)
        if previous?.state != summary?.state {
            nextStackDerivation[worktree.path] = nil
        }
        if previous != summary {
            UtilityTabTarget.pullRequestCacheChanged()
        }
    }

    private func interval(for item: WorktreeItem, collapsed: Set<String>) -> TimeInterval {
        // Requested merges, queue entries and running checks are
        // asked about at the fastest cadence whatever their row's tier.
        let pullRequest = pullRequest(for: item)
        if let pullRequest, pullRequest.state == "OPEN", isInFlight(pullRequest, in: item.worktree.repositoryPath) {
            return Self.inFlightInterval
        }
        return interval(for: item.worktree.repositoryPath, collapsed: collapsed, selected: selection?.id == item.id)
    }

    private func interval(for path: String, collapsed: Set<String>, selected: Bool = false) -> TimeInterval {
        if collapsed.contains(path) {
            return Self.collapsedInterval
        }
        if selected {
            return Self.selectedInterval
        }
        if selection?.worktree.repositoryPath == path {
            return Self.selectedRepositoryInterval
        }
        return Self.expandedInterval
    }
}
