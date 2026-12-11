import SanductorData
import SanductorDomain
import SwiftUI
import TerminalUI

// MARK: - PullRequestConversationPane

/// The conversation page: the back button and full header row over
/// the timeline.
struct PullRequestConversationPane: View {
    // MARK: Internal

    static let labelsPadding: CGFloat = 8

    let model: PullRequestsModel
    let summary: PullRequestSummary
    let stackDepth: Int

    let service: SessionService
    let worktreePath: String?
    let github: GitHubClient
    let repositoryPath: String
    let localReview: LocalReview?
    let localWorktreePath: String?
    let onToggleLocalResolved: (String) -> Void

    /// See `PullRequestConversationView.reloadToken`.
    let reloadToken: Int

    let onBack: () -> Void
    let onCopyComments: @MainActor () async -> Void
    let onOpenChecks: @MainActor () async -> Void
    let onResolvedChanged: @MainActor () async -> Void

    /// See `PullRequestConversationView.onThreadsChanged`.
    let onThreadsChanged: @MainActor (Int) -> Void
    let onReviewEventsChanged: @MainActor () -> Void

    var onAskBot: (@MainActor (ReviewBot) async -> Bool)?
    var requestableBots: Set = .init(ReviewBot.allCases)
    var reviewBot: ReviewBot?

    /// Toggles one label against GitHub the moment a menu item is
    /// clicked; declared before the lists so the call site's
    /// closure is never its final argument, which SwiftFormat
    /// would turn into a trailing closure it then mangles.
    let onToggleLabel: @MainActor (String) async -> Void

    /// The pull request's labels and the repository's.
    let labels: [String]
    let availableLabels: [String]

    var body: some View {
        VStack(spacing: 0) {
            header
            FeedbackStatusView(
                service: service, repositoryPath: repositoryPath, worktreePath: worktreePath, summary: summary,
            )
            if labels.isEmpty == false {
                LabelChips(picked: labels)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Self.labelsPadding)
                    .padding(.bottom, Self.labelsPadding)
            }
            Divider()
            checksAndConversation
        }
    }

    // MARK: Private

    private var feedback: some View {
        FeedbackView(
            service: service,
            repositoryPath: repositoryPath,
            worktreePath: worktreePath,
            summary: summary,
        )
        .id(summary.url)
    }

    /// The shared header with navigation, labels and autofix controls.
    private var header: some View {
        PullRequestHeaderRow(
            summary: summary,
            stackDepth: stackDepth,
            onBack: onBack,
            onCopyComments: onCopyComments,
            onOpenChecks: onOpenChecks,
            editModel: model,
            onAskBot: onAskBot,
            requestableBots: requestableBots,
            reviewBot: reviewBot,
            toolbarActions: AnyView(HStack(spacing: Self.labelsPadding) {
                LabelsRow(
                    picked: labels,
                    available: availableLabels,
                    isEnabled: availableLabels.isEmpty == false,
                    help: "Add or remove pull request labels",
                ) { label in
                    Task {
                        await onToggleLabel(label)
                    }
                }.menu
                feedback
            }),
        )
    }
}

// MARK: - PullRequestConversationView

/// A pull request's description, compact timeline and inline review threads.
struct PullRequestConversationView: View {
    // MARK: Internal

    let model: PullRequestsModel
    let summary: PullRequestSummary
    let github: GitHubClient
    let repositoryPath: String
    let number: Int

    /// The description already carried by the listing, shown before
    /// any fetch answers.
    let seededBody: String?

    let localReview: LocalReview?
    let localWorktreePath: String?
    let onToggleLocalResolved: (String) -> Void

    /// Changed by a refresh asked for by hand, which is what tells
    /// this pane to read its threads and comments again: they are
    /// its own state, and the number alone stays the same across a
    /// refresh of the pull request in view.
    let reloadToken: Int

    /// Runs after a resolve toggle, so the header and listed row
    /// refresh immediately.
    let onResolvedChanged: @MainActor () async -> Void

    /// Told how many conversations are unresolved whenever the
    /// threads change, which keeps the footer's copy button level
    /// with the timeline.
    let onThreadsChanged: @MainActor (Int) -> Void
    let onReviewEventsChanged: @MainActor () -> Void

