import Foundation
import Observation
import SanductorData
import SanductorDomain

/// The pull request tab's state and actions: listing, pagination,
/// selection enrichment, caching and the branch actions, kept out of
/// the view so the logic tests without a window. The fetchers are
/// stored closures, so tests replace GitHub with fakes.
@preconcurrency
@Observable
@MainActor
final class PullRequestsModel {
    // MARK: Lifecycle

    // The init is one flat seam-wiring list; splitting it would
    // scatter the wiring without shortening anything real.
    // swiftlint:disable function_body_length
    /// Creates the model for one repository and optional branch.
    init(
        repository: Repository,
        branch: String?,
        worktreePath: String?,
        defaultBranch: String?,
        items: [WorktreeItem],
        github: GitHubClient,
        service: SessionService,
        store: MetadataStore,
    ) {
        self.repository = repository
        self.branch = branch
        self.worktreePath = worktreePath
        self.defaultBranch = defaultBranch
        self.items = items
        self.github = github
        self.store = store
        preparePrompt = { try service.promptForPasting(BuiltInPrompt.copiedFeedback($0)) }
        let gate = service.pullRequestReads
        pullRequests = gate
        fetchList = { scope, limit in
            // The tab in front of you refreshes at the floor; a tab
            // kept mounted behind another worktree's asks GitHub far
            // less often, like the sidebar's rows.
            let isSelected = UserDefaults.standard.string(forKey: "selectedWorktreePath") == worktreePath
            return try await gate.listing(
                repositoryPath: repository.path,
                scope: scope,
                limit: limit,
                interval: isSelected ? PullRequestStore.minimumInterval : PullRequestStore.backgroundInterval,
            )
        }
        fetchSummary = { try await gate.summary(repositoryPath: repository.path, number: $0) }
        fetchPinSummary = { try await gate.summary(repositoryPath: repository.path, number: $0, fresh: true) }
        fetchHasMergeQueue = {
            await gate.hasMergeQueue(repositoryPath: repository.path)
        }
        fetchAcceptsDefaultPushes = {
            await Self.acceptsDefaultPushes(gate: gate, repository: repository, defaultBranch: defaultBranch)
        }
        restoreLocalReviewIdentity = { path, summary in
            await service.restoreLocalReviewIdentity(
                worktreePath: path, repositoryPath: repository.path, summary: summary,
            )
        }
        performCreate = { worktree, title, body, labels, isDraft in
            try await service.createPullRequest(
                worktree: worktree, title: title, body: body, labels: labels, isDraft: isDraft,
            )
        }
        performAssignClosingIssues = { url in
            try await github.assignClosingIssues(repositoryPath: repository.path, pullRequestURL: url)
        }
        fetchLabels = {
            await gate.labels(repositoryPath: repository.path)
        }
        fetchCheckLog = { check, failedStepsOnly in
            try await github.checkLog(repositoryPath: repository.path, check: check, failedStepsOnly: failedStepsOnly)
        }
        fetchFailedRunLog = { runID in
            try await github.failedRunLog(repositoryPath: repository.path, runID: runID)
        }
        performCheckRerun = { check, failedOnly in
            try await github.rerunCheck(repositoryPath: repository.path, check: check, failedOnly: failedOnly)
        }
        performLabelChange = { number, add, remove in
            try await github.editLabels(repositoryPath: repository.path, number: number, add: add, remove: remove)
        }
        performEdit = { number, title, body in
            try await github.editPullRequest(
                repositoryPath: repository.path,
                number: number,
                title: title,
                body: body,
            )
        }
        performLinkStack = { try await service.linkStack(worktree: $0) }
        performMergeStack = { worktree, number in
            try await service.mergeStack(worktree: worktree, number: number)
        }
        // The form prefers local edits and falls back to git for sparse checkouts.
        fetchTemplate = { await service.pullRequestTemplate(at: $0) }
        fetchPinTemplate = { try? await service.pinnedTemplate(for: $0, url: $1) }
        fetchCommitMessages = { worktree, range in
            await service.commitMessages(worktree: worktree, range: range)
        }
        fetchCommitCount = { worktree, range in
            await service.commitCount(worktree: worktree, range: range)
        }
        launchChoices = { agent in
            let choices = service.launchChoices(for: agent)
            return LaunchChoices(
                models: choices.models,
                defaultEffort: service.defaultEffort(for: agent),
                names: service.modelNames(for: agent),
            )
        }
        generateDescription = { commits, branch in
            await service.draftPullRequestDescription(fromCommits: commits, branch: branch)
        }
        fillTemplate = { commits, template in
            await service.fillPullRequestTemplate(fromCommits: commits, template: template)
        }
        performMergeChange = { summary in
            try await Self.mergeChange(summary, github: github, repository: repository, gate: gate)
        }
        performDraftChange = { summary in
            defer { gate.invalidate(repositoryPath: repository.path, number: summary.number) }
            try await github.markDraft(repositoryPath: repository.path, number: summary.number)
        }
        performBotRequest = { bot, number in
            defer { gate.invalidate(repositoryPath: repository.path, number: number) }
            try await github.requestBotReview(bot, repositoryPath: repository.path, number: number)
        }
        fetchCurrentBranch = { path in
            await service.currentBranch(worktreePath: path)
        }
        fetchRebaseNeed = { worktree in
            await service.rebaseNeed(worktree: worktree)
        }
        nameFork = { worktree in
            await service.forkRemote(worktreePath: worktree.path, branch: worktree.branch)?.remote
        }
        performPush = { try await service.push(worktree: $0) }
        resolveMarkedReviews = Self.reviewResolver(service: service, repositoryPath: repository.path)
        performRebase = { worktree in
            try await service.rebaseSigned(worktree: worktree)
        }
        fetchTipCommit = { worktree in
            await service.tipCommit(worktree: worktree)
        }
        checkSignature = { worktree, ref in
            // Settings can waive signing for repositories whose
            // remote runs no signature hook.
            AppSettings.requiresSignedCommits
                ? await service.isTipSigned(worktree: worktree, at: ref)
                : true
        }
        currentBranch = branch
        wireStack(service: service)
        // Painted before anything is asked for, so a tab switched
        // away from and back to opens on the rows it had.
        paintCachedListing()
    }

