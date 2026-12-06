import SanductorDomain

struct AutofixCandidate: Equatable {
    let counts: [AutofixAttempt.Kind: Int]
    let sources: Set<AutofixAttempt.Kind>
    let events: Set<String>
    let text: String
    var localThreadIDs: Set<String> = []
    var failedChecks: [AutofixCheck] = []
    let threads: [String: PendingThreadResolution]
    var rebase: AutofixRebase?

    var remoteThreadIDs: Set<String> {
        Set(threads.keys).subtracting(localThreadIDs)
    }

    static func combine(_ candidates: [Self]) -> Self? {
        guard candidates.isEmpty == false else {
            return nil
        }

        return Self(
            counts: candidates.reduce(into: [:]) { $0.merge($1.counts, uniquingKeysWith: +) },
            sources: Set(candidates.flatMap(\.sources)),
            events: Set(candidates.flatMap(\.events)),
            text: candidates.map(\.text).joined(separator: "\n\n"),
            localThreadIDs: Set(candidates.flatMap(\.localThreadIDs)),
            failedChecks: candidates.flatMap(\.failedChecks),
            threads: candidates.reduce(into: [:]) { $0.merge($1.threads) { first, _ in first } },
        )
    }

    static func checks(
        summary: PullRequestSummary, state: PullRequestAutomation, includeOptional: Bool = false,
    ) -> Self? {
        guard state.autofixCI else {
            return nil
        }

        let required = summary.autofixChecks?.required ?? []
        func candidate(_ jobs: [AutofixCheck], prompt: BuiltInPrompt, commit: String = "") -> Self? {
            let failures = jobs.filter { check in
                check.runID.isEmpty == false && state.handledEvents.contains(check.runID) == false
                    && (includeOptional || required.isEmpty || required.contains(check.name))
            }
            guard failures.isEmpty == false else {
                return nil
            }

            return Self(
                counts: [.checks: failures.count],
                sources: [.checks],
                events: Set(failures.map(\.runID)),
                text: prompt.render([
                    "commit": commit,
                    "jobs": failures.lazy.map { $0.name + ": " + $0.conclusion }.joined(separator: "\n\n"),
                ]),
                failedChecks: failures,
                threads: [:],
            )
        }
        let head = candidate(summary.autofixChecks?.failures ?? [], prompt: .failedCI)
        guard summary.isQueued == false, let queue = summary.history?.queueRemoval?.failedChecks,
              queue.head == summary.headCommit
        else {
            return head
        }

        let group = candidate(
            queue.jobs.filter(\.isFailure),
            prompt: .queueCI,
            commit: queue.commit,
        )
        return combine([head, group].compactMap(\.self))
    }

    static func localReview(_ original: LocalReview, head: String, state: PullRequestAutomation) -> Self? {
        var review = original
        let event = "local:" + (review.runID ?? review.revision + ":" + review.snapshot)
        guard state.autofixLocalReviews, state.handledEvents.contains(event) == false else {
            return nil
        }

        var findings: Set = [event]
        review.threads = review.threads.filter { thread in
            guard thread.isResolved == false else {
                return false
            }

            let finding = "finding:" + review.revision + ":" + LocalReviewInput.fingerprint(thread.asText)
            guard state.handledEvents.contains(finding) == false else {
                return false
            }

            return findings.insert(finding).inserted
        }
        guard let prompt = review.prompt(includesGuidance: false) else {
            return nil
        }

        return Self(
            counts: [.localReview: review.threads.count],
            sources: [.localReview],
            events: findings,
            text: BuiltInPrompt.findingIDs.render([
                "feedback": prompt,
                "identifiers": review.threads
                    .lazy
                    .map { $0.id + ": " + $0.asText }
                    .joined(separator: "\n\n"),
            ]),
            localThreadIDs: Set(review.threads.map(\.id)),
            threads: Dictionary(uniqueKeysWithValues: review.threads.map { thread in
                (thread.id, PendingThreadResolution(head: head, commentID: review.runID ?? review.revision))
            }),
        )
    }

    static func reviews(
        threads: [ReviewThread],
        head: String,
        writers: Set<String>,
        state: PullRequestAutomation,
    ) -> Self? {
        guard state.autofixReviews || state.autofixBots else {
            return nil
        }

        var reviewCounts = [AutofixAttempt.Kind: Int]()
        var commentEvents = Set<String>()
        var marks = [String: PendingThreadResolution]()
        var sections = [String]()
        for thread in threads where thread.isResolved == false && thread.resolveID.isEmpty == false {
            guard let latest = thread.comments.last?.id else {
                continue
            }

            let eligible = thread.comments.filter { comment in
                let human = state.autofixReviews && comment.authorType == "User" && writers.contains(comment.author)
                let bot = state.autofixBots && botSource(author: comment.author, type: comment.authorType) != nil
                return human || bot
            }
            let comments = eligible.filter { comment in
                comment.id.map { state.handledEvents.contains("comment:" + $0) == false } == true
            }
            guard eligible.count == thread.comments.count, comments.isEmpty == false else {
                continue
            }

            for comment in comments {
                let kind = botSource(author: comment.author, type: comment.authorType) ?? .reviews
                reviewCounts[kind, default: 0] += 1
            }
            commentEvents.formUnion(comments.compactMap { $0.id.map { "comment:" + $0 } })
            marks[thread.resolveID] = PendingThreadResolution(head: head, commentID: latest)
            sections.append("Thread " + thread.resolveID + " in " + thread.path
                + (thread.line.map { ":" + String($0) } ?? "") + "\n"
                + comments.lazy.map { ReviewCopy.text($0) }.joined(separator: "\n"))
        }
        guard commentEvents.isEmpty == false else {
            return nil
        }

        return Self(
            counts: reviewCounts,
            sources: Set(reviewCounts.keys),
            events: commentEvents,
            text: sections.joined(separator: "\n\n"),
            threads: marks,
        )
    }
}
