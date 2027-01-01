import Foundation
import SanductorDomain

extension AutofixCoordinator {
    struct ResolutionCheck {
        // MARK: Lifecycle

        init?(head: String, marks: [String: PendingThreadResolution], threads: [String: ReviewThreadStatus]) {
            guard marks.count == threads.count, threads.values.allSatisfy(\.isComplete) else {
                return nil
            }

            self.head = head
            self.marks = marks
        }

        // MARK: Internal

        let head: String
        let marks: [String: PendingThreadResolution]
        let date: Date = .init()
    }

    func resolveMarked(
        state: PullRequestAutomation,
        head: String,
        context: AutofixContext,
    ) async throws {
        guard state.resolutions.isEmpty == false else {
            return
        }

        // GitHub can change while the PR is offscreen. Recheck at the normal read cadence
        // unless a new head or mark already makes the last answer stale.
        if let last = resolutionChecks[context.key], last.head == head, last.marks == state.resolutions,
           Date().timeIntervalSince(last.date) < RefreshCadence.slowed(
               PullRequestStore.minimumInterval, onBattery: PowerSource.isOnBattery,
           )
        {
            return
        }
        try await resolveAfterPush(state: state, context: context, cachedHead: head)
    }

    func confirmResolutions(
        state: PullRequestAutomation, context: AutofixContext, branches: Set<String>, confirmingPush: Bool,
    ) async throws {
        var delay = 1
        var retried = false
        while true {
            do {
                try await resolveAfterPush(
                    state: state, context: context, branches: branches, confirming: confirmingPush,
                )
                return
            } catch let error as UnpublishedHead {
                guard confirmingPush, delay <= Self.maximumPropagationDelay else {
                    throw error
                }

                try await Task.sleep(for: .seconds(delay))
                delay += delay
            } catch where confirmingPush && retried == false {
                retried = true
                try await Task.sleep(for: .seconds(1))
            }
        }
    }

    func resolveAfterPush(
        state: PullRequestAutomation,
        context: AutofixContext,
        branches: Set<String> = [],
        confirming: Bool = false,
        cachedHead: String? = nil,
    ) async throws {
        guard let live = context.store.load().pullRequestAutomation[context.key],
              state.resolutions.keys.contains(where: { live.resolutions[$0] != nil })
        else {
            return
        }

        let driver = context.driver
        guard let fresh = try await driver.summary(state, true), fresh.url == state.url,
              let head = fresh.headCommit, head.isEmpty == false
        else {
            if confirming {
                throw SessionServiceError("Could not verify the published PR head.")
            }
            return
        }
        guard fresh.state == "OPEN", branches.isEmpty || branches.contains(fresh.headBranch) else {
            return
        }

        if confirming {
            guard let pushed = context.pushedHeads[fresh.headBranch], pushed.isEmpty == false else {
                throw SessionServiceError("Could not read the pushed head of " + fresh.headBranch + ".")
            }
            guard head == pushed else {
                throw UnpublishedHead(branch: fresh.headBranch)
            }
        }
        if observedResolutionHeads[context.key] != head {
            observedResolutionHeads[context.key] = head
            PerformanceLog.recordMessage(
                "Resolve on push " + fresh.url + ": GitHub reports " + fresh.headBranch + " at " + head,
                isError: false,
                enabled: true,
            )
        }
        try await acceptPublishedResult(state, branch: fresh.headBranch, head: head, context: context)
        var captured = state
        captured.resolutions = captured.resolutions.filter { _, mark in
            if mark.head != head || mark.requested {
                return true
            }
            // A manual mark on this push waits for the next one. A verified fix can
            // already be published, unless a conflict rebase must carry it forward.
            return mark.fixCommit == nil
                ? context.pushedHeads[fresh.headBranch] != head : fresh.mergeable != "CONFLICTING"
        }
        guard captured.resolutions.isEmpty == false else {
            return
        }

        let threads = try await driver.resolutionThreads(state, Set(captured.resolutions.keys))
        try await reconcileMarks(captured, threads: threads, head: head, context: context, confirming: confirming)
        resolutionChecks[context.key] = ResolutionCheck(
            head: cachedHead ?? head, marks: captured.resolutions, threads: threads,
        )
    }

