import SanductorData
import SanductorDomain
import TerminalUI

/// Cleanup after a merge, split from the model body for length: the
/// merge-safe path behind the single and batch cleanup actions.
public extension DashboardModel {
    internal func keptMerge(for item: WorktreeItem) -> Int? {
        _ = pullRequestCacheGeneration
        guard let number = store.load().keptMerges[SidebarTarget(item.worktree)] else {
            return nil
        }

        // A merged PR ages out of the sidebar after thirty days. The user's choice survives it.
        if let current = pullRequest(for: item), current.number != number || current.state != "MERGED" {
            return nil
        }
        return number
    }

    internal func setKeepAfterMerge(_ keep: Bool, for item: WorktreeItem, number: Int) {
        guard deletingPaths.contains(item.id) == false,
              groups.group(holding: item)?.items.contains(where: { $0.worktree == item.worktree }) == true
        else {
            return
        }

        if keep {
            guard let summary = pullRequest(for: item), summary.state == "MERGED", summary.number == number,
                  unfinishedMergeBranches(for: item).isEmpty
            else {
                return
            }
        } else if keptMerge(for: item) != number {
            return
        }

        do {
            try store.updatePersisting { $0.keptMerges[SidebarTarget(item.worktree)] = keep ? number : nil }
            pullRequestCacheDidChange()
        } catch {
            report(error.localizedDescription)
        }
    }

    /// Cleans unused merged branches and refreshes the sidebar.
    func cleanUpBranches(repository: Repository) async {
        do {
            let cleanup = try await service.cleanUpBranches(repository: repository)
            for failure in cleanup.failures {
                ErrorLog.shared.report(failure)
            }
            if cleanup.deleted.isEmpty == false || cleanup.failures.isEmpty {
                ErrorLog.shared.note(
                    cleanup.deleted.isEmpty ? "No unused merged branches to delete."
                        : "Deleted merged branches: " + cleanup.deleted.joined(separator: ", ") + ".",
                    about: repository.name,
                )
            }
            await refresh()
        } catch {
            ErrorLog.shared.report(error.localizedDescription)
        }
    }

    /// Deletes a repository's checkout from disk; the sidebar only
    /// offers it while `deletionBlocker` is nil and the service
    /// checks again. The path joins `deletingPaths` so the header
    /// greys out the moment the click lands.
    func deleteRepository(_ repository: Repository) async {
        guard deletingPaths.insert(repository.path).inserted else {
            ErrorLog.shared.report(
                "Cannot delete the repository while cleanup is in progress. Try again when it finishes.",
                about: repository.name,
            )
            return
        }

        defer { deletingPaths.remove(repository.path) }
        if selection?.worktree.repositoryPath == repository.path {
            selection = nil
        }
        do {
            try await service.deleteRepository(repository)
            await refresh()
        } catch {
            ErrorLog.shared.report(error.localizedDescription)
        }
    }

    /// Takes a placeholder row out of the sidebar and out of the
    /// snapshot the next launch paints from, so a creation that
    /// failed leaves nothing behind to click.
    func forgetPlaceholder(_ worktree: Worktree) {
        launchFailures[worktree.path] = nil
        groups = Self.forgetting(worktree.path, in: groups)
        cacheSidebar(groups)
    }

    /// The rows without the one at a path, which is all forgetting a
    /// placeholder is.
    static func forgetting(_ path: String, in groups: [RepositoryGroup]) -> [RepositoryGroup] {
        groups.map { group in
            var kept = group
            kept.items = group.items.filter { $0.worktree.path != path }
            return kept
        }
    }

    /// Tidies a worktree whose pull request has merged, merge-safely:
    /// a real worktree is removed only when it is clean and its branch
    /// is fully on the base branch, otherwise the refusal comes back
    /// for the caller to show; the main checkout is
    /// returned to the default branch with the merged branch safely
    /// deleted. The explicit, confirmed Delete worktree action can discard work.
    @discardableResult
    func cleanUp(item: WorktreeItem) async -> SessionService.CleanupRefusal? {
        guard keptMerge(for: item) == nil, deletingPaths.insert(item.id).inserted else {
            return .unverified
        }

        defer { deletingPaths.remove(item.id) }
        if item.worktree.path == item.worktree.repositoryPath {
            let report = await service.cleanUpAfterMerge(
                worktree: item.worktree,
                mergedBranch: item.worktree.branch,
                knownBranches: knownStackBranches(for: item),
            )
            for note in report.notes {
                ErrorLog.shared.note(note)
            }
            for failure in report.failures {
                ErrorLog.shared.report(failure)
            }
            if report.unfinishedBranches.isEmpty == false {
                return keepUnfinishedStack(report.unfinishedBranches, for: item)
            }
            await refresh()
            return nil
        }

        guard let baseRef = baseRef(for: item) else {
            ErrorLog.shared.report(
                "Cannot tell whether \(item.worktree.branch) is merged: the repository has no default branch",
            )
            return .unverified
        }

        do {
            let refusal = try await service.cleanUpMergedWorktree(
                item: item, baseRef: baseRef, knownBranches: knownStackBranches(for: item),
            ) { message in
                await ErrorLog.shared.report(message)
            }
            if case let .unfinishedStack(branches) = refusal {
                return keepUnfinishedStack(branches, for: item)
            }
            if refusal == nil {
                if selection?.id == item.id {
                    selection = nil
                }
                await refresh()
            }
            return refusal
        } catch {
            ErrorLog.shared.report(error.localizedDescription)
            return .unverified
        }
    }

    /// The remote default branch ref a worktree's branch merges into,
    /// nil when the repository's default is unknown.
    func baseRef(for item: WorktreeItem) -> String? {
        groups.group(holding: item)?
            .defaultBranch
            .map { "origin/" + $0 }
    }

    /// Whether a main checkout sits on a branch other than its
    /// repository's default, the only state in which cleaning it up
    /// after a merge means anything; false when the default is
    /// unknown, so the offer never appears on a guess.
    func isOffDefaultBranch(_ item: WorktreeItem) -> Bool {
        guard item.worktree.path == item.worktree.repositoryPath,
              let group = groups.group(holding: item),
              let defaultBranch = group.defaultBranch
        else {
            return false
        }

        return item.worktree.branch != defaultBranch
    }
}
