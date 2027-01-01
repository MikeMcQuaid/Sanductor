import Foundation
import SanductorDomain

// MARK: - WorktreePush

/// The push a reader observed before asking Git for branch facts.
public struct WorktreePush: Codable, Equatable, Sendable {
    let path: String
    let commit: String
    var trackingRef: String?
    var staleTrackingHead: String?
    var forkOwner: String?
    var generation: UUID? = UUID()
    var number: Int?
    var pendingSince: Date?
    var supersedingHead: String?
    var isCurrent = true

    var expectedHead: String {
        supersedingHead ?? commit
    }

    func matches(_ row: PullRequestSummary, branch: String, repository: String?) -> Bool {
        guard row.headBranch == branch, row.state == "OPEN" else {
            return false
        }

        if let forkOwner {
            return row.headRepository?.split(separator: "/").first?.lowercased() == forkOwner.lowercased()
        }
        return row.isStackCandidate(in: repository, defaultBranch: nil)
    }
}

// MARK: - PullRequestStore

public extension PullRequestStore {
    /// Every pane reads the same branch identity and enriched PR.
    func summary(for worktree: Worktree) -> PullRequestSummary? {
        guard let known = branchSummary(repositoryPath: worktree.repositoryPath, branch: worktree.branch) else {
            return nil
        }

        return cachedSummary(repositoryPath: worktree.repositoryPath, number: known.number) ?? known
    }

    /// The commit still current in this worktree.
    func pushedTip(for worktree: Worktree) -> String? {
        currentPush(for: worktree)?.commit
    }

    /// A stack entry may also be checked out in a worktree of its own.
    func currentPush(for worktree: Worktree) -> WorktreePush? {
        let key = Self.branchKey(repositoryPath: worktree.repositoryPath, branch: worktree.branch)
        let metadata = store.load()
        guard let push = metadata.worktreePushes[key], push.isCurrent,
              push.path == worktree.path || metadata.cachedSidebar
                  .first(where: { $0.path == worktree.repositoryPath })?
                  .worktrees
                  .contains(where: { $0.path == worktree.path && $0.branch == worktree.branch }) == true
        else {
            return nil
        }

        return push
    }

    internal func pushedHead(repositoryPath: String, branch: String) -> String? {
        store.load().worktreePushes[Self.branchKey(repositoryPath: repositoryPath, branch: branch)]?.commit
    }

    /// Use the sidebar's existing ref read for all pushed branches, including hidden stack entries.
    internal func reconcile(repositoryPath: String, facts: [String: BranchFacts], previous: AppMetadata) {
        let prefix = repositoryPath + "#"
        for (key, push) in previous.worktreePushes where key.hasPrefix(prefix) {
            let branch = String(key.dropFirst(prefix.count))
            guard push.isCurrent || push.pendingSince != nil, let fact = facts[branch], let tip = fact.tip else {
                continue
            }

            let tracking = push.trackingRef.flatMap { facts[$0] }
            let remote = tracking?.isLocal == false ? tracking?.tip : nil
            let tracksBranch = push.trackingRef.map { fact.upstream == "refs/remotes/" + $0 } == true
            let fresh = remote == push.staleTrackingHead ? nil : remote
            let diverged = remote == nil && tracksBranch && (fact.aheadOfUpstream != 0 || fact.behindUpstream != 0)
            let moved = push.isCurrent && (tip != push.commit || diverged || (fresh != nil && fresh != push.commit))
            let caughtUp = fresh != nil && push.staleTrackingHead != nil
            let supersedes = push.pendingSince != nil && fresh != nil && fresh != push.expectedHead
            guard moved || caughtUp || supersedes else {
                continue
            }

            store.update { metadata in
                guard var current = metadata.worktreePushes[key], current.generation == push.generation else {
                    return
                }

                if moved {
                    current.isCurrent = false
                }
                if caughtUp {
                    current.staleTrackingHead = nil
                }
                // A fetch can see a collaborator's push before GitHub reports either head.
                if supersedes, current.pendingSince != nil, current.supersedingHead == push.supersedingHead {
                    current.supersedingHead = fresh
                }
                metadata.worktreePushes[key] = current
            }
        }
    }