    private func reconcileMarks(
        _ state: PullRequestAutomation,
        threads: [String: ReviewThreadStatus],
        head: String,
        context: AutofixContext,
        confirming: Bool,
    ) async throws {
        var unconfirmed = [String]()
        var publishedFixes = [[String]: Bool]()
        for (id, mark) in state.resolutions {
            guard let current = context.store.load().pullRequestAutomation[context.key]?.resolutions[id],
                  current.head == mark.head, current.commentID == mark.commentID
            else {
                continue
            }
            guard let thread = threads[id] else {
                unconfirmed.append(id)
                continue
            }

            if thread.isResolved == false, current.autofixAttemptID != nil, current.fixCommit == nil,
               current.commentID == thread.latestCommentID
            {
                continue
            }
            if let fix = current.fixCommit, thread.isResolved == false, thread.latestCommentID == current.commentID {
                let change = [current.head, fix]
                if publishedFixes[change] == nil {
                    publishedFixes[change] = await context.driver.containsFix(state, current.head, fix, head)
                }
                guard publishedFixes[change] == true else {
                    continue
                }
            }

            try await resolutionWrites.run(key: [context.key, id]) { [self] in
                if try await shouldResolve(thread, mark: current, head: head, state: state, context: context) {
                    try await resolve(thread, mark: current, head: head, state: state, context: context)
                }
            }
            if let remaining = context.store.load().pullRequestAutomation[context.key]?.resolutions[id],
               remaining.commentID == current.commentID, remaining.head == current.head
            {
                unconfirmed.append(id)
            }
        }
        if confirming, unconfirmed.isEmpty == false {
            throw SessionServiceError("Refresh to confirm " + String(unconfirmed.count) + " marked conversation(s).")
        }
    }

    private func shouldResolve(
        _ thread: ReviewThreadStatus,
        mark: PendingThreadResolution,
        head: String,
        state: PullRequestAutomation,
        context: AutofixContext,
    ) throws -> Bool {
        let id = thread.id
        let key = context.key
        let store = context.store
        let latest = thread.latestCommentID
        guard thread.isComplete else {
            return false
        }

        if thread.isResolved || latest != mark.commentID {
            try store.updatePersisting { value in
                guard value.pullRequestAutomation[key]?.resolutions[id] == mark else {
                    return
                }

                if thread.isResolved {
                    Self.rememberResolved(thread, for: state, in: &value)
                }
                value.pullRequestAutomation[key]?.resolutions[id] = nil
                value.pullRequestAutomation[key]?.lastResult = thread.isResolved
                    ? "Conversation resolved" : "New comments arrived; the conversation was left open"
            }
            PendingThreadResolution.log(
                thread.isResolved ? "Already resolved at " + head : "New comment " + (latest ?? "") + " at " + head,
                url: state.url,
                thread: id,
            )
            return false
        }
        return mark.requested == false && (head != mark.head || mark.fixCommit != nil)
    }

    private func resolve(
        _ thread: ReviewThreadStatus,
        mark: PendingThreadResolution,
        head: String,
        state: PullRequestAutomation,
        context: AutofixContext,
    ) async throws {
        let id = thread.id
        let store = context.store
        let key = context.key
        var claimed = false
        try store.updatePersisting { metadata in
            guard metadata.pullRequestAutomation[key]?.resolutions[id] == mark else {
                return
            }

            metadata.pullRequestAutomation[key]?.resolutions[id]?.requested = true
            claimed = true
        }
        guard claimed else {
            return
        }

        PendingThreadResolution.log(
            "Resolving at " + head + " (marked at " + mark.head + ")", url: state.url, thread: id,
        )
        do {
            try await context.driver.resolve(state, id)
            try store.updatePersisting { value in
                Self.rememberResolved(thread, for: state, in: &value)
                var requested = mark
                requested.requested = true
                if value.pullRequestAutomation[key]?.resolutions[id] == requested {
                    value.pullRequestAutomation[key]?.resolutions[id] = nil
                    value.pullRequestAutomation[key]?.lastResult = "Resolved a marked conversation after the push"
                }
            }
            PendingThreadResolution.log("Resolved on GitHub", url: state.url, thread: id)
        } catch {
            PendingThreadResolution.log(
                "Resolution unconfirmed: " + error.localizedDescription, url: state.url, thread: id,
            )
            store.update { value in
                value.pullRequestAutomation[key]?.lastResult = "Resolution unconfirmed. Click Resolve to retry. "
                    + error.localizedDescription
            }
        }
    }

    private static func rememberResolved(
        _ thread: ReviewThreadStatus, for state: PullRequestAutomation, in value: inout AppMetadata,
    ) {
        let cacheKey = AppMetadata.threadsKey(repositoryPath: state.repositoryPath, number: state.number)
        value.threadsCache[cacheKey, default: CachedThreads(threads: [])].markResolved(thread.id)
    }

    private struct UnpublishedHead: LocalizedError {
        let branch: String

        var errorDescription: String? {
            "GitHub has not confirmed the pushed commit on " + branch + "."
        }
    }

    private static let maximumPropagationDelay = 16
}
