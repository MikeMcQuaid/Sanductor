import SanductorData
import TerminalUI

/// The menu and the footer commit the same selection.
extension ReviewView {
    func commitOutstanding(model: ReviewModel) async {
        guard model.hasSomethingToCommit else {
            model.setStatus("Select changes to commit in Uncommitted.")
            return
        }

        if model.selections.isEmpty == false {
            await model.commitSelected()
            return
        }

        model.isWriting = true
        defer { model.isWriting = false }
        do {
            try await service.commitOutstanding(
                worktreePath: worktreePath,
                paths: model.pathsToCommit,
                message: model.commitMessage,
            )
            model.excludedFromCommit = []
            await model.reload()
            UtilityTabTarget.requestSidebarRefresh()
        } catch {
            model.report(error.localizedDescription)
        }
    }

    /// Adds what is ticked to the last commit rather than making a
    /// new one.
    func amendOutstanding(model: ReviewModel) async {
        guard model.hasSomethingToCommit else {
            model.setStatus("Nothing ticked to add to the last commit.")
            return
        }

        if model.selections.isEmpty == false {
            await model.commitSelected(amending: true)
            return
        }

        model.isWriting = true
        defer { model.isWriting = false }
        do {
            try await service.amendOutstanding(worktreePath: worktreePath, paths: model.pathsToCommit)
            model.excludedFromCommit = []
            await model.reload()
            // The tip moved: Push reads it on this reading rather
            // than on the next poll.
            UtilityTabTarget.requestSidebarRefresh()
        } catch {
            model.report(error.localizedDescription)
        }
    }
}
