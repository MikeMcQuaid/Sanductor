import SanductorDomain

extension AutofixCoordinator {
    func gatherRemote(
        _ state: PullRequestAutomation,
        summary: PullRequestSummary,
        target: AutofixDriver.Target,
        context: AutofixContext,
    ) async throws -> Bool {
        guard state.isAutomatic, state.hasRemoteSources, state.attempt?.rebase == nil,
              state.attempt.map(target.matches) != false,
              summary.mergeable != "CONFLICTING", let remoteHead = summary.headCommit,
              let head = await context.driver.head(target)
        else {
            return false
        }

        if head != remoteHead,
           await state.acceptsFeedback(
               from: remoteHead, contains: { await context.driver.containsHead(target, $0) },
           ) == false
        {
            return false
        }
        var selection = state
        selection.autofixLocalReviews = false
        guard let feedback = try await candidate(
            state: selection, summary: summary, head: head, fresh: false, driver: context.driver,
        ) else {
            return false
        }

        var receiving = target
        receiving.allowsWorking = true
        receiving.allowsUncommitted = true
        try await withPreparingFeedback(feedback, context: context) {
            guard await ready(receiving, head: head, context: context) else {
                return
            }

            var combined = feedback
            if state.attempt == nil, state.isLocalStage, target.session.activity != .working {
                let collection = state.isPreparingExistingWork ? state.collection
                    : try await context.driver.collect(state, target, false)
                if state.isPreparingExistingWork
                    || (collection?.isPending == false && collection?.failure == nil && collection?.review != nil)
                {
                    selection.autofixLocalReviews = true
                    selection.feedbackWorktreePath = target.worktree.path
                    if let current = try await candidate(
                        state: selection, summary: summary, head: head, fresh: false, driver: context.driver,
                    ) {
                        try await updatePreparingThreads(from: feedback, to: current, context: context)
                        combined = current
                    }
                }
            }
            try await prepareAndDeliver(
                combined, capture: (summary, head), target: receiving, context: context, committing: false,
            )
        }
        return true
    }

    private func updatePreparingThreads(
        from initial: AutofixCandidate, to current: AutofixCandidate, context: AutofixContext,
    ) async throws {
        let previousIDs = initial.remoteThreadIDs
        let currentIDs = current.remoteThreadIDs
        guard previousIDs != currentIDs else {
            return
        }

        try context.store.updatePersisting { value in
            guard let prepared = value.pullRequestAutomation[context.key]?.preparingThreadIDs else {
                return
            }

            let cancelled = previousIDs.subtracting(prepared)
            value.pullRequestAutomation[context.key]?.preparingThreadIDs = currentIDs.subtracting(cancelled)
        }
        await context.driver.feedbackChanged?()
    }
}