    var body: some View {
        VStack(spacing: 0) {
            tabs
            Divider()
            ZStack {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: PullRequestTimeline.spacing) {
                        if isLoading, events.isEmpty, description.isEmpty, removals.isEmpty,
                           localReview?.threads.isEmpty != false
                        {
                            LaunchProgressView(
                                "Loading the conversation…",
                                waitingOn: "GitHub for the description, reviews and comments of #" + String(number),
                            )
                            .frame(maxWidth: .infinity, minHeight: Self.loadingHeight)
                        } else {
                            content
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Self.padding)
                }
                .hidden(showsChecks)
                .accessibilityHidden(showsChecks)
                if showsChecks {
                    PullRequestChecksView(model: model, summary: summary, filter: checkFilter)
                        .id(summary.url)
                }
            }
        }
        .environment(
            \.markdownRepositoryURL, URL(string: summary.url)?.deletingLastPathComponent().deletingLastPathComponent(),
        )
        .onChange(of: summary.url) { showsChecks = false }
        // Paint this PR's cached timeline while GitHub refreshes it.
        .task(id: [summary.url, String(reloadToken), String(automationGeneration)]) {
            isLoading = true
            defer { isLoading = false }
            let cached = model.pullRequests.cachedConversation(
                repositoryPath: repositoryPath, number: number, seededBody: seededBody,
            )
            conversation = cached
            threads = cached.reviewThreads
            await refresh()
        }
        .onChange(of: events) { onReviewEventsChanged() }
        .onChange(of: resolutionGeneration) {
            threads = model.pullRequests.applyingCachedResolutions(
                to: threads, repositoryPath: repositoryPath, number: number,
            )
        }
        .onChange(of: threads) { _, threads in
            onThreadsChanged(threads.count { $0.isResolved == false && $0.outsideDiffReviewID == nil })
            onReviewEventsChanged()
        }
    }

    // MARK: Private

    private static let padding: CGFloat = 8
    private static let loadingHeight: CGFloat = 120

    @AppStorage(UtilityTabTarget.pullRequestCacheKey)
    private var automationGeneration = 0
    @AppStorage(UtilityTabTarget.resolutionMarksKey)
    private var resolutionGeneration = 0

    @State private var conversation: PullRequestConversation?
    @State private var threads: [ReviewThread] = []
    @State private var isLoading = true
    @State private var showsChecks = false
    @State private var checkFilter: PullRequestCheckFilter = .init()

    /// What this read is, for holding its failures apart from every
    /// other repository's #n.
    private var readingWhat: String {
        "Conversation of #" + String(number) + " in " + URL(fileURLWithPath: repositoryPath).lastPathComponent
    }

    private var description: String {
        conversation?.body ?? seededBody ?? ""
    }

    private var events: [ReviewComment] {
        conversation?.events ?? []
    }

    private var removals: [MergeQueueRemoval] {
        var history = conversation?.queueRemovals ?? []
        if let current = summary.history?.queueRemoval {
            history = MergeQueueRemoval.history([current] + history)
        }
        return history.filter { $0.endedInMerge == false }
    }

    private var tabs: some View {
        HStack {
            Picker("Conversations and checks", selection: $showsChecks) {
                Text("Conversations").tag(false)
                Text(summary.checkDetails.map { "Checks (" + String($0.count) + ")" } ?? "Checks").tag(true)
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .labelsHidden()
            Spacer()
            if showsChecks {
                PullRequestCheckControlsView(model: model, summary: summary, filter: $checkFilter)
            } else {
                CopyReviewConversationsButton(
                    threads: threads + (localReview?.threads ?? []),
                    onResolve: { copied in
                        await model.resolveReviews(
                            summary,
                            threads: copied,
                            local: localWorktreePath.flatMap { path in localReview.map { (path, $0) } },
                        )
                    },
                    pendingResolution: { resolutionStatus($0) != nil },
                )
            }
        }
        .padding(Self.padding)
    }

    @ViewBuilder private var content: some View {
        timeline(description: description, events: events, removals: removals)
        if threads.isEmpty == false || localReview?.threads.isEmpty == false || isLoading {
            Divider()
        }
        // The loading state paints instantly; threads can take a
        // while behind the GraphQL round trip.
        if threads.isEmpty, isLoading {
            ProgressView().controlSize(.small)
        }
        ForEach(threads) { thread in
            ReviewThreadRow(
                thread: thread,
                onEdit: {
                    FileOpener.open(
                        relativePath: thread.path,
                        line: thread.line,
                        worktreePath: model.checkoutPath(for: summary),
                        showingIn: UserDefaults.standard.string(forKey: "selectedWorktreePath"),
                    )
                },
                onToggleResolved: { await toggleResolved(thread) },
                onToggleResolveOnPush: { await toggleResolveOnPush(thread) },
                resolutionStatus: resolutionStatus(thread),
            )
        }
        ForEach(localReview?.threads ?? []) { thread in
            ReviewThreadRow(
                thread: thread,
                onEdit: localWorktreePath.map { path in
                    { @MainActor @Sendable in
                        FileOpener.open(relativePath: thread.path, line: thread.line, worktreePath: path)
                    }
                },
                localReviewer: localReview?.reviewer,
                onToggleResolved: { onToggleLocalResolved(thread.id) },
                showsCodeContext: true,
            )
        }
        if removals.isEmpty, events.isEmpty, description.isEmpty, threads.isEmpty,
           localReview?.threads.isEmpty != false, isLoading == false
        {
            Text("No description or feedback yet.")
                .interfaceFont(.callout)
                .foregroundStyle(.secondary)
        }
    }

    /// Refreshes the conversation and keeps the last good read on failure.
    private func refresh(force: Bool = false) async {
        do {
            let answer = try await model.pullRequests.conversation(
                repositoryPath: repositoryPath,
                number: number,
                seededBody: seededBody,
                force: force,
            )
            guard Task.isCancelled == false else {
                return
            }

            if let failure = answer.graphQLFailure {
                PerformanceLog.recordMessage(
                    "Conversations fell back to REST (no resolve buttons): " + failure,
                    isError: false,
                )
            }
            conversation = answer
            threads = answer.reviewThreads
            ServiceStatus.shared.recordSuccess(doing: readingWhat)
        } catch {
            // The painted cache stays, and the next refresh is the
            // recovery: only a read that fails again is news.
            ServiceStatus.shared.record(failure: error, doing: readingWhat)
        }
    }

    private func resolutionStatus(_ thread: ReviewThread) -> String? {
        _ = automationGeneration
        _ = resolutionGeneration
        return model.pullRequests.resolutionStatus(pullRequestURL: summary.url, threadID: thread.resolveID)
    }

    private func toggleResolveOnPush(_ thread: ReviewThread) async {
        do {
            try await model.pullRequests.toggleResolveOnPush(
                repositoryPath: repositoryPath, summary: summary, thread: thread,
            )
            UtilityTabTarget.resolutionMarksChanged()
        } catch {
            ErrorLog.shared.report(error.localizedDescription)
        }
    }

    /// Flips one conversation's resolve state on GitHub, then
    /// refreshes the listing and the header above.
    private func toggleResolved(_ thread: ReviewThread) async {
        do {
            if thread.outsideDiffReviewID != nil {
                try model.pullRequests.setOutsideDiffResolved(
                    thread, resolved: thread.isResolved == false, repositoryPath: repositoryPath, number: number,
                )
                threads = model.pullRequests.applyingOutsideDiffResolutions(
                    to: threads, repositoryPath: repositoryPath, number: number,
                )
                UtilityTabTarget.resolutionMarksChanged()
                return
            }
            try await github.setThreadResolved(
                repositoryPath: repositoryPath,
                threadID: thread.resolveID,
                resolved: thread.isResolved == false,
            )
            if let failure = model.pullRequests.didSetThreadResolved(
                thread, repositoryPath: repositoryPath, number: number,
            ) {
                ErrorLog.shared.report(failure)
            }
            UtilityTabTarget.resolutionMarksChanged()
            await refresh(force: true)
            await onResolvedChanged()
        } catch {
            ErrorLog.shared.report(error.localizedDescription)
        }
    }
}