    /// A reading started before a push must not undo it.
    func reconcile(_ worktree: Worktree, tip: String?, previouslyPushed: WorktreePush?) {
        guard let previouslyPushed, let tip, tip != previouslyPushed.commit else {
            return
        }

        let key = Self.branchKey(repositoryPath: worktree.repositoryPath, branch: worktree.branch)
        store.update { metadata in
            if metadata.worktreePushes[key]?.generation == previouslyPushed.generation {
                metadata.worktreePushes[key]?.isCurrent = false
            }
        }
    }

    /// Publish the whole push in one write, before any GitHub follow-up.
    func recordPush(
        in worktree: Worktree,
        tips: [String: String],
        destination: PushDestination = .origin,
        staleTrackingHeads: [String: String] = [:],
        pinDescriptionsByDefault: Bool = AppSettings.pinDescriptionsByDefault,
    ) {
        let repositoryPath = worktree.repositoryPath
        let push = Date()
        store.updateAfterPush { metadata in
            var tipsByNumber = [Int: String]()
            for (branch, tip) in tips {
                let key = Self.branchKey(repositoryPath: repositoryPath, branch: branch)
                let record = WorktreePush(
                    path: worktree.path,
                    commit: tip,
                    trackingRef: destination.remote + "/" + branch,
                    staleTrackingHead: staleTrackingHeads[branch] == tip ? nil : staleTrackingHeads[branch],
                    forkOwner: destination.forkOwner,
                    pendingSince: push,
                )
                metadata.worktreePushes[key] = record
                if let known = Self.pushedPR(repositoryPath, branch: branch, push: record, in: metadata) {
                    if pinDescriptionsByDefault {
                        Self.pinBeforePush(known, in: worktree, metadata: &metadata)
                    }
                    Self.bind(known.awaitingChecks(at: push, head: tip), repositoryPath: repositoryPath, in: &metadata)
                    tipsByNumber[known.number] = tip
                }
            }
            let prefix = "list#" + repositoryPath + "#"
            for (key, listing) in metadata.pullRequestListsCache where key.hasPrefix(prefix) {
                metadata.pullRequestListsCache[key]?.summaries = listing.summaries.map { row in
                    tipsByNumber[row.number].map { row.awaitingChecks(at: push, head: $0) } ?? row
                }
            }
        }
    }

    /// A stack push may include a PR whose form has never been opened.
    private static func pinBeforePush(
        _ summary: PullRequestSummary, in worktree: Worktree, metadata: inout AppMetadata,
    ) {
        var state = metadata.automation(repositoryPath: worktree.repositoryPath, summary: summary)
        guard state.descriptionPinOverridden == false, state.pinnedDescription == nil else {
            return
        }

        state.pinnedDescription = PinnedDescription(worktreePath: worktree.path, head: summary.headCommit)
        metadata.pullRequestAutomation[PullRequestAutomation.key(for: summary.url)] = state
    }

    private static func bind(_ summary: PullRequestSummary, repositoryPath: String, in metadata: inout AppMetadata) {
        let branch = branchKey(repositoryPath: repositoryPath, branch: summary.headBranch)
        metadata.worktreePushes[branch]?.number = summary.number
        metadata.pullRequestCache[branch] = summary
        let key = summaryKey(repositoryPath: repositoryPath, number: summary.number)
        guard let cached = metadata.enrichedSummaryCache[key] else {
            return
        }

        if let since = summary.pendingPushAt {
            metadata.enrichedSummaryCache[key] = CachedSummary(
                summary: cached.summary.awaitingChecks(at: since, head: summary.headCommit),
                savedAt: cached.savedAt,
                requiresHeadRefresh: cached.requiresHeadRefresh,
            )
        } else if cached.summary.headCommit != summary.headCommit {
            metadata.enrichedSummaryCache.removeValue(forKey: key)
            metadata.fetchedAt.removeValue(forKey: key)
        }
    }

    private static func pushedPR(
        _ path: String, branch: String, push: WorktreePush, in metadata: AppMetadata,
    ) -> PullRequestSummary? {
        let repository = metadata.cachedSidebar.first { $0.path == path }?.fullName
        let key = branchKey(repositoryPath: path, branch: branch)
        if let cached = metadata.pullRequestCache[key], push.matches(cached, branch: branch, repository: repository) {
            return cached
        }
        for scope in [GitHubClient.ListScope.branch(branch), .mine, .open] {
            let rows = metadata.pullRequestListsCache[listingKey(repositoryPath: path, scope: scope)]?.summaries ?? []
            if let match = rows.first(where: { row in
                (scope == .branch(branch) || row.headRepository != nil)
                    && push.matches(row, branch: branch, repository: repository)
            }) {
                return match
            }
        }
        return nil
    }

