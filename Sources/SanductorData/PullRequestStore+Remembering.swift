import SanductorDomain

/// Answers fetched elsewhere, remembered so they answer later reads
/// and hold off later fetches like the store's own. Split from the
/// store for length.
public extension PullRequestStore {
    /// Every open pull request the app knows of in a repository:
    /// the per-branch answers the poll keeps, plus every listing
    /// the shared store has cached. A stack's other branches have
    /// no worktree of their own, so their pull requests only ever
    /// arrive through the tab's listings, and a chain walked over
    /// the poll's answers alone stopped at the first of them.
    func cachedOpenPullRequests(in repositoryPath: String) -> [PullRequestSummary] {
        let prefix = repositoryPath + "#"
        let polled = store.load().pullRequestCache.filter { $0.key.hasPrefix(prefix) }.map(\.value)
        let listed = store.load()
            .pullRequestListsCache
            .filter { $0.key.hasPrefix("list#" + repositoryPath + "#") }
            .flatMap(\.value.summaries)
        var seen = Set<Int>()
        return (polled + listed).filter { $0.state == "OPEN" && seen.insert($0.number).inserted }
    }

    /// Remembers a listing fetched elsewhere, so it answers later
    /// reads and holds off later fetches like the store's own, and
    /// hands it back as the caches took it: a pushed branch's row
    /// painted pending until GitHub has caught up.
    @discardableResult
    func rememberListing(
        repositoryPath: String,
        scope: GitHubClient.ListScope,
        summaries: [PullRequestSummary],
        limit: Int = GitHubClient.listLimit,
    ) -> [PullRequestSummary] {
        var kept = summaries
        store.update { metadata in
            kept = Self.record(
                summaries,
                key: Self.listingKey(repositoryPath: repositoryPath, scope: scope),
                repositoryPath: repositoryPath,
                limit: limit,
                in: &metadata,
            )
        }
        return kept
    }

    /// Records what a branch is showing; nil forgets it, which is
    /// what a branch whose pull request has gone gets.
    func rememberBranchSummary(
        _ summary: PullRequestSummary?,
        repositoryPath: String,
        branch: String,
        created: Bool = false,
    ) {
        let key = Self.branchKey(repositoryPath: repositoryPath, branch: branch)
        store.update { metadata in
            if let summary {
                metadata.keptMerges = metadata.keptMerges.filter { target, number in
                    target.repositoryPath != repositoryPath || target.branch != branch || number == summary.number
                }
                metadata.pullRequestCache[key] = Self.painted(summary, repositoryPath: repositoryPath, in: &metadata)
                if created {
                    // The branch can be pinned before GitHub's listing includes the new PR.
                    let listing = Self.listingKey(repositoryPath: repositoryPath, scope: .branch(branch))
                    let rows = metadata.pullRequestListsCache[listing]?.summaries ?? []
                    let updated = [summary] + rows.filter { $0.number != summary.number }
                    metadata.pullRequestListsCache[listing] = CachedPullRequestList(summaries: updated)
                }
                if summary.state != "OPEN" {
                    metadata.fetchedAt.removeValue(
                        forKey: Self.mergeRequestKey(repositoryPath: repositoryPath, branch: branch),
                    )
                }
            } else {
                metadata.pullRequestCache.removeValue(forKey: key)
            }
        }
    }

    /// Remembers a summary; local edits preserve any pending head refresh.
    func rememberSummary(repositoryPath: String, summary: PullRequestSummary, headRefreshed: Bool = true) {
        store.update { metadata in
            let key = Self.summaryKey(repositoryPath: repositoryPath, number: summary.number)
            metadata.enrichedSummaryCache[key] = CachedSummary(
                summary: Self.painted(summary, repositoryPath: repositoryPath, in: &metadata),
                requiresHeadRefresh: headRefreshed == false
                    && metadata.enrichedSummaryCache[key]?.requiresHeadRefresh == true,
            )
        }
    }
}
