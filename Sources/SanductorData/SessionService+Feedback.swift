import Foundation
import SanductorDomain

public extension SessionService {
    /// Copies one attachment into shared storage and registers it for expiry.
    func stageDroppedFile(_ attachment: PromptAttachment) throws -> String {
        switch attachment {
        case let .file(url):
            try stageDroppedFile(named: url.lastPathComponent) { destination in
                let source = url.resolvingSymlinksInPath()
                guard try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
                    throw CocoaError(.fileReadNoSuchFile)
                }

                try FileManager.default.copyItem(at: source, to: destination)
            }

        case let .image(data, name):
            try stageDroppedFile(named: name) { try data.write(to: $0, options: .withoutOverwriting) }
        }
    }

    private func stageDroppedFile(named name: String, write: (URL) throws -> Void) throws -> String {
        let directory = paths.sharedWorkspace + "/tmp"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let destination = directory + "/drop-" + UUID().uuidString + "-" + URL(fileURLWithPath: name).lastPathComponent
        do {
            try write(URL(fileURLWithPath: destination))
            try PromptPayload.track(destination, store: store, attempt: nil)
        } catch {
            try? FileManager.default.removeItem(atPath: destination)
            throw error
        }
        return destination
    }

    /// Prepares feedback for the existing agent composer without truncating it.
    func promptForPasting(_ text: String) throws -> String {
        try PromptPayload.prepare(text, paths: paths, store: store)
    }

    /// Shared with the Checks pane's per-PR output selection.
    func includesOptionalChecks(_ state: PullRequestAutomation) -> Bool {
        store.load().includeOptionalCheckLogs[AppMetadata.threadsKey(
            repositoryPath: state.repositoryPath, number: state.number,
        )] ?? false
    }

    /// Changes the shared Checks and Autofix preference for this PR.
    func setIncludesOptionalChecks(_ include: Bool, for state: PullRequestAutomation) throws {
        try store.updatePersisting { metadata in
            metadata.includeOptionalCheckLogs[AppMetadata.threadsKey(
                repositoryPath: state.repositoryPath, number: state.number,
            )] = include
        }
    }

    /// Worktree-local loops and PR loops share one ledger with distinct identities.
    func feedbackState(
        repositoryPath: String,
        worktreePath: String?,
        summary: PullRequestSummary?,
    ) -> PullRequestAutomation {
        let url = summary?.url ?? "local:" + (worktreePath ?? repositoryPath)
        let metadata = store.load()
        if let saved = metadata.pullRequestAutomation[PullRequestAutomation.key(for: url)] {
            return saved
        }
        var state = PullRequestAutomation(repositoryPath: repositoryPath, number: summary?.number ?? 0, url: url)
        state.feedbackWorktreePath = worktreePath
        if let worktreePath {
            state.reviewer = metadata.localReviews[worktreePath]?.reviewer
                ?? localReviewer(worktreePath: worktreePath)
        }
        if summary == nil {
            state.localWorktreePath = worktreePath
        }
        return state.applying(metadata.repositoryFeedbackDefaults[repositoryPath])
    }

    /// Reads only the shared in-memory preferences.
    func currentFeedback(_ fallback: PullRequestAutomation) -> PullRequestAutomation {
        let metadata = store.load()
        return metadata.pullRequestAutomation[PullRequestAutomation.key(for: fallback.url)]
            ?? fallback.applying(metadata.repositoryFeedbackDefaults[fallback.repositoryPath])
    }

    /// Persists a user selection before any collector or agent sees it.
    func updateFeedback(_ state: PullRequestAutomation, change: (inout PullRequestAutomation) -> Void) throws {
        try store.updatePersisting { value in
            let key = PullRequestAutomation.key(for: state.url)
            var current = value.pullRequestAutomation[key]
                ?? state.applying(value.repositoryFeedbackDefaults[state.repositoryPath])
            let previous = current
            change(&current)
            value.pullRequestAutomation[key] = current
            if current.autofixCI, previous.autofixCI == false, current.number > 0 {
                value.fetchedAt.removeValue(forKey: PullRequestStore.summaryKey(
                    repositoryPath: current.repositoryPath, number: current.number,
                ))
            }
            if current.reviewer != previous.reviewer || current.reviewBot != previous.reviewBot {
                value.repositoryFeedbackDefaults[current.repositoryPath] = RepositoryFeedbackDefaults(
                    reviewer: current.reviewer, reviewBot: current.reviewBot,
                )
            }
        }
    }

    /// Finds the PR for the checked-out branch using the existing listing cache.
    func feedbackSummary(repositoryPath: String, worktreePath: String) async throws -> PullRequestSummary? {
        guard let branch = await git.currentBranch(worktreePath: worktreePath) else {
            return nil
        }

        return try await pullRequests.listing(repositoryPath: repositoryPath, scope: .branch(branch))
            .first { $0.state == "OPEN" }
    }

    /// An interrupted collection needs an explicit retry, never a hidden rerun.
    func recoverFeedback(_ state: PullRequestAutomation) async throws {
        guard state.collection?.isPending == true,
              await feedbackCollector.isRunning(PullRequestAutomation.key(for: state.url)) == false
        else {
            return
        }

        try updateFeedback(state) { value in
            value.collection?.isPending = false
            value.collection?.failure = "Feedback collection was interrupted. Choose Review to retry."
            value.lastResult = value.collection?.failure ?? ""
            value.pending = ""
            if value.isAutomatic {
                value.loopResult = .failed
            }
            value.isAutomatic = false
        }
    }
}