    // swiftlint:enable function_body_length

    deinit {
        // A pending draft save retains the model until it finishes.
    }

    // MARK: Internal

    let repository: Repository
    let branch: String?

    /// The worktree the tab is for, whatever branch it holds now.
    let worktreePath: String?

    /// The conversation pane fetches its own details and caches.
    let github: GitHubClient

    /// Shares pull request reads and refresh timing across panes.
    let pullRequests: PullRequestStore
    let store: MetadataStore
    var preparePrompt: @Sendable (String) throws -> String

    /// The branch actually checked out in the worktree, refreshed on
    /// reload; agents sometimes switch branches inside a worktree.
    var currentBranch: String?

    /// What a signed rebase would change, refreshed by the actions extension.
    var rebaseNeed: SessionService.RebaseNeed = .nothing

    /// The listed entry's own commits: what a push sends and what
    /// its pull request carries, counted from the branch's base.
    var countedCommits: (range: String, count: Int)?

    var tipSignature: TipSignature = .unread

    /// Bumped by a refresh asked for by hand, so the conversation
    /// pane reads its threads and comments again: it holds them in
    /// its own state, keyed by the pull request's number, and
    /// nothing else would tell it that the answers have moved.
    var conversationRefreshes = 0

    /// Which pull requests the tab lists.
    var scope: PullRequestScope = .worktree

    var summaries: [PullRequestSummary] = []
    var isLoading = false
    var logCopyProgress: String?
    /// Bumped per reload: a page fetch a reload overtook leaves the
    /// loading state and the page to it.
    var checkCopyGeneration = 0
    var listingGeneration = 0

    /// True once the first listing answered; the creation form only
    /// appears after that, and mid-reload churn never hides it.
    var hasLoaded = false
    /// What the shown listing asked for; a full answer may have more.
    var fetchedLimit = 0
    var hasMergeQueue = false

    /// The footer's status line. Written only by the actions
    /// extension.
    var status: String?

    private(set) var remainingSections: String?

    /// Suppresses saving while a draft is restored, so restoring
    /// never writes back what it just read.
    var loadingDraft = false

    @ObservationIgnored var draftSaveTask: Task<Void, Never>?
    @ObservationIgnored var pendingDraft: (key: String, value: PullRequestFormDraft)?

    /// True while a pull request opens, and while a push, rebase
    /// or restack runs: either way the creation form keeps every
    /// word it holds, greyed, and takes no more until it is over.
    var isOpening = false
    var isBranchActionRunning = false
    var isRerunningChecks = false

    /// Whether the repository has a pull request template; without
    /// one the form shows no template field at all.
    var hasTemplate = false

    /// The live client and service supply these operations; tests can substitute them.
    var resolveMarkedReviews: (Set<String>, Int?, Bool) async throws -> Void
    var fetchList: (GitHubClient.ListScope, Int) async throws -> [PullRequestSummary]
    var fetchSummary: (Int) async throws -> PullRequestSummary?
    var fetchPinSummary: (Int) async throws -> PullRequestSummary?
    var fetchHasMergeQueue: () async -> Bool

    var fetchAcceptsDefaultPushes: () async -> Bool
    var acceptsDefaultPushes = false
    var restoreLocalReviewIdentity: (String, PullRequestSummary) async -> Bool
    var performCreate: (Worktree, String, String, [String], Bool) async throws -> String
    var performAssignClosingIssues: (String) async throws -> Void

    /// The repository's labels, read once per model when the form
    /// first needs them.
    var fetchLabels: () async -> [String] = { [] }

