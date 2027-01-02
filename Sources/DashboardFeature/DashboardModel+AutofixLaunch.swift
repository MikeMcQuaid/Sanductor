import Observation
import SanductorData
import SanductorDomain

public extension DashboardModel {
    /// Gives a loop about to start an agent to send its fixes to, and
    /// answers why it could not. Resuming stays with the window, which
    /// narrates it. A loop with no worktree to work in starts nothing
    /// and waits for one. An agent already on its way is waited for: a
    /// second launch under that session's name would kill it.
    func startAutofixAgent(
        for state: PullRequestAutomation,
        branch: String?,
        resume: (WorktreeItem) async -> Void,
    ) async -> String? {
        var isLive = false
        if let path = itemWithoutAgent(for: state, branch: branch)?.worktree.path {
            isLive = await service.hasLiveSession(worktreePath: path)
        }
        // Nothing suspends between this check and a launch marking
        // itself, so of two clicks the second waits for the first.
        if isStartingAgent(for: state, branch: branch) {
            for await isStarting in Observations({ self.isStartingAgent(for: state, branch: branch) })
                where isStarting == false
            {
                break
            }
        } else if isLive {
            await refreshUntil { _ in itemWithoutAgent(for: state, branch: branch) == nil }
        } else if let item = itemWithoutAgent(for: state, branch: branch) {
            if item.pastSessions.isEmpty == false || service.hasRecordedSession(worktreePath: item.worktree.path) {
                await resume(item)
            } else {
                let (agent, options) = Self.lastLaunchChoice
                await launchAgent(in: item.worktree, prompt: "", agent: agent, options: options, reveals: false)
            }
        }
        return itemWithoutAgent(for: state, branch: branch).map { item in
            "Could not start an agent on " + item.worktree.branch + ". See Messages for why."
        }
    }

    private func itemWithoutAgent(for state: PullRequestAutomation, branch: String?) -> WorktreeItem? {
        guard let item = SessionService.automationItem(state, headBranch: branch, groups: groups),
              item.isPlaceholder == false, deletingPaths.contains(item.worktree.path) == false,
              item.session?.status != .running
        else {
            return nil
        }

        return item
    }

    /// Whether any surface is launching or resuming an agent for the
    /// loop. One started from its pull request has no worktree yet.
    private func isStartingAgent(for state: PullRequestAutomation, branch: String?) -> Bool {
        if let repository = groups.first(where: { $0.repository.path == state.repositoryPath })?.repository,
           isLaunching(pullRequest: state.number, in: repository)
        {
            return true
        }

        return itemWithoutAgent(for: state, branch: branch).map { item in
            launchProgresses[item.worktree.path] != nil || resumingPaths.contains(item.worktree.path)
        } ?? false
    }
}
