import Foundation
import SanductorDomain

// MARK: - PinnedDescription

/// The last published head checked for this PR's opt-in reset.
public struct PinnedDescription: Codable, Equatable, Sendable {
    // MARK: Lifecycle

    public init(worktreePath: String, head: String?, template: String? = nil) {
        self.worktreePath = worktreePath
        self.head = head
        self.template = template
    }

    // MARK: Public

    public let worktreePath: String
    public var head: String?
    /// Empty for a known absence. A nil template still needs resolving before an edit.
    public var template: String?
}

extension SessionService {
    /// Only the current form can inherit a template. A historical revision must stand on its own.
    public func pullRequestTemplate(at path: String, revision: String? = nil) async -> String? {
        if revision == nil, let template = GitHubClient.pullRequestTemplate(in: path) {
            return template
        }
        for candidate in GitHubClient.templatePaths {
            if let template = await trackedFile(worktreePath: path, path: candidate, revision: revision ?? "HEAD") {
                return template
            }
        }
        guard revision == nil, let name = try? await git.readFullName(at: path),
              let owner = name.split(separator: "/").first, name.hasSuffix("/.github") == false
        else {
            return nil
        }

        let template = await pullRequests.defaultTemplate(owner: String(owner))
        return template?.isEmpty == false ? template : nil
    }

    func refreshPinnedDescriptions(
        repositoryPath: String? = nil,
        branches: Set<String> = [],
        pinByDefault: Bool = AppSettings.pinDescriptionsByDefault,
    ) async {
        for (key, state) in store.load().pullRequestAutomation {
            guard let pin = state.pinnedDescription, state.descriptionPinOverridden || pinByDefault,
                  repositoryPath == nil || repositoryPath == state.repositoryPath
            else {
                continue
            }

            let cached = pullRequests.cachedSummary(repositoryPath: state.repositoryPath, number: state.number)
            if let cached, branches.isEmpty == false, branches.contains(cached.headBranch) == false {
                continue
            }
            // A settled lower branch may have no worktree to refresh its head in the sidebar.
            if state.descriptionPinOverridden == false, branches.isEmpty, let cached,
               cached.state == "OPEN", cached.headCommit == pin.head,
               pullRequests.due(
                   PullRequestStore.summaryKey(repositoryPath: state.repositoryPath, number: state.number),
                   interval: PullRequestStore.backgroundInterval,
               ) == false
            {
                continue
            }

            await feedbackCollector.start("description#" + key) {
                do {
                    guard let summary = try await automationSummary(state, fresh: branches.isEmpty == false),
                          state.matches(summary), branches.isEmpty || branches.contains(summary.headBranch)
                    else {
                        return
                    }

                    try await resetPinnedDescription(pin, state: state, summary: summary)
                } catch {
                    PerformanceLog.recordMessage(
                        "Checking pinned PR description: " + error.localizedDescription,
                        isError: true,
                    )
                }
            }
        }
    }

    private func resetPinnedDescription(
        _ pin: PinnedDescription, state: PullRequestAutomation, summary: PullRequestSummary,
    ) async throws {
        let draftKey = state.repositoryPath + "#" + summary.headBranch + "#" + String(summary.number)
        if ["MERGED", "CLOSED"].contains(summary.state) {
            try rememberPin(nil, replacing: pin, state: state)
            return
        }
        guard summary.state == "OPEN", let head = summary.headCommit, pin.head != head else {
            return
        }

        let worktree = Worktree(
            repositoryName: "",
            repositoryPath: state.repositoryPath,
            branch: summary.headBranch,
            path: pin.worktreePath,
        )
        var next = pin
        next.head = head
        // Discovering a previously unknown PR head is not itself a push.
        if pin.head == nil, pullRequests.pushedTip(for: worktree) != head {
            try rememberPin(next, replacing: pin, state: state)
            return
        }
        guard summary.body != nil, store.load().pullRequestDrafts[draftKey] == nil,
              await git.commitHash(of: "refs/heads/" + summary.headBranch, worktreePath: pin.worktreePath) == head,
              try await pullRequests.listing(repositoryPath: state.repositoryPath, scope: .branch(summary.headBranch))
                  .contains(where: { $0.number == summary.number && $0.url == summary.url }),
              let range = await pinnedRange(for: worktree, summary: summary, head: head)
        else {
            return
        }

        let count = await commitCount(worktree: worktree, range: range)
        guard count > 0 else {
            return
        }

        let previous = try await pinnedTemplate(for: pin, url: summary.url)
        next.template = previous
        if count == 1 {
            if previous.isEmpty {
                next.template = try await committedTemplate(at: pin.worktreePath, revision: head) ?? ""
            }
            let commits = await commitMessages(worktree: worktree, range: range)
            guard commits.count == 1, let message = commits.first else {
                return
            }

            let text = try PullRequestFormDraft.resetText(message: message, summary: summary, template: next.template)
            if text.title != summary.title || text.body != summary.body {
                guard try await updatePinnedDescription(text, pin: pin, state: state, summary: summary) else {
                    return
                }
            }
        }
        try rememberPin(next, replacing: pin, state: state)
    }

