import Foundation
import SanductorDomain

actor AutofixCoordinator {
    let resolutionWrites: SharedReads<Void, any Error> = .init()
    var resolutionChecks: [String: ResolutionCheck] = [:]
    var observedResolutionHeads: [String: String] = [:]
    var isRefreshing = false
    var lastReported: [String: PullRequestAutomation] = [:]

    func hasChanges(store: MetadataStore) -> Bool {
        let current = store.load().pullRequestAutomation
        defer { lastReported = current }
        return current != lastReported
    }

    func refresh(store: MetadataStore, driver: AutofixDriver) async {
        guard isRefreshing == false else {
            return
        }

        isRefreshing = true
        defer { isRefreshing = false }
        let states = store.load().pullRequestAutomation
        observedResolutionHeads = observedResolutionHeads.filter { states[$0.key]?.resolutions.isEmpty == false }
        resolutionChecks = resolutionChecks.filter { states[$0.key]?.resolutions.isEmpty == false }
        for (key, state) in states where state.needsRefresh {
            do {
                let context = AutofixContext(key: key, store: store, driver: driver)
                try await reconcile(context: context)
            } catch {
                store.update { value in
                    let running = value.pullRequestAutomation[key]?.isAutomatic == true
                    value.pullRequestAutomation[key]?.pending = running ? "Waiting for the next refresh" : ""
                    value.pullRequestAutomation[key]?.lastResult = error.localizedDescription
                }
            }
        }
    }

    func reconcile(context: AutofixContext) async throws {
        let key = context.key
        let store = context.store
        let driver = context.driver
        guard let state = store.load().pullRequestAutomation[key],
              let cached = try await driver.summary(state, false), state.matches(cached),
              let summary = cached.state != "OPEN" && state.resolutions.isEmpty == false
              ? try await driver.summary(state, true) : cached,
              state.matches(summary),
              let head = summary.headCommit
        else {
            store.update { value in
                let local = value.pullRequestAutomation[key]?.localWorktreePath != nil
                value.pullRequestAutomation[key]?.pending = local
                    ? "Waiting for the current local head" : "Waiting for the current PR head"
            }
            return
        }
        guard summary.state == "OPEN" else {
            guard ["CLOSED", "MERGED"].contains(summary.state) else {
                return
            }

            store.update { value in
                guard value.pullRequestAutomation[key] == state else {
                    return
                }

                for thread in state.resolutions.keys {
                    PendingThreadResolution.log("PR " + summary.state + " at " + head, url: state.url, thread: thread)
                }
                value.pullRequestAutomation[key]?.pending = "Pull request is closed"
                value.pullRequestAutomation[key]?.isAutomatic = false
                value.pullRequestAutomation[key]?.attempt = nil
                value.pullRequestAutomation[key]?.resolutions = [:]
            }
            return
        }

        try await resolveMarked(state: state, head: head, context: context)
        guard state.attempt != nil || state.isAutomatic else {
            store.update { $0.pullRequestAutomation[key]?.pending = "" }
            return
        }

        try await advance(state, summary: summary, context: context)
    }

    func gather(
        _ state: PullRequestAutomation,
        summary: PullRequestSummary,
        target: AutofixDriver.Target,
        context: AutofixContext,
    ) async throws {
        let key = context.key
        let store = context.store
        let driver = context.driver
        guard let head = summary.headCommit else {
            return
        }

        let localHead = await driver.head(target) ?? head
        if state.hasRemoteSources, localHead != head,
           await state.acceptsFeedback(from: head, contains: { await driver.containsHead(target, $0) }) == false
        {
            store.update { $0.pullRequestAutomation[key]?.pending = "Integrate the current PR head before autofixing" }
            return
        }
        if try await gatherConflicts(state, summary: summary, head: localHead, target: target, context: context) {
            return
        }
        if state.isPreparingExistingWork {
            try await prepareExistingWork(state, summary: summary, head: localHead, target: target, context: context)
            return
        }
        guard await ready(target, head: localHead, context: context),
              try await feedbackReady(state.stageSelection, target: target, context: context),
              let current = store.load().pullRequestAutomation[key]
        else {
            return
        }

        let feedback = try await candidate(
            state: current.stageSelection, summary: summary, head: localHead, fresh: false, driver: driver,
        )
        guard let feedback, current.canStartFix else {
            try finishLocalStage(current, context: context)
            return
        }

        try await send(feedback, summary: summary, head: localHead, target: target, context: context)
    }

    func send(
        _ candidate: AutofixCandidate,
        summary: PullRequestSummary,
        head: String,
        target: AutofixDriver.Target,
        context: AutofixContext,
        committing: Bool = false,
    ) async throws {
        try await withPreparingFeedback(candidate, context: context) {
            try await prepareAndDeliver(
                candidate, capture: (summary, head), target: target, context: context, committing: committing,
            )
        }
    }

    func withPreparingFeedback(
        _ candidate: AutofixCandidate, context: AutofixContext, work: () async throws -> Void,
    ) async throws {
        let store = context.store
        try store.updatePersisting { value in
            value.pullRequestAutomation[context.key]?.preparingThreadIDs =
                candidate.remoteThreadIDs
        }
        await context.driver.feedbackChanged?()
        do {
            try await work()
        } catch {
            store.update { $0.pullRequestAutomation[context.key]?.preparingThreadIDs = nil }
            await context.driver.feedbackChanged?()
            throw error
        }
        if store.load().pullRequestAutomation[context.key]?.preparingThreadIDs != nil {
            store.update { $0.pullRequestAutomation[context.key]?.preparingThreadIDs = nil }
        }
        await context.driver.feedbackChanged?()
    }

    func claim(
        _ attempt: AutofixAttempt,
        events: Set<String>,
        settings: PullRequestAutomation,
        context: AutofixContext,
    ) throws -> Bool {
        let key = context.key
        let store = context.store
        var claimed = false
        let claims: Set<String> = attempt.commitRequestedHead.map { ["commit:" + $0] } ?? events
        let selected = settings.isPreparingExistingWork
            ? settings.selectedSources : settings.stageSelection.selectedSources
        try store.updatePersisting { metadata in
            guard var current = metadata.pullRequestAutomation[key], current.attempt == settings.attempt,
                  current.handledEvents.isDisjoint(with: claims),
                  attempt.commitRequestedHead == nil || events.isSubset(of: current.handledEvents),
                  current.canStartFix || (current.isPreparingExistingWork && attempt.sources == [.existingWork]),
                  current.allows(attempt.sources),
                  current.selectedSources == settings.selectedSources,
                  current.botRequests == settings.botRequests,
                  current.reviewBot == settings.reviewBot,
                  current.isLocalStage == settings.isLocalStage,
                  current.isPreparingExistingWork == settings.isPreparingExistingWork,
                  attempt.sources == [.existingWork] || attempt.sources == [.conflicts]
                  || attempt.sources.subtracting(settings.attempt?.sources ?? []).isSubset(of: selected),
                  current.collection?.id == settings.collection?.id,
                  current.reviewer == settings.reviewer,
                  metadata.pullRequestAutomation.allSatisfy({ otherKey, value in
                      otherKey == key || value.attempt?.worktreePath != attempt.worktreePath
                  })
            else {
                return
            }

            current.countLocalRound(for: attempt)
            current.handledEvents.formUnion(claims)
            current.markPreparingThreads(for: attempt)
            current.attempt = attempt
            current.lastResult = ""
            current.pending = attempt.commitRequestedHead == nil
                ? "Fix-and-commit prompt queued; waiting for the agent’s result"
                : "Asking the agent to commit existing fixes"
            metadata.pullRequestAutomation[key] = current
            claimed = true
        }
        return claimed
    }

    func prepareAndDeliver(
        _ candidate: AutofixCandidate,
        capture: (PullRequestSummary, String),
        target: AutofixDriver.Target,
        context: AutofixContext,
        committing: Bool,
    ) async throws {
        let (summary, head) = capture
        let driver = context.driver
        guard let state = context.store.load().pullRequestAutomation[context.key], let paneID = target.session.paneID,
              state.preparingThreadIDs != nil
        else {
            return
        }

        let includesOptional = driver.includesOptionalChecks(state)
        let prompt = committing ? "" : try await driver.prepare(state, summary, candidate)
        var selection = state
        if committing {
            selection.handledEvents = []
        }
        if target.allowsWorking {
            selection.autofixLocalReviews = candidate.sources.contains(.localReview)
            selection.feedbackWorktreePath = target.worktree.path
        }
        guard try await canDeliver(
            candidate, state: selection, capture: (summary, head), target: target, context: context,
        ), driver.includesOptionalChecks(state) == includesOptional else {
            return
        }

        let attempt = AutofixAttempt(
            id: UUID().uuidString,
            sources: candidate.sources.union(state.attempt?.sources ?? []),
            head: head,
            remoteHead: summary.headCommit ?? head,
            localThreadIDs: candidate.localThreadIDs.union(state.attempt?.localThreadIDs ?? []),
            branch: summary.headBranch,
            worktreePath: target.worktree.path,
            sessionName: target.session.name,
            paneID: paneID,
            threads: (state.attempt?.threads ?? [:]).merging(candidate.threads) { _, latest in latest },
            commitRequestedHead: committing ? head : nil,
            rebase: candidate.rebase,
        )
        guard try claim(attempt, events: candidate.events, settings: state, context: context) else {
            return
        }

        await deliver(attempt, prompt: prompt, context: context)
    }
}
