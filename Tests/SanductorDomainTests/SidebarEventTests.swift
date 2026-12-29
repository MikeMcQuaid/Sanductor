import Foundation
import SanductorDomain
import Testing

struct SidebarEventTests {
    @Test(arguments: ["failed_checks", "manual", nil])
    func `a queue removal groups the worktree until a newer event arrives`(reason: String?) throws {
        let removedAt = Date()
        let later = removedAt.addingTimeInterval(10)
        var pull = PullRequestSummary(
            number: 1,
            title: "Work",
            url: "",
            headBranch: "work",
            mergeable: "MERGEABLE",
            reviewDecision: "APPROVED",
            checks: "SUCCESS",
            updatedAt: removedAt.addingTimeInterval(-10),
        )
        let removal = MergeQueueRemoval(id: "attempt", createdAt: removedAt, reason: reason)
        pull.history = .init(changedAt: removedAt, queueRemoval: removal)
        #expect(SidebarStatus.status(session: nil, pullRequest: pull, reviewThreadsKnown: true)
            == .removedFromMergeQueue)
        let refreshed = try JSONDecoder().decode(PullRequestSummary.self, from: JSONEncoder().encode(pull))
        #expect(SidebarStatus.status(session: nil, pullRequest: refreshed) == .removedFromMergeQueue)
        #expect(SidebarStatus.status(session: nil, pullRequest: pull, hasUnpushedCommits: true) == .needsPush)
        #expect(SidebarStatus.status(session: nil, pullRequest: pull.awaitingChecks(at: later)) == .waitingForCI)
        let agent = AgentSession(
            name: "agent", agent: .codexCLI, status: .running, activity: .working, lastActivityAt: later,
        )
        #expect(SidebarStatus.status(session: agent, pullRequest: pull) == .working)
        pull.isQueued = true
        #expect(SidebarStatus.status(session: nil, pullRequest: pull) == .queued)
        pull.isQueued = false
        pull.checkDetails = [
            .init(name: "CI", status: "COMPLETED", conclusion: "SUCCESS", requirement: .required, completedAt: later),
        ]
        #expect(SidebarStatus.status(session: nil, pullRequest: pull, reviewThreadsKnown: true) == .readyToMerge)
        pull.checkDetails = nil
        pull.history = .init(changedAt: later, queueRemoval: removal)
        #expect(SidebarStatus.status(session: nil, pullRequest: pull, reviewThreadsKnown: true) == .readyToMerge)
    }

    @Test
    func `a successful merge never counts as a queue setback`() {
        let now = Date()
        var pull = PullRequestSummary(
            number: 1, title: "Work", url: "", headBranch: "work", mergeable: "", reviewDecision: "", checks: "",
        )
        pull.history = .init(changedAt: now, queueRemoval: .init(id: "merged", createdAt: now, reason: "merged"))
        #expect(SidebarStatus.status(session: nil, pullRequest: pull) == .open)
    }

    @Test(arguments: ["OPEN", "MERGED", "CLOSED"], [AgentActivity.blocked, .working, .done, .idle])
    func `the newer event wins unless a resting agent would hide a merge`(state: String, activity: AgentActivity) {
        let now = Date()
        let session = AgentSession(
            name: "agent", agent: .codexCLI, status: .running, activity: activity, lastActivityAt: now,
        )
        var pullRequest = PullRequestSummary(
            number: 1,
            title: "Work",
            url: "",
            headBranch: "work",
            mergeable: "",
            reviewDecision: "",
            checks: "",
            state: state,
            stateChangedAt: now.addingTimeInterval(1),
        )
        #expect(session.precedes(pullRequest) == false)
        pullRequest.stateChangedAt = now.addingTimeInterval(-1)
        let isWorkingOrBlocked = activity == .blocked || activity == .working
        #expect(session.precedes(pullRequest) == (state != "MERGED" || isWorkingOrBlocked))
    }

    @Test(arguments: [SessionStatus.running, .finished], [AgentActivity.blocked, .working, .done, .idle, nil])
    func `only a working or blocked agent hides a merge it outlived`(status: SessionStatus, activity: AgentActivity?) {
        let now = Date()
        let merged = PullRequestSummary(
            number: 1,
            title: "Work",
            url: "",
            headBranch: "work",
            mergeable: "",
            reviewDecision: "",
            checks: "",
            state: "MERGED",
            closedAt: now.addingTimeInterval(-10),
        )
        let session = AgentSession(
            name: "agent", agent: .claudeCode, status: status, activity: activity, lastActivityAt: now,
        )
        let expected: SidebarStatus =
            switch (status, activity) {
            case (.running, .blocked):
                .needsInput

            case (.running, .working):
                .working

            default:
                .merged
            }
        #expect(SidebarStatus.status(session: session, pullRequest: merged) == expected)
        #expect(SidebarStatus.status(session: session, pullRequest: merged, hasUnpushedCommits: true)
            == (expected == .merged ? .needsPush : expected))
    }

    @Test(arguments: [AgentActivity.blocked, .working, .done, .idle, nil])
    func `equal or missing event times use the previous priority`(activity: AgentActivity?) {
        let now = Date()
        let session = AgentSession(
            name: "agent", agent: .codexCLI, status: .running, activity: activity, lastActivityAt: now,
        )
        var pullRequest = PullRequestSummary(
            number: 1,
            title: "Work",
            url: "",
            headBranch: "work",
            mergeable: "",
            reviewDecision: "",
            checks: "",
            stateChangedAt: now,
        )
        let active = activity.map { [.blocked, .working, .done].contains($0) } ?? false
        #expect(session.precedes(pullRequest) == active)
        pullRequest.stateChangedAt = nil
        #expect(session.precedes(pullRequest) == active)
        #expect(session.precedes(nil))
    }

    @Test
    func `a completed turn yields to the push then CI and a requested human review`() {
        let now = Date()
        let done = AgentSession(name: "agent", agent: .codexCLI, status: .running, activity: .done, lastActivityAt: now)
        let pull = PullRequestSummary(
            number: 1,
            title: "Work",
            url: "",
            headBranch: "work",
            mergeable: "",
            reviewDecision: "",
            checks: "SUCCESS",
            updatedAt: now.addingTimeInterval(1),
            requestedReviewers: ["reviewer"],
        )
        #expect(SidebarStatus.status(session: done, pullRequest: pull, hasUnpushedCommits: true) == .needsPush)
        #expect(SidebarStatus.status(session: done, pullRequest: pull.awaitingChecks()) == .waitingForCI)
        #expect(SidebarStatus.status(session: done, pullRequest: pull) == .waitingForReview)
        let undated = AgentSession(name: "agent", agent: .codexCLI, status: .running, activity: .done)
        #expect(SidebarStatus.status(session: undated, pullRequest: pull) == .waitingForReview)
    }

    @Test
    func `unpublished work needs a first push and a confirmed push supersedes the old git counts`() {
        let tree = Worktree(repositoryName: "repo", repositoryPath: "/repo", branch: "work", path: "/tree")
        let first = WorktreeItem(worktree: tree, session: nil, isDirty: false, aheadOfUpstream: nil, aheadOfDefault: 2)
        #expect(first.needsPush(hasPullRequest: false))
        let tracked = WorktreeItem(worktree: tree, session: nil, isDirty: false, aheadOfUpstream: 1)
        let previous = PullRequestSummary(
            number: 1,
            title: "Work",
            url: "",
            headBranch: "work",
            mergeable: "",
            reviewDecision: "CHANGES_REQUESTED",
            checks: "FAILURE",
            unresolvedComments: 1,
        )
        #expect(tracked.needsPush(hasPullRequest: true))
        let pushed = previous.awaitingChecks()
        #expect(tracked.afterPush().needsPush(hasPullRequest: true) == false)
        #expect(SidebarStatus.status(session: nil, pullRequest: pushed) == .waitingForCI)
    }

    @Test
    func `a check completing after an agent turn supplies the next action`() {
        let now = Date()
        let done = AgentSession(name: "agent", agent: .codexCLI, status: .running, activity: .done, lastActivityAt: now)
        let check = PullRequestCheck(
            name: "CI",
            status: "COMPLETED",
            conclusion: "FAILURE",
            requirement: .required,
            completedAt: now.addingTimeInterval(1),
        )
        let pull = PullRequestSummary(
            number: 1,
            title: "Work",
            url: "",
            headBranch: "work",
            mergeable: "",
            reviewDecision: "",
            checks: "FAILURE",
            stateChangedAt: now.addingTimeInterval(-1),
            checkDetails: [check],
        )
        #expect(SidebarStatus.status(session: done, pullRequest: pull) == .ciFailing)
    }

    @Test
    func `closing time and event times survive edits pushes and caching`() throws {
        let now = Date()
        let merged = PullRequestSummary(
            number: 1,
            title: "Work",
            url: "",
            headBranch: "work",
            mergeable: "",
            reviewDecision: "",
            checks: "",
            state: "MERGED",
            closedAt: now,
        )
        #expect(merged.stateChangedAt == now)
        let edited = merged.retitled("Title", body: "Body").awaitingChecks()
        let decoded = try JSONDecoder().decode(PullRequestSummary.self, from: JSONEncoder().encode(edited))
        #expect(decoded.stateChangedAt == now)
    }
}
