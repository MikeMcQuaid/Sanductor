import SanductorData
import SanductorDomain
import TerminalUI

// MARK: - WorktreeBatchAction

enum WorktreeBatchAction: String {
    case refresh = "Refresh"
    case fetch = "Fetch"
    case fetchAndReset = "Fetch and Reset"
    case cleanUp = "Clean up after merge"
    case delete = "Delete"
}

// MARK: - DashboardModel

extension DashboardModel {
    func batchItems(for action: WorktreeBatchAction, in items: [WorktreeItem]) -> [WorktreeItem] {
        var repositories = Set<String>()
        return items.filter { item in
            guard item.isPlaceholder == false, item.worktree.isHostDirectory == false,
                  deletingPaths.contains(item.id) == false
            else {
                return false
            }

            switch action {
            case .fetch,
                 .refresh:
                return repositories.insert(item.worktree.repositoryPath).inserted

            case .fetchAndReset:
                return item.worktree.path == item.worktree.repositoryPath

            case .cleanUp:
                return keptMerge(for: item) == nil
                    && (item.worktree.path != item.worktree.repositoryPath || isOffDefaultBranch(item))

            case .delete:
                return item.worktree.path != item.worktree.repositoryPath
            }
        }
    }

    func performBatch(_ action: WorktreeBatchAction, items: [WorktreeItem]) async {
        guard action != .delete else {
            await delete(items: items)
            return
        }
        guard batchAction == nil else {
            return
        }

        let targets = batchItems(for: action, in: items)
        batchAction = action
        defer { batchAction = nil; batchProgress = nil }
        for (index, item) in targets.enumerated() {
            batchProgress = action.rawValue + " (" + String(index + 1) + "/" + String(targets.count) + ")"
            // A preceding action may have refreshed or removed another selected row.
            guard groups.flatMap(\.items).contains(where: { $0.worktree == item.worktree }) else {
                report(item.worktree.branch + " changed or disappeared, so it was left alone.")
                continue
            }

            switch action {
            case .refresh:
                await refreshRepository(path: item.worktree.repositoryPath)

            case .fetch:
                await fetch(item: item)

            case .fetchAndReset:
                await fetchAndReset(item: item)

            case .cleanUp:
                if let refusal = await cleanUp(item: item), refusal == .dirty || refusal == .unmerged {
                    ErrorLog.shared.note(
                        item.worktree.branch + " was left alone: "
                            + (refusal == .dirty ? "uncommitted changes." : "not confirmed merged."),
                        about: item.worktree.repositoryName,
                    )
                }

            case .delete:
                // Handled above: deleting locks only its own rows.
                break
            }
        }
    }

    /// Deletes worktrees one after another the way deleting one does:
    /// every row fades and leaves the selection at once, and the rest
    /// of the sidebar stays usable while they go. Every agent stops
    /// before the first removal, so the later worktrees cannot gain
    /// work while they wait, and each goes as it was when the
    /// deletion was confirmed, as a single deletion does.
    func delete(items: [WorktreeItem]) async {
        let targets = batchItems(for: .delete, in: items)
        let paths = Set(targets.map(\.id))
        deletingPaths.formUnion(paths)
        selectedWorktreePaths = nil
        if let open = selection, paths.contains(open.id) {
            selection = nil
        }
        for item in targets where item.isPlaceholder == false {
            await service.stopSession(of: item)
        }
        for item in targets {
            defer { deletingPaths.remove(item.id) }
            guard groups.flatMap(\.items).contains(where: { $0.worktree == item.worktree }) else {
                report(item.worktree.branch + " changed or disappeared, so it was left alone.")
                continue
            }

            await deleteHeld(item)
        }
    }

    /// The sidebar's latest reading of each row, so a dialog held open
    /// across a refresh warns about what is there now, as the
    /// single-row dialog does by redrawing with its row; a row no
    /// longer listed keeps its last reading.
    func currentRows(_ items: [WorktreeItem]) -> [WorktreeItem] {
        let rows = groups.flatMap(\.items)
        return items.map { item in rows.first { $0.id == item.id } ?? item }
    }

    /// The deletion itself, for a path its caller already holds in
    /// `deletingPaths`.
    func deleteHeld(_ item: WorktreeItem) async {
        // Deselect immediately: the detail pane must not keep
        // showing, or allow re-entering, a worktree mid-deletion.
        if selection?.id == item.id {
            selection = nil
        }
        guard item.isPlaceholder == false else {
            // Nothing was ever created under `.pending`: the row is
            // a drawing of work that failed to start, and asking git
            // to remove it reported a missing file and a missing
            // branch, neither of which meant anything.
            forgetPlaceholder(item.worktree)
            return
        }

        do {
            try await service.deleteWorktree(item: item)
            await refresh()
        } catch {
            ErrorLog.shared.report(error.localizedDescription, about: item.worktree.repositoryName)
        }
    }

    /// Names exactly what forcing the deletion would destroy, so the
    /// choice is never made on a generic warning; several worktrees
    /// name the branch behind each loss.
    func deletionWarning(for items: [WorktreeItem], refusal: SessionService.CleanupRefusal? = nil) -> String {
        let isSingle = items.count == 1
        let dirty = items.filter { $0.isDirty || refusal == .dirty }
        let unmerged = items.filter { refusal == .unmerged || ($0.aheadOfDefault ?? 0) > 0 }
        let unchecked = items.filter { refusal != .unmerged && $0.aheadOfDefault == nil }
        let losses = [
            (dirty, isSingle ? "its uncommitted changes" : "uncommitted changes"),
            (unmerged, "commits not on the default branch"),
        ]
        .filter { $0.0.isEmpty == false }
        .map { affected, loss in
            isSingle ? loss : loss + " in " + affected.map(\.worktree.branch).joined(separator: ", ")
        }
        let loss =
            if losses.isEmpty {
                isSingle ? "The worktree and its branch are removed." : "The worktrees and their branches are removed."
            } else {
                "This permanently discards " + losses.joined(separator: " and ") + "."
            }
        let check =
            if unchecked.isEmpty {
                ""
            } else if isSingle {
                " Whether it has commits outside the default branch could not be checked."
            } else {
                " Commits outside the default branch could not be checked in "
                    + unchecked.map(\.worktree.branch).joined(separator: ", ") + "."
            }
        var remaining = [String]()
        for branch in items.flatMap(unfinishedMergeBranches(for:)) where remaining.contains(branch) == false {
            remaining.append(branch)
        }
        let stack = remaining.isEmpty ? "" : " Unfinished stack branches: " + remaining.joined(separator: ", ") + "."
        return loss + check + stack + " Conversations stay readable on the repository page."
    }
}
