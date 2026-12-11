import SanductorDomain

extension AutofixCoordinator {
    func feedbackReady(
        _ state: PullRequestAutomation,
        target: AutofixDriver.Target?,
        context: AutofixContext,
    ) async throws -> Bool {
        let key = context.key
        let store = context.store
        let driver = context.driver
        if state.hasLocalSources {
            guard let target, let collection = try await driver.collect(state, target, false),
                  collection.isPending == false
            else {
                return false
            }

            if let failure = collection.failure {
                store.update { value in
                    value.pullRequestAutomation[key]?.isAutomatic = false
                    value.pullRequestAutomation[key]?.loopResult = .failed
                }
                throw SessionServiceError(failure)
            }
        }
        return true
    }

    func candidate(
        state: PullRequestAutomation,
        summary: PullRequestSummary,
        head: String,
        fresh: Bool,
        driver: AutofixDriver,
    ) async throws -> AutofixCandidate? {
        var candidates = [AutofixCandidate]()
        if state.autofixCI, let checks = AutofixCandidate.checks(
            summary: summary, state: state, includeOptional: driver.includesOptionalChecks(state),
        ) {
            candidates.append(checks)
        }
        if state.autofixLocalReviews, let review = try await driver.localReview(state),
           let local = AutofixCandidate.localReview(review, head: head, state: state)
        {
            candidates.append(local)
        }
        if state.autofixReviews || state.autofixBots {
            let events = try await driver.reviewComments(state, fresh)
            let threads = try await driver.threads(state, fresh).filter { $0.isResolved == false }
            let authors = Set(threads.flatMap(\.comments).filter { $0.authorType == "User" }.map(\.author))
                .union(events.filter { $0.authorType == "User" }.map(\.author))
            let writers = state.autofixReviews ? await driver.writers(state, authors, fresh) : []
            if let summaries = AutofixCandidate.reviewSummaries(
                events, head: summary.headCommit ?? head, state: state, writers: writers,
            ) {
                candidates.append(summaries)
            }
            if let reviews = AutofixCandidate.reviews(threads: threads, head: head, writers: writers, state: state) {
                candidates.append(reviews)
            }
        }
        return AutofixCandidate.combine(candidates)
    }
}