    /// Stack entries without a checkout have no sidebar row to refresh their checks.
    func pushedChecksDue(
        repositoryPath: String, excluding branches: Set<String>, interval: (PullRequestSummary) -> TimeInterval,
    ) -> [PullRequestSummary] {
        let metadata = store.load()
        let prefix = repositoryPath + "#"
        return metadata.worktreePushes.compactMap { key, push in
            guard key.hasPrefix(prefix), let known = metadata.pullRequestCache[key],
                  push.number == known.number, branches.contains(known.headBranch) == false
            else {
                return nil
            }

            let summaryKey = Self.summaryKey(repositoryPath: repositoryPath, number: known.number)
            let summary = metadata.enrichedSummaryCache[summaryKey]?.summary ?? known
            guard summary.state == "OPEN", summary.pendingPushAt != nil || summary.checks == "PENDING",
                  Date().timeIntervalSince(push.pendingSince ?? .distantPast) >= Self.minimumInterval,
                  due("retry#" + summaryKey, interval: Self.minimumInterval),
                  due(
                      summaryKey,
                      interval: push.pendingSince == nil ? interval(summary) : Self.minimumInterval,
                      floor: Self.inFlightFloor,
                  )
            else {
                return nil
            }

            return summary
        }
    }

    /// A failed background read must not make a cached answer look fresh.
    func deferStackChecks(repositoryPath: String, number: Int) {
        let key = Self.summaryKey(repositoryPath: repositoryPath, number: number)
        store.update { $0.fetchedAt["retry#" + key] = Date() }
    }

    /// A pin can use the observed ref while GitHub still reports an older head.
    func pendingHead(for worktree: Worktree) -> String? {
        pendingPush(repositoryPath: worktree.repositoryPath, branch: worktree.branch)?.expectedHead
    }

    /// A push may reach the remote before its first PR is discoverable.
    func pendingPushAt(repositoryPath: String, branch: String) -> Date? {
        pendingPush(repositoryPath: repositoryPath, branch: branch)?.pendingSince
    }

    private func pendingPush(repositoryPath: String, branch: String) -> WorktreePush? {
        let key = Self.branchKey(repositoryPath: repositoryPath, branch: branch)
        guard let push = store.load().worktreePushes[key], let since = push.pendingSince,
              Date().timeIntervalSince(since) <= Self.pendingPatience
        else {
            return nil
        }

        return push
    }

    // MARK: Internal

    /// A re-cached pending row is not confirmation that GitHub saw the commit.
    internal static func painted(_ summary: PullRequestSummary, repositoryPath: String, in metadata: inout AppMetadata)
        -> PullRequestSummary
    {
        let key = Self.branchKey(repositoryPath: repositoryPath, branch: summary.headBranch)
        guard let push = metadata.worktreePushes[key], let since = push.pendingSince,
              summary.state == "OPEN"
        else {
            return summary
        }

        if let number = push.number {
            guard number == summary.number else {
                return summary
            }
        } else {
            let repository = metadata.cachedSidebar.first { $0.path == repositoryPath }?.fullName
            guard summary.headRepository != nil,
                  push.matches(summary, branch: summary.headBranch, repository: repository)
            else {
                return summary
            }
        }

        let displayed: PullRequestSummary
        if (summary.pendingPushAt == nil && summary.headCommit == push.expectedHead)
            || Date().timeIntervalSince(since) > Self.pendingPatience
        {
            metadata.worktreePushes[key]?.pendingSince = nil
            displayed = summary
        } else {
            displayed = summary.awaitingChecks(at: since, head: push.expectedHead)
        }
        if push.number == nil {
            bind(displayed, repositoryPath: repositoryPath, in: &metadata)
        }
        return displayed
    }

    internal static func painted(
        _ summaries: [PullRequestSummary],
        repositoryPath: String,
        in metadata: inout AppMetadata,
    ) -> [PullRequestSummary] {
        summaries.map { painted($0, repositoryPath: repositoryPath, in: &metadata) }
    }

    private static let pendingPatience: TimeInterval = 900
}
