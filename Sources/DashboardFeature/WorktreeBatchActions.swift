import SanductorDomain
import SwiftUI

struct WorktreeBatchActions: View {
    // MARK: Internal

    let items: [WorktreeItem]
    let model: DashboardModel
    /// Hands the worktrees to delete to the sidebar, which confirms
    /// first: a menu cannot hold the dialog.
    let onDelete: ([WorktreeItem]) -> Void
    let onBlock: () -> Void

    var body: some View {
        Group {
            action(.refresh)
            Divider()
            action(.fetch)
            action(.fetchAndReset)
                .hoverHelp("Hard-reset selected main checkouts to origin's default branch; local changes are lost")
            Divider()
            Button("Block " + String(items.count) + " worktrees…", action: onBlock)
            let selection = WorktreeBlockSelection(items: items, model: model)
            if selection.blocks.isEmpty == false {
                Button("Remove blocks (" + String(selection.blocks.count) + ")") {
                    if let error = model.editBlocks(nil, targets: selection.targets, replacing: selection.blocks) {
                        model.report(error)
                    }
                }
            }
            Divider()
            action(.cleanUp)
                .hoverHelp("Clean up merged work only; dirty or unmerged worktrees are left alone")
            Divider()
            action(.delete)
                .hoverHelp("Force-delete the selected worktrees and their branches after confirming what would be lost")
        }
        .disabled(model.batchAction != nil)
    }

    // MARK: Private

    private func action(_ action: WorktreeBatchAction) -> some View {
        let targets = model.batchItems(for: action, in: items)
        let count = targets.count
        let unit =
            switch action {
            case .fetch,
                 .refresh:
                count == 1 ? " repository" : " repositories"

            case .fetchAndReset:
                count == 1 ? " main checkout" : " main checkouts"

            case .cleanUp,
                 .delete:
                count == 1 ? " worktree" : " worktrees"
            }
        let role: ButtonRole? = action == .delete ? .destructive : nil
        return Button(action.rawValue + " (" + String(count) + unit + ")", role: role) {
            if action == .delete {
                onDelete(targets)
            } else {
                Task {
                    await model.performBatch(action, items: items)
                }
            }
        }
        .disabled(count == 0)
    }
}
