import SanductorDomain

public extension PullRequestStore {
    /// Saves preferences before the dashboard can act on them.
    func updateAutomation(
        repositoryPath: String,
        summary: PullRequestSummary,
        change: (inout PullRequestAutomation) -> Void,
    ) throws {
        let key = PullRequestAutomation.key(for: summary.url)
        try store.updatePersisting { metadata in
            var state = metadata.automation(repositoryPath: repositoryPath, summary: summary)
            let previous = state
            change(&state)
            if state.reviewBot != previous.reviewBot {
                var defaults = metadata.repositoryFeedbackDefaults[repositoryPath] ?? RepositoryFeedbackDefaults()
                defaults.reviewBot = state.reviewBot
                metadata.repositoryFeedbackDefaults[repositoryPath] = defaults
            }
            metadata.pullRequestAutomation[key] = state
        }
    }

    /// Records the displayed conversation locally; resolution verifies GitHub after a push.
    func toggleResolveOnPush(repositoryPath: String, summary: PullRequestSummary, thread: ReviewThread) async throws {
        let threadID = thread.resolveID
        let key = PullRequestAutomation.key(for: summary.url)
        if store.load().pullRequestAutomation[key]?.preparingThreadIDs?.contains(threadID) == true {
            try store.updatePersisting { value in
                value.pullRequestAutomation[key]?.preparingThreadIDs?.remove(threadID)
                value.pullRequestAutomation[key]?.resolutions[threadID] = nil
            }
            return
        }
        if let mark = store.load().pullRequestAutomation[key]?.resolutions[threadID] {
            PendingThreadResolution.log("Cancel clicked, marked head " + mark.head, url: summary.url, thread: threadID)
            try store.updatePersisting { metadata in
                if metadata.pullRequestAutomation[key]?.resolutions[threadID] == mark {
                    metadata.pullRequestAutomation[key]?.resolutions[threadID] = nil
                }
            }
            return
        }
        PendingThreadResolution.log(
            "Mark clicked, displayed head " + (summary.headCommit ?? "unknown"), url: summary.url, thread: threadID,
        )
        try await markResolveOnPush(repositoryPath: repositoryPath, summary: summary, thread: thread)
    }

    /// Marks a thread without cancelling or replacing an existing mark from any checkout.
    func markResolveOnPush(repositoryPath: String, summary: PullRequestSummary, thread: ReviewThread) async throws {
        let threadID = thread.resolveID
        guard pendingResolution(pullRequestURL: summary.url, threadID: threadID) == false else {
            return
        }

        let fresh = try await summaryForResolution(repositoryPath: repositoryPath, summary: summary)
        guard fresh.state == "OPEN" else {
            throw SessionServiceError("The pull request is closed. Its conversations cannot be marked Resolve on push.")
        }
        guard let head = fresh.headCommit, head.isEmpty == false,
              threadID.isEmpty == false, thread.isResolved == false, let latest = thread.comments.last?.id,
              latest.isEmpty == false
        else {
            throw SessionServiceError("The pull request is still loading. Try marking this conversation again shortly.")
        }

        try updateAutomation(repositoryPath: repositoryPath, summary: fresh) { state in
            if state.resolutions[threadID] == nil {
                state.resolutions[threadID] = PendingThreadResolution(head: head, commentID: latest)
                PendingThreadResolution.log(
                    "Marking at " + head + ", comment " + latest, url: fresh.url, thread: threadID,
                )
            }
        }
    }

    /// Whether this thread has a cancellable mark, including a claimed request.
    func pendingResolution(pullRequestURL: String, threadID: String) -> Bool {
        resolutionStatus(pullRequestURL: pullRequestURL, threadID: threadID) != nil
    }

    /// The current mark or claim shown beside an open conversation in both review panes.
    func resolutionStatus(pullRequestURL: String, threadID: String) -> String? {
        let state = store.load().pullRequestAutomation[PullRequestAutomation.key(for: pullRequestURL)]
        if let mark = state?.resolutions[threadID] {
            if mark.requested {
                return "Resolution unconfirmed"
            }
            return mark.autofixAttemptID == nil || mark.fixCommit != nil ? "Marked for resolution" : "Awaiting Autofix"
        }
        return state?.preparingThreadIDs?.contains(threadID) == true ? "Awaiting Autofix" : nil
    }
}

extension AppMetadata {
    func automation(repositoryPath: String, summary: PullRequestSummary) -> PullRequestAutomation {
        pullRequestAutomation[PullRequestAutomation.key(for: summary.url)]
            ?? PullRequestAutomation(repositoryPath: repositoryPath, number: summary.number, url: summary.url)
            .applying(repositoryFeedbackDefaults[repositoryPath])
    }
}
