import Foundation
import SanductorDomain

public extension SessionService {
    /// Coalesces automation beside the dashboard refresh, including herdr state changes.
    func refreshPullRequestAutomation(
        groups: [RepositoryGroup], changed: (@Sendable () async -> Void)? = nil,
    ) async -> Bool {
        await feedbackCollector.start("autofix") {
            var driver = automationDriver(groups: groups)
            driver.feedbackChanged = changed
            await autofixCoordinator.refresh(store: store, driver: driver)
        }
        await refreshPinnedDescriptions()
        await feedbackCollector.start("prompt-cleanup", minimumInterval: RefreshCadence.promptCleanupSeconds) {
            await cleanPromptFiles()
        }
        return await autofixCoordinator.hasChanges(store: store)
    }

    // MARK: Internal

    internal func automationDriver(groups: [RepositoryGroup]) -> AutofixDriver {
        AutofixDriver(
            summary: { state, fresh in try await automationSummary(state, fresh: fresh) },
            threads: { state, fresh in try await automationThreads(state, fresh: fresh) },
            resolutionThreads: github.resolutionThreads,
            writers: { state, authors, fresh in await automationWriters(state, authors: authors, fresh: fresh) },
            localReview: { state in
                guard let path = state.localWorktreePath ?? state.feedbackWorktreePath,
                      let review = store.load().localReviews[path],
                      review.reviewer == (state.reviewer ?? localReviewer(worktreePath: path)),
                      try await localReviewRevision(worktreePath: path) == review.revision
                else {
                    return nil
                }

                return review
            },
            target: { state, summary in Self.automationTarget(state, summary: summary, groups: groups) },
            head: { target in await git.commitHash(of: "HEAD", worktreePath: target.worktree.path) },
            sameTree: { path, original, current in
                await git.sameTree(original, current, worktreePath: path)
            },
            revision: { target in try await localReviewRevision(worktreePath: target.worktree.path) },
            isDirty: { target in await git.isDirty(worktreePath: target.worktree.path) },
            collect: { state, target, wait in
                try await collectLocalFeedback(state, worktree: target.worktree, wait: wait)
            },
            reviewComments: { state, fresh in try await automationReviewComments(state, fresh: fresh) },
            conflictBase: { target, summary in try await autofixConflictBase(target: target, summary: summary) },
            containsHead: { target, head in
                await git.isAncestor(head, of: "HEAD", worktreePath: target.worktree.path)
            },
            containsFix: { state, commit, head in
                if await git.isAncestor(commit, of: head, worktreePath: state.repositoryPath) {
                    return true
                }
                return await git.sameTree(commit, head, worktreePath: state.repositoryPath)
            },
            waitReason: { target, head in await automationWaitReason(target: target, head: head) },
            includesOptionalChecks: { state in includesOptionalChecks(state) },
            prepare: { state, summary, candidate in
                await github.autofixPrompt(candidate, summary: summary, repositoryPath: state.repositoryPath)
            },
            deliver: { attempt, text in try await deliverAutofix(attempt, text: text) },
            result: { attempt in try readAutofixResult(attempt) },
            resolve: { state, threadID in
                try await github.setThreadResolved(
                    repositoryPath: state.repositoryPath, threadID: threadID, resolved: true,
                )
                pullRequests.invalidate(repositoryPath: state.repositoryPath, number: state.number)
            },
        )
    }

    internal func automationWaitReason(target: AutofixDriver.Target, head: String) async -> String? {
        guard await git.currentBranch(worktreePath: target.worktree.path) == target.worktree.branch else {
            return "Check out " + target.worktree.branch + " before autofixing"
        }
        guard await git.commitHash(of: "HEAD", worktreePath: target.worktree.path) == head else {
            return "Waiting: the local commit changed or could not be read"
        }

        if target.allowsUncommitted == false, await git.isDirty(worktreePath: target.worktree.path) {
            return "Waiting for a clean worktree before accepting the fix"
        }
        guard let pane = try? await herdr.panes().first(where: { $0.paneID == target.session.paneID }) else {
            return "Waiting: the agent session could not be found"
        }
        guard pane.sessionName == target.session.name, pane.isFinished == false else {
            return "Waiting: the original agent session is no longer running"
        }

        switch pane.activity {
        case .done,
             .idle:
            return nil

        case .working:
            return target.allowsWorking ? nil
                : "Your agent is working on something else. Autofix will wait until it finishes."

        case .blocked:
            return "Waiting for you to answer the agent"

        case nil:
            return "Waiting for the agent's activity to be known"
        }
    }

    internal func deliverAutofix(_ attempt: AutofixAttempt, text: String) async throws {
        try requireSandboxWorkspace(attempt.worktreePath)
        let local = attempt.sources.subtracting([.localReview, .existingWork]).isEmpty
        let brief: String =
            if attempt.commitRequestedHead != nil {
                BuiltInPrompt.commit.text()
            } else if attempt.rebase != nil {
                ""
            } else {
                (local ? BuiltInPrompt.localFix : .remoteFix).text()
            }
        let prompt = try await preparePrompt(brief) { autofixPrompt(attempt, brief: $0, text: text) }
        try FileManager.default.createDirectory(atPath: paths.promptsDirectory, withIntermediateDirectories: true)
        try PromptPayload.track(autofixResultPath(attempt), store: store, attempt: attempt)
        try await herdr.sendAutofix(
            PromptPayload.prepare(prompt, paths: paths, store: store, attempt: attempt),
            sessionName: attempt.sessionName,
            paneID: attempt.paneID,
            allowWorking: attempt.rebase == nil && attempt.commitRequestedHead == nil
                && attempt.sources.subtracting([.localReview, .existingWork]).isEmpty == false,
        )
    }

    private func autofixPrompt(_ attempt: AutofixAttempt, brief: String, text: String) -> String {
        let instruction =
            if let head = attempt.commitRequestedHead {
                BuiltInPrompt.commitOpening.render(["branch": attempt.branch, "head": head, "brief": brief])
            } else if let rebase = attempt.rebase {
                rebase.prompt(branch: attempt.branch, head: attempt.head)
            } else {
                BuiltInPrompt.fixOpening.render(["branch": attempt.branch, "head": attempt.head, "brief": brief])
            }
        return BuiltInPrompt.result.render([
            "instruction": instruction, "result_file": autofixResultPath(attempt), "attempt_id": attempt.id,
            "head": attempt.head, "thread_ids": attempt.threads.keys.sorted().joined(separator: ", "),
            "guidance": BuiltInPrompt.guidance.text(), "findings": text,
        ])
    }

    internal func autofixResultPath(_ attempt: AutofixAttempt) -> String {
        paths.promptsDirectory + "/autofix-" + attempt.id + ".json"
    }

    internal func readAutofixResult(_ attempt: AutofixAttempt) throws -> AutofixResult? {
        try AutofixResult.read(path: autofixResultPath(attempt))
    }
}