    /// Check logs and reruns.
    var fetchCheckLog: @MainActor (PullRequestCheck, Bool) async throws -> CheckLogDocument
    var fetchFailedRunLog: @MainActor (Int) async throws -> String = { _ in "" }
    var performCheckRerun: (PullRequestCheck, Bool) async throws -> Void

    /// Adds and removes labels on a pull request.
    var performLabelChange: (Int, [String], [String]) async throws -> Void = { _, _, _ in
        // Replaced by the initialiser.
    }

    /// Tells GitHub the stack's open pull requests are a stack; run
    /// whenever one opens, since a stack is built one at a time.
    var performLinkStack: (Worktree) async throws -> Void

    /// Merges a stacked pull request and every one below it.
    var performMergeStack: (Worktree, Int) async throws -> GitHubClient.MergeResult

    /// The picker's models and the effort a launch without a flag
    /// runs at, for a disclosure of a session started on defaults.
    var launchChoices: (AgentKind) -> LaunchChoices = { _ in LaunchChoices() }
    /// The repository's default branch, which has no pull request
    /// of its own to look for.
    let defaultBranch: String?

    /// Everything about the stack this branch belongs to: what it
    /// is, and the work it can be asked to do.
    var stacking: StackWork = .init()

    var fetchTemplate: (String) async -> String?
    var fetchPinTemplate: (PinnedDescription, String) async -> String?
    var fetchCommitMessages: (Worktree, String?) async -> [String]

    /// How many commits the listed entry has of its own, which is
    /// what the push button counts.
    var fetchCommitCount: (Worktree, String?) async -> Int = { _, _ in 0 }
    var generateDescription: ([String], String) async -> (title: String, body: String)?
    var fillTemplate: ([String], String) async -> String?
    var performMergeChange: (PullRequestSummary) async throws -> GitHubClient.MergeResult?

    /// Rewrites an open pull request's title and body.
    var performEdit: (Int, String, String) async throws -> Void

    /// The open pull request whose title and body the form is
    /// editing, nil while it opens new ones. See `+Editing`.
    var editingNumber: Int?

    /// Whether the edit found the repository's template in the body
    /// and shows it as a field of its own; see `+Editing`.
    var editingSplitsTemplate = false

    /// Takes an open pull request back to a draft.
    var performDraftChange: (PullRequestSummary) async throws -> Void
    var performBotRequest: (ReviewBot, Int) async throws -> Void

    /// Bumped as each remote review request is recorded, so the header's
    /// icon, which reads the record, repaints at once.
    var botAsks = 0
    var fetchCurrentBranch: (String) async -> String?
    var fetchRebaseNeed: (Worktree) async -> SessionService.RebaseNeed

    /// Names a remote for the fork a checked-out pull request came
    /// from, so the branch has a tracking ref to count against and
    /// a push goes back to the fork.
    var nameFork: (Worktree) async -> String?
    var performPush: (Worktree) async throws -> PushDestination
    var performRebase: (Worktree) async throws -> String
    var checkSignature: (Worktree, String) async -> Bool
    var fetchTipCommit: (Worktree) async -> String?

    /// The visible page. Only `showNextPage` asks GitHub further,
    /// one page at a time, never past the pages actually visited.
    var page = 0

    /// What the repository offers; empty until read.
    var availableLabels: [String] = []

    /// The selected pull request's labels, as GitHub last said.
    var selectedLabels: [String] = []

    private(set) var templateLoaded = false

    var pinDescriptionsByDefault: Bool = AppSettings.pinDescriptionsByDefault {
        didSet { refreshDefaultPin() }
    }

    /// Open PR compares the form with the original template to spot unfilled placeholders.
    var originalTemplate = "" {
        didSet {
            remainingSections = PullRequestFormDraft.sections(in: originalTemplate)?.template
            if templateLoaded == false {
                templateLoaded = true
                refreshDefaultPin()
            }
        }
    }

    /// The selected conversation; the view writes nil to go back.
    var selected: PullRequestSummary? {
        didSet { advancePastMerge(previous: oldValue) }
    }

    /// The pull request creation form's fields; the template loads
    /// from the repository on reload when the form shows.
    var prTitle = "" {
        didSet { saveDraft(afterDelay: true) }
    }

    var prBody = "" {
        didSet { saveDraft(afterDelay: true) }
    }

    var prTemplate = "" {
        didSet { saveDraft(afterDelay: true) }
    }

    /// The labels the pull request opens with, from the repository's
    /// own; empty until picked.
    var prLabels: [String] = [] {
        didSet { saveDraft() }
    }

    var prIsDraft = false {
        didSet { saveDraft() }
    }

    var items: [WorktreeItem] {
        didSet {
            // The sidebar's poll may have fetched a fresher summary
            // into the shared cache since these rows were painted.
            repaintFromCache()
            reverifyBranchFacts(from: oldValue)
        }
    }
}
