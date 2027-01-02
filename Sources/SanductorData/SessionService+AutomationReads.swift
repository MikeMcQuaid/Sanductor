import SanductorDomain

extension SessionService {
    /// Reconciles only marked conversations for the pushed branches or the PR being refreshed.
    @preconcurrency
    public func resolveMarkedReviews(
        repositoryPath: String,
        branches: Set<String>,
        number: Int?,
        confirmingPush: Bool,
        changed: @Sendable () async -> Void,
    ) async throws {
        let driver = automationDriver(groups: [])
        guard number != nil || branches.isEmpty == false else {
            return
        }

        if confirmingPush {
            await refreshPinnedDescriptions(repositoryPath: repositoryPath, branches: branches)
        }
        let marked = markedReviews(repositoryPath: repositoryPath, branches: branches, number: number)
        guard marked.isEmpty == false else {
            return
        }

        let previousThreads = store.load().threadsCache
        var heads = [String: String]()
        for branch in branches where confirmingPush {
            heads[branch] = pullRequests.pushedHead(repositoryPath: repositoryPath, branch: branch)
        }
        let failures = await withTaskGroup(of: String?.self) { group in
            for (key, state) in marked {
                let context = AutofixContext(
                    key: key, store: store, driver: driver, pushedHeads: heads,
                )
                group.addTask {
                    do {
                        try await autofixCoordinator.confirmResolutions(
                            state: state, context: context, branches: branches, confirmingPush: confirmingPush,
                        )
                        return nil
                    } catch {
                        return "#" + String(state.number) + ": " + error.localizedDescription
                    }
                }
            }
            var failures = [String]()
            for await case let failure? in group {
                failures.append(failure)
            }
            return failures
        }
        let current = store.load()
        if marked.contains(where: { key, state in
            let threadsKey = AppMetadata.threadsKey(repositoryPath: repositoryPath, number: state.number)
            return current.pullRequestAutomation[key]?.resolutions != state.resolutions
                || current.threadsCache[threadsKey] != previousThreads[threadsKey]
        }) {
            await changed()
        }
        if failures.isEmpty == false {
            let outcome = (confirmingPush ? "Git push succeeded. " : "") + "Review resolution incomplete. "
            throw SessionServiceError(outcome + failures.sorted().joined(separator: "\n"))
        }
    }

    private func markedReviews(
        repositoryPath: String, branches: Set<String>, number: Int?,
    ) -> [String: PullRequestAutomation] {
        store.load().pullRequestAutomation.filter { _, state in
            guard state.repositoryPath == repositoryPath, state.localWorktreePath == nil,
                  state.resolutions.isEmpty == false, number == nil || number == state.number
            else {
                return false
            }

            let cached = pullRequests.cachedSummary(repositoryPath: repositoryPath, number: state.number)
            return branches.isEmpty || cached?.headBranch.isEmpty != false
                || cached.map { branches.contains($0.headBranch) } == true
        }
    }

    func automationSummary(_ state: PullRequestAutomation, fresh: Bool) async throws -> PullRequestSummary? {
        if state.localWorktreePath != nil {
            return await localAutofixSummary(state)
        }
        if fresh {
            var summary = try await github.pullRequestSummary(
                repositoryPath: state.repositoryPath,
                number: state.number,
                requiredChecks: pullRequests.requiredChecksReader(repositoryPath: state.repositoryPath),
            )
            let cached = pullRequests.cachedSummary(repositoryPath: state.repositoryPath, number: state.number)
            if state.autofixCI, summary?.state == "OPEN", let head = summary?.headCommit,
               store.load().mergeQueueCapability[state.repositoryPath] != false || cached?.history?.queueRemoval != nil
            {
                summary?.history = try? await github.stateHistory(
                    repositoryPath: state.repositoryPath, number: state.number, head: head,
                )
            }
            return summary
        }
        return try await pullRequests.summary(repositoryPath: state.repositoryPath, number: state.number)
    }

    func automationThreads(_ state: PullRequestAutomation, fresh: Bool) async throws -> [ReviewThread] {
        if fresh {
            return try await github.reviewThreads(repositoryPath: state.repositoryPath, number: state.number)
        }
        let conversation = try await pullRequests.conversation(
            repositoryPath: state.repositoryPath, number: state.number, seededBody: "",
        )
        guard conversation.graphQLFailure == nil else {
            throw SessionServiceError("Waiting for GitHub review threads")
        }

        return conversation.threads
    }

    func automationReviewComments(_ state: PullRequestAutomation, fresh: Bool) async throws -> [ReviewComment] {
        if fresh {
            return try await github.reviewComments(repositoryPath: state.repositoryPath, number: state.number)
        }
        return try await pullRequests.conversation(
            repositoryPath: state.repositoryPath, number: state.number, seededBody: "",
        )
        .events
    }

    func automationWriters(_ state: PullRequestAutomation, authors: Set<String>, fresh: Bool) async -> Set<String> {
        var verified = Set<String>()
        for author in authors where await github.hasWriteAccess(
            login: author, repositoryPath: state.repositoryPath, fresh: fresh,
        ) {
            verified.insert(author)
        }
        return verified
    }

    static func automationTarget(
        _ state: PullRequestAutomation,
        summary: PullRequestSummary,
        groups: [RepositoryGroup],
    ) -> AutofixDriver.Target? {
        guard let item = automationItem(state, headBranch: summary.headBranch, groups: groups),
              let session = item.session, session.status == .running, session.agent != nil,
              session.paneID != nil
        else {
            return nil
        }

        return AutofixDriver.Target(
            worktree: item.worktree,
            session: session,
            allowsUncommitted: state.attempt == nil,
        )
    }

    /// The worktree a loop's fixes belong in, whether or not an agent
    /// runs there. A local loop knows its path rather than its branch.
    public static func automationItem(
        _ state: PullRequestAutomation, headBranch: String?, groups: [RepositoryGroup],
    ) -> WorktreeItem? {
        guard headBranch != nil || state.localWorktreePath != nil,
              let group = groups.first(where: { $0.repository.path == state.repositoryPath }),
              let defaultBranch = group.defaultBranch
        else {
            return nil
        }

        return group.items.first { item in
            item.worktree.branch != defaultBranch && item.worktree.isHostDirectory == false
                && (headBranch == nil || item.worktree.branch == headBranch)
                && (state.localWorktreePath == nil || item.worktree.path == state.localWorktreePath)
        }
    }
}
