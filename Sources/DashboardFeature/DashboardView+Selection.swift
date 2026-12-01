import SanductorDomain
import SanductorInterface
import SwiftUI

extension DashboardView {
    @ViewBuilder var selectionBar: some View {
        if let progress = model.batchProgress {
            HStack {
                ProgressView().controlSize(.small)
                Text(progress).interfaceFont(.caption)
            }
            .padding(Self.listPadding)
        } else if model.selectedItems.count > 1 {
            HStack {
                Menu(String(model.selectedItems.count) + " selected") {
                    WorktreeBatchActions(
                        items: model.selectedItems,
                        model: model,
                        onDelete: { pendingBatchDelete = $0 },
                        onBlock: { pendingBlock = WorktreeBlockSelection(items: model.selectedItems, model: model) },
                    )
                }
                .menuStyle(.borderlessButton)
                Spacer(minLength: 0)
                Button("Clear selection", systemImage: "xmark") { model.selectedWorktreePaths = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .help("Return to the open worktree")
            }
            .interfaceFont(.caption)
            .padding(Self.listPadding)
        }
    }
}

// MARK: - BatchDeleteConfirmation

/// Confirms the forced deletion of several selected worktrees once,
/// naming which branches lose what before anything goes.
struct BatchDeleteConfirmation: ViewModifier {
    // swiftlint:disable:next discouraged_optional_collection
    @Binding var pending: [WorktreeItem]?

    let model: DashboardModel

    func body(content: Content) -> some View {
        // Read here rather than in the dialog's closures, so a refresh
        // while it is open redraws the warning.
        let shown = pending.map(model.currentRows)
        let count = shown?.count ?? 0
        content.confirmationDialog(
            "Delete " + String(count) + (count == 1 ? " worktree and its branch?" : " worktrees and their branches?"),
            isPresented: Binding(
                get: { pending != nil },
                set: { shown in
                    if shown == false {
                        pending = nil
                    }
                },
            ),
            titleVisibility: .visible,
            presenting: shown,
        ) { items in
            let noun = items.count == 1 ? " worktree and branch" : " worktrees and branches"
            Button("Delete " + String(items.count) + noun, role: .destructive) {
                pending = nil
                Task {
                    await model.performBatch(.delete, items: items)
                }
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: { items in
            Text(model.deletionWarning(for: items))
        }
    }
}
