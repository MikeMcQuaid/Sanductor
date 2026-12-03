import Foundation
import SanductorDomain

extension AppMetadata {
    /// Rebuildable answers for checkouts and branches no longer listed have no reader.
    mutating func discardUnusedCaches(now: Date = .now) {
        let repositories = Set(cachedSidebar.map(\.path))
        let paths = Set(cachedSidebar.flatMap(\.worktrees).map(\.path)).union(repositories)
        var branches = Set<String>()
        for repository in cachedSidebar {
            let visible = repository.worktrees.flatMap { [$0.branch] + $0.stackBranches }
            for branch in (repository.localBranches ?? []) + visible {
                branches.insert(PullRequestStore.branchKey(repositoryPath: repository.path, branch: branch))
            }
        }
        pullRequestCache = pullRequestCache.filter { branches.contains($0.key) }
        pendingChecks = pendingChecks.filter { entry in
            fetchedAt[PullRequestStore.pendingKey(entry.key)].map { pushed in
                now.timeIntervalSince(pushed) <= PullRequestStore.pendingPatience
            } == true
        }
        pendingSince = pendingSince.filter { enrichedSummaryCache[$0.key] != nil }
        requiredChecksCache = requiredChecksCache.filter { fetchedAt[$0.key] != nil }
        labelsCache = labelsCache.filter { repositories.contains($0.key) }
        directPushCapability = directPushCapability.filter { repositories.contains($0.key) }
        mergeQueueCapability = mergeQueueCapability.filter { repositories.contains($0.key) }
        queuedCache = queuedCache.filter { repositories.contains($0.key) }
        openIssuesCache = openIssuesCache.filter { repositories.contains($0.key) }
        openPullRequestsCache = openPullRequestsCache.filter { repositories.contains($0.key) }
        let owners = Set(organisations)
        ownerRepositories = ownerRepositories.filter { owners.contains($0.key) }
        stackFacts = stackFacts.filter { paths.contains($0.key) }
        let recent = now.addingTimeInterval(-RefreshCadence.conversationMaintenanceSeconds)
        conversationBackupAt = conversationBackupAt.filter { $0.value > recent }
        gitFetchedAt = gitFetchedAt.filter { $0.value > recent }
    }
}