    private func pinnedRange(for worktree: Worktree, summary: PullRequestSummary, head: String) async -> String? {
        let stack = await stack(for: worktree)
        guard stack.branches.contains(summary.headBranch) else {
            return nil
        }

        if let parent = stack.parent(of: summary.headBranch), parent != stack.base {
            return parent + ".." + head
        }
        guard summary.baseBranch.isEmpty == false else {
            return nil
        }

        return "refs/remotes/origin/" + summary.baseBranch + ".." + head
    }

    /// Resolve the published revision's template, including the owner's default, independently of local edits.
    public func pinnedTemplate(for pin: PinnedDescription, url: String) async throws -> String {
        if let template = pin.template {
            return template
        }
        if let previous = pin.head,
           let template = try await committedTemplate(at: pin.worktreePath, revision: previous)
        {
            return template
        }
        guard let name = GitHubRemote.fullName(ofURL: url), let owner = name.split(separator: "/").first else {
            throw SessionServiceError("The previous pinned PR template is unknown.")
        }

        if name.hasSuffix("/.github") {
            return ""
        }
        guard let template = await pullRequests.defaultTemplate(owner: String(owner)) else {
            throw SessionServiceError("Could not read the owner's PR template.")
        }

        return template
    }

    private func committedTemplate(at path: String, revision: String) async throws -> String? {
        let listing = try await git.git(
            ["ls-tree", "--name-only", "-z", revision, "--"] + GitHubClient.templatePaths, in: path,
        )
        let files = Set(listing.standardOutput.split(separator: "\0").map(String.init))
        for name in GitHubClient.templatePaths where files.contains(name) {
            let template = try await git.blob(worktreePath: path, path: name, revision: revision)
            if template.isEmpty == false {
                return template
            }
        }
        return nil
    }

    private func rememberPin(
        _ next: PinnedDescription?, replacing pin: PinnedDescription, state: PullRequestAutomation,
    ) throws {
        let key = PullRequestAutomation.key(for: state.url)
        try store.updatePersisting { metadata in
            if metadata.pullRequestAutomation[key]?.pinnedDescription == pin {
                metadata.pullRequestAutomation[key]?.pinnedDescription = next
            }
        }
    }

    private func updatePinnedDescription(
        _ text: (title: String, body: String),
        pin: PinnedDescription,
        state: PullRequestAutomation,
        summary: PullRequestSummary,
    ) async throws -> Bool {
        let key = PullRequestAutomation.key(for: state.url)
        let draftKey = state.repositoryPath + "#" + summary.headBranch + "#" + String(summary.number)
        guard let head = summary.headCommit,
              await git.commitHash(of: "refs/heads/" + summary.headBranch, worktreePath: pin.worktreePath) == head,
              let fresh = try await automationSummary(state, fresh: true), fresh.state == "OPEN", state.matches(fresh),
              fresh.headCommit == head, fresh.title == summary.title, fresh.body == summary.body,
              store.load().pullRequestDrafts[draftKey] == nil,
              state.descriptionPinOverridden || AppSettings.pinDescriptionsByDefault,
              store.load().pullRequestAutomation[key]?.pinnedDescription == pin
        else {
            return false
        }

        try await github.editPullRequest(
            repositoryPath: state.repositoryPath, number: state.number, title: text.title, body: text.body,
        )
        pullRequests.rememberSummary(
            repositoryPath: state.repositoryPath, summary: fresh.retitled(text.title, body: text.body),
        )
        pullRequests.invalidateListings(repositoryPath: state.repositoryPath)
        return true
    }
}
