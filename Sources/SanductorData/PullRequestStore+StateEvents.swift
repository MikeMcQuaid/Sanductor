import SanductorDomain

extension PullRequestStore {
    /// Event history changes only when the PR or its queue membership
    /// does, and its timestamp outlives the view and app.
    func withStateChange(
        _ summary: PullRequestSummary,
        previous: PullRequestSummary?,
        repositoryPath: String,
    ) async -> PullRequestSummary {
        let metadata = store.load()
        var dated = summary
        dated.isQueued = summary.state == "OPEN"
            && (metadata.queuedCache[repositoryPath]?.contains(summary.number) ?? summary.isQueued)
        guard summary.state == "OPEN", summary.updatedAt != nil else {
            return dated
        }

        // A PR can enter and leave the queue between two membership reads.
        if metadata.mergeQueueCapability[repositoryPath] != true, let previous, previous.updatedAt == summary.updatedAt,
           previous.state == summary.state, previous.isDraft == summary.isDraft,
           previous.isQueued == dated.isQueued, previous.history?.queueRemoval == nil, previous.history != nil
        {
            dated.history = previous.history
        } else {
            let automation = metadata.pullRequestAutomation[PullRequestAutomation.key(for: summary.url)]
            dated.history = await (try? github.stateHistory(
                repositoryPath: repositoryPath,
                number: summary.number,
                head: automation?.autofixCI == true ? summary.headCommit : nil,
            )) ?? previous?.history
        }
        dated.stateChangedAt = [
            dated.history?.changedAt, summary.stateChangedAt, previous?.stateChangedAt, previous?.pendingPushAt,
        ]
        .compactMap(\.self)
        .max()
        return dated
    }
}
