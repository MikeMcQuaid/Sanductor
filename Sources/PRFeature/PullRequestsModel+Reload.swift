import SanductorData
import SanductorDomain
import TerminalUI

/// Reloading the listing and the merge queue answer, split from the
/// model body for length; the merge queue, loading and page-limit
/// flags are settable here for that reason.
extension PullRequestsModel {
    var commitsAboveBase: Int {
        guard let countedCommits, countedCommits.range == listedRange else {
            return 0
        }

        return countedCommits.count
    }

    @discardableResult
    func refreshCommitCount() async -> Int {
        guard let worktree = listedWorktree, let range = listedRange else {
            return 0
        }

        let generation = stacking.factsGeneration
        let count = await fetchCommitCount(worktree, range)
        guard generation == stacking.factsGeneration, range == listedRange else {
            return 0
        }

        countedCommits = (range, count)
        return count
    }

    /// Reverify signing and rebase facts when the sidebar changes,
    /// keeping Push disabled until the new tip is verified.
    func reverifyBranchFacts(from oldItems: [WorktreeItem]) {
        guard let current = branchItem else {
            return
        }

        let previous = oldItems.first { $0.worktree.path == current.worktree.path }
        guard previous?.branchStatus != current.branchStatus else {
            return
        }

        tipSignature = .unread
        stacking.factsGeneration += 1
        let generation = stacking.factsGeneration
        Task {
            guard generation == stacking.factsGeneration else {
                return
            }

            await refreshWorktreeFacts(current.worktree)
            await refreshCommitCount()
        }
    }

    /// The merge queue answer for the repository, which decides
    /// whether the merge action queues or merges.
    func loadMergeQueue() async {
        hasMergeQueue = await fetchHasMergeQueue()
        if hasMergeQueue {
            let previous = store.load().queuedCache
            _ = await pullRequests.queuedNumbers(repositoryPaths: [repository.path])
            if previous != store.load().queuedCache {
                UtilityTabTarget.pullRequestCacheChanged()
            }
            if let selected {
                self.selected = withCachedUnresolved(selected)
            }
        }
    }

    /// Whether the default branch takes a push, which is the one
    /// thing that lets Push run on it: a repository of your own
    /// usually does, a shared one guards it and refuses.
    func loadDefaultBranchPolicy() async {
        acceptsDefaultPushes = await fetchAcceptsDefaultPushes()
    }

    /// The cached listing paints instantly while the fetch runs; a
    /// kept selection is re-selected once the fetch answers, and a
    /// single result opens its conversation directly. The listing
    /// starts over at the first page and one page's fetch.
    /// `refreshingFacts` re-reads what the worktree itself says:
    /// its signing, its rebase need, its template and its stack.
    /// Moving up and down a stack leaves all of that alone, since
    /// every entry shares one worktree, and asking git again is
    /// what made the move feel like a load rather than a click.
    func reload(keepingSelection: Bool = false, refreshingFacts: Bool = true) async {
        listingGeneration += 1
        let previous = keepingSelection ? selected?.number : nil
        isLoading = true
        // The cache paints before any of the reading: the listing
        // this branch had last time is on screen at once, and the
        // fetch replaces it in place.
        page = 0
        if keepingSelection == false {
            selected = nil
        }
        paintCachedListing()
        // Selected from the cache, not after the fetch: a branch
        // with one pull request opens it the moment the tab does,
        // and clicking between worktrees paints what each had.
        if selected == nil, summaries.count == 1, let only = summaries.first {
            select(only)
        }
        let deferredPin = templateLoaded == false && needsDefaultPin ? selected?.number : nil
        loadDraft()
        if let worktree = branchItem?.worktree {
            if refreshingFacts {
                await refreshWorktreeFacts(worktree)
            } else if isBrowsingRemoteBranch == false {
                // An entry switch keeps the worktree's facts but
                // fills the form from this entry's own commits.
                await prefillFromSingleCommit(worktree)
            }
            await refreshCommitCount()
        }
        defer {
            isLoading = false
            hasLoaded = true
        }
        do {
            guard try await showListing(limit: GitHubClient.listLimit) else {
                return
            }

            updateStackNavigation()
            // A branch with one live pull request opens it: there
            // is nothing else the list could be for.
            let chosen = summaries.first { $0.number == previous }
                ?? (summaries.count == 1 ? summaries.first : nil)
            if let chosen, chosen.number != deferredPin || selected?.number != deferredPin {
                select(chosen)
            }
            ServiceStatus.shared.recordSuccess(doing: "Pull requests for " + repository.name)
            prefetchStack()
        } catch {
            ServiceStatus.shared.record(failure: error, doing: "Pull requests for " + repository.name)
        }
    }
}
