extension AutofixCoordinator {
    func finish(
        _ attempt: AutofixAttempt,
        target: AutofixDriver.Target,
        context: AutofixContext,
    ) async throws {
        let key = context.key
        let store = context.store
        guard target.matches(attempt), target.session.status == .running else {
            return
        }

        if target.session.activity == .working, attempt.hasObservedTurn != true {
            store.update { value in
                if value.pullRequestAutomation[key]?.attempt?.id == attempt.id {
                    value.pullRequestAutomation[key]?.attempt?.hasObservedTurn = true
                }
            }
        }
        guard [.done, .idle].contains(target.session.activity),
              let result = try await completedResult(attempt, target: target, context: context),
              await ready(target, head: result.commit, context: context),
              let state = store.load().pullRequestAutomation[key], state.attempt?.id == attempt.id,
              try await completeRebase(attempt, result: result, target: target, context: context),
              try await markAddressed(attempt, result: result, context: context)
        else {
            return
        }

        try store.updatePersisting { metadata in
            guard metadata.pullRequestAutomation[key]?.attempt?.id == attempt.id else {
                return
            }

            metadata.pullRequestAutomation[key]?.preparingExistingWork = false
            if attempt.sources.contains(.localReview), result.commit == attempt.head {
                metadata.pullRequestAutomation[key]?.localRounds?.isComplete = true
            }
            metadata.pullRequestAutomation[key]?.attempt = nil
            metadata.pullRequestAutomation[key]?.pending = ""
            metadata.pullRequestAutomation[key]?.lastResult = result.commit == attempt.head
                ? "Autofix finished on the current local commit" : "Autofix changes committed locally"
            if metadata.pullRequestAutomation[key]?.hasRemoteSources == false,
               metadata.pullRequestAutomation[key]?.isLocalStage == false
            {
                metadata.pullRequestAutomation[key]?.isAutomatic = false
                metadata.pullRequestAutomation[key]?.loopResult = .finished
            }
        }
    }

    func markAddressed(_ attempt: AutofixAttempt, result: AutofixResult, context: AutofixContext) async throws -> Bool {
        let key = context.key
        try applyLocalResult(attempt, result: result, context: context)
        guard let state = context.store.load().pullRequestAutomation[key], state.attempt?.id == attempt.id else {
            return false
        }

        let remoteIDs = result.addressedThreadIDs.subtracting(attempt.localThreadIDs).filter { id in
            state.resolutions[id]?.autofixAttemptID != nil
        }
        guard remoteIDs.isEmpty == false else {
            return true
        }
        guard let fresh = try await context.driver.summary(state, true), state.matches(fresh),
              fresh.state == "OPEN", let markedHead = fresh.headCommit
        else {
            return false
        }

        let threads = try await context.driver.resolutionThreads(state, remoteIDs)
        guard try await context.driver.summary(state, true)?.headCommit == markedHead else {
            return false
        }

        var waitingForThreads = false
        try context.store.updatePersisting { metadata in
            guard metadata.pullRequestAutomation[key]?.attempt?.id == attempt.id else {
                return
            }

            for id in remoteIDs {
                guard let mark = attempt.threads[id],
                      let pending = metadata.pullRequestAutomation[key]?.resolutions[id],
                      pending.autofixAttemptID != nil, pending.requested == false, pending.commentID == mark.commentID
                else {
                    continue
                }
                guard let thread = threads[id], thread.isComplete else {
                    waitingForThreads = true
                    continue
                }
                guard thread.isResolved == false, thread.latestCommentID == mark.commentID else {
                    continue
                }

                metadata.pullRequestAutomation[key]?.resolutions[id] = PendingThreadResolution(
                    head: markedHead == result.commit ? attempt.remoteHead : markedHead,
                    commentID: mark.commentID,
                    fixCommit: result.commit,
                )
            }
            if waitingForThreads {
                metadata.pullRequestAutomation[key]?.pending = "Waiting for GitHub to return marked review threads"
            }
        }
        return waitingForThreads == false
    }

    /// A push may publish the completed fix before the dashboard observes the agent finish.
    func acceptPublishedResult(
        _ state: PullRequestAutomation, branch: String, head: String, context: AutofixContext,
    ) async throws {
        guard let attempt = state.attempt, attempt.branch == branch, attempt.remoteHead != head,
              state.resolutions.values.contains(where: { $0.autofixAttemptID != nil }),
              let result = try? await context.driver.result(attempt),
              result.attemptID == attempt.id, result.head == attempt.head, result.commit != attempt.head,
              result.commit != attempt.commitRequestedHead,
              result.commit.wholeMatch(of: /[0-9a-f]{40}(?:[0-9a-f]{24})?/) != nil,
              await context.driver.sameTree(state.repositoryPath, result.commit, head)
        else {
            return
        }

        try context.store.updatePersisting { metadata in
            guard var current = metadata.pullRequestAutomation[context.key], current.attempt?.id == attempt.id else {
                return
            }

            for (id, mark) in current.resolutions where mark.autofixAttemptID != nil && mark.requested == false
                && attempt.threads[id]?.commentID == mark.commentID
            {
                current.resolutions[id] = result.addressedThreadIDs.contains(id)
                    ? PendingThreadResolution(head: mark.head, commentID: mark.commentID, fixCommit: head) : nil
            }
            metadata.pullRequestAutomation[context.key] = current
        }
    }

    private func applyLocalResult(_ attempt: AutofixAttempt, result: AutofixResult, context: AutofixContext) throws {
        let key = context.key
        try context.store.updatePersisting { metadata in
            guard metadata.pullRequestAutomation[key]?.attempt?.id == attempt.id else {
                return
            }

            for (id, mark) in attempt.threads where result.addressedThreadIDs.contains(id) == false {
                if let pending = metadata.pullRequestAutomation[key]?.resolutions[id],
                   pending.autofixAttemptID != nil, pending.commentID == mark.commentID
                {
                    metadata.pullRequestAutomation[key]?.resolutions[id] = nil
                }
            }

            guard attempt.sources.contains(.localReview),
                  var review = metadata.localReviews[attempt.worktreePath],
                  attempt.localThreadIDs.allSatisfy({ id in
                      attempt.threads[id]?.commentID == (review.runID ?? review.revision)
                  })
            else {
                return
            }

            for index in review.threads.indices where result.addressedThreadIDs.contains(review.threads[index].id) {
                review.threads[index].isResolved = true
            }
            metadata.localReviews[attempt.worktreePath] = review
            if let captured = metadata.pullRequestAutomation[key]?.collection?.review,
               (captured.runID ?? captured.revision) == (review.runID ?? review.revision)
            {
                metadata.pullRequestAutomation[key]?.collection?.review = review
            }
        }
    }
}
