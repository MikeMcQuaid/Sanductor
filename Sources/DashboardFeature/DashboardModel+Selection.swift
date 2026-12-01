import Foundation
import SanductorDomain

extension DashboardModel {
    var selectedItems: [WorktreeItem] {
        visibleGroups.flatMap(\.items).filter { isSelected($0) }
    }

    func isSelected(_ item: WorktreeItem) -> Bool {
        selectedWorktreePaths?.contains(item.id) ?? (selection?.id == item.id)
    }

    /// A plain click opens the row; Cmd-click toggles it in the
    /// selection; Shift-click, given the rows in the order the sidebar
    /// shows them, adds every row from the open worktree to this one.
    func selectSidebar(_ item: WorktreeItem, extending: Bool, through rows: [WorktreeItem] = []) {
        guard batchAction == nil, deletingPaths.contains(item.id) == false else {
            return
        }

        let deleting = deletingPaths
        let isSelectable = { (row: WorktreeItem) in
            row.worktree.isHostDirectory == false && row.isPlaceholder == false && deleting.contains(row.id) == false
        }
        guard extending || rows.isEmpty == false, isSelectable(item) else {
            select(item)
            return
        }

        var paths = Set(selectedItems.filter(isSelectable).map(\.id))
        if let anchor = selection,
           let start = rows.firstIndex(where: { $0.id == anchor.id }),
           let end = rows.firstIndex(where: { $0.id == item.id })
        {
            paths.formUnion(rows[min(start, end) ... max(start, end)].filter(isSelectable).map(\.id))
        } else if paths.contains(item.id), rows.isEmpty {
            paths.remove(item.id)
        } else {
            paths.insert(item.id)
        }
        selectedWorktreePaths = paths
    }

    /// The worktree rows in the order the sidebar shows them, without
    /// those in collapsed repositories or status groups: what a
    /// Shift-click range runs along.
    func shownRows(
        in mode: SidebarMode, sortedBy sort: RepositorySort, isExpanded: (String) -> Bool,
    ) -> [WorktreeItem] {
        switch mode {
        case .repository:
            repositoryGroups(sortedBy: sort).filter { isExpanded($0.repository.path) }.flatMap(\.items)

        case .status:
            statusGroups.filter { UserDefaults.standard.bool(forKey: $0.status.collapsedKey) == false }
                .flatMap(\.items)
        }
    }

    func actionItems(for item: WorktreeItem) -> [WorktreeItem] {
        if isSelected(item) {
            selectedItems
        } else {
            [item]
        }
    }

    func editBlocks(_ block: WorkBlock?, targets: [SidebarTarget], replacing previous: [WorkBlock]) -> String? {
        guard targets.allSatisfy(sidebarTargets.contains) else {
            return "A selected worktree or branch has changed. Refresh and try again."
        }

        do {
            try service.editWorkBlocks(
                saving: block.map { template in
                    targets.map { WorkBlock(target: $0, scope: template.scope, dependency: template.dependency) }
                } ?? [],
                removing: block == nil ? previous : [],
                groups: groups,
            )
            updateWorkBlocks()
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
