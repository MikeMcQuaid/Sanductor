import AppKit
import SanductorData
import SanductorDomain
import SwiftUI
import TerminalUI

/// A worktree row's own menu: retrying a failed launch, refreshing,
/// copying, git and the two ways a worktree ends, grouped with
/// separators and the destructive one last.
struct WorktreeActions: View {
    // MARK: Internal

    let item: WorktreeItem
    let model: DashboardModel

    /// Runs the merge-safe cleanup, which offers the forced delete
    /// when it refuses; owned by the sidebar, which shows that
    /// confirmation. Deliberately not the last argument: a trailing
    /// closure after a multiline call fights the formatter.
    let onCleanUp: () async -> Void

    @Binding var pendingForceDelete: (path: String, refusal: SessionService.CleanupRefusal?)?

    /// The worktree whose stack is being looked over; the sidebar
    /// owns the popover, since a menu cannot hold one.
    @Binding var pendingStack: WorktreeItem?

    /// The worktree picking another branch; the sidebar owns this
    /// popover too.
    @Binding var pendingBranchSwitch: WorktreeItem?
    @Binding var pendingBlock: WorktreeBlockSelection?

    var body: some View {
        if model.launchFailure(for: item) != nil {
            Button("Retry") {
                Task {
                    await model.relaunch(for: item.worktree)
                }
            }
            .disabled(model.canRelaunch(item.worktree) == false)
            .hoverHelp("Start this failed launch again exactly as it was asked for")
            Divider()
        }
        Button("Refresh") {
            Task {
                await model.refreshRepository(path: item.worktree.repositoryPath)
            }
        }
        .hoverHelp("Ask GitHub about this repository's branches and merge queue now")
        BranchCleanupButton(
            repository: Repository(name: item.worktree.repositoryName, path: item.worktree.repositoryPath),
            model: model,
        )
        Divider()
        CopyBranchNameButton(item.worktree.branch)
            .hoverHelp("Copy this worktree's branch name")
        Button("Copy path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.worktree.path, forType: .string)
        }
        .hoverHelp("Copy this worktree's full path")
        ExternalEditorButton(path: item.worktree.path)
        if let pullRequest = model.pullRequest(for: item) {
            CopyPullRequestURLButton(pullRequest.url)
                .hoverHelp("Copy the URL of pull request #" + String(pullRequest.number))
        }
        Divider()
        Button("Fetch") {
            Task {
                await model.fetch(item: item)
            }
        }
        .hoverHelp("git fetch all remotes of this repository")
        if item.worktree.path == item.worktree.repositoryPath {
            Button("Fetch and Reset") {
                Task {
                    await model.fetchAndReset(item: item)
                }
            }
            .hoverHelp(
                "git fetch origin, then hard-reset to origin's default branch; local changes are lost",
            )
        }
        Button("Stack…") { pendingStack = item }
            .hoverHelp("Show which branches are stacked in this worktree, drop any that are not, or cut a new one")
        Button("Switch branch…") { pendingBranchSwitch = item }
            .disabled(model.groups.group(holding: item)?.canSwitchBranch(in: item.worktree) == false)
            .hoverHelp("Check out another local branch here; branches held by other worktrees are not offered")
        // The default branch is what every session starts from
        // anyway, and a row still being created has no branch yet.
        if item.worktree.path != item.worktree.repositoryPath, item.isPlaceholder == false,
           let group = model.groups.first(where: { $0.repository.path == item.worktree.repositoryPath }),
           item.worktree.branch != group.defaultBranch
        {
            let repository = group.repository
            Button("New session on this branch…") {
                model.openNewSession(for: repository, base: item.worktree.branch)
            }
            .hoverHelp("Start another agent in a new worktree whose branch is cut from this one, stacking on its work")
        }
        Divider()
        Button(model.block(for: item) == nil ? "Block…" : "Edit block…") {
            pendingBlock = WorktreeBlockSelection(items: [item], model: model)
        }
        .disabled(item.isPlaceholder)
        .hoverHelp("Wait for another worktree, issue or pull request, or record a manual blocker")
        // Cleanup is the merge-time tidy, offered by hand for merges
        // the poll has not noticed yet or made outside GitHub; on the
        // main checkout it only makes sense off the default branch.
        if item.worktree.path != item.worktree.repositoryPath || model.isOffDefaultBranch(item) {
            mergeActions
        }
        if item.worktree.path != item.worktree.repositoryPath {
            Divider()
            Button("Delete worktree", role: .destructive) { pendingForceDelete = (item.worktree.path, nil) }
                .hoverHelp("Force-deletes the worktree and branch after confirming what would be lost")
        }
    }

    // MARK: Private

    @ViewBuilder private var mergeActions: some View {
        if let number = model.keptMerge(for: item) {
            Button("Allow cleanup after merge") { model.setKeepAfterMerge(false, for: item, number: number) }
        } else {
            let remaining = model.unfinishedMergeBranches(for: item)
            if remaining.isEmpty, let summary = model.pullRequest(for: item), summary.state == "MERGED" {
                Button("Move to Done") { model.setKeepAfterMerge(true, for: item, number: summary.number) }
                    .hoverHelp("Keep this merged worktree and skip it during cleanup")
            }
            Button(remaining.isEmpty ? "Clean up after merge" : "Check unfinished stack before cleanup") {
                Task {
                    await onCleanUp()
                }
            }
            .hoverHelp(
                remaining.isEmpty == false ? "Unfinished branches: " + remaining.joined(separator: ", ")
                    : item.worktree.path == item.worktree.repositoryPath
                    ? "Return to the default branch and delete all unused merged branches; "
                    + "dirty checkouts are left alone"
                    : "Remove this clean, merged worktree and all unused merged branches; "
                    + "anything that would lose work asks first",
            )
        }
    }
}
