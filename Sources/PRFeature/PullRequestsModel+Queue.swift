import SanductorDomain
import TerminalUI

/// Queue membership can change without any git ref moving.
extension PullRequestsModel {
    func copyQueueFeedback(
        _ removal: MergeQueueRemoval, for summary: PullRequestSummary, to clipboard: ClipboardCopy,
    ) async -> Bool {
        do {
            let (commit, failures) = try await github.mergeQueueFailures(
                repositoryPath: repository.path, removalID: removal.id,
            )
            var sections = [
                feedbackPrefix(for: summary) + summary.url + " was removed from the merge queue at "
                    + removal.createdAt.ISO8601Format() + ".\n" + removal.description,
            ]
            if let commit {
                sections.append("Merge-group commit \(commit)")
                if failures.isEmpty {
                    sections.append("GitHub reports no failed checks on this commit.")
                }
            } else {
                sections.append("GitHub did not provide the merge-group commit.")
            }
            sections += try await Self.readLogs(failures, progress: nil) { check in
                var detail = "## " + check.name + " (" + check.statusDescription + ")"
                if check.link.isEmpty == false {
                    detail += "\n" + check.link
                }
                if check.canReadLog {
                    do {
                        let document = try await self.fetchCheckLog(check, true)
                        detail += "\n" + document.plainText(showTimestamps: false)
                    } catch {
                        detail += "\nLog unavailable: " + error.localizedDescription
                    }
                }
                return detail
            }
            return await clipboard.writeText { [sections, preparePrompt] in
                try preparePrompt(sections.joined(separator: "\n\n"))
            }
        } catch {
            report("Could not copy merge queue feedback for " + summary.reference + ": " + error.localizedDescription)
            return false
        }
    }

    var mutableStackBranches: [String] {
        stack.mutableBranches(queued: pullRequests.cachedQueuedBranches(repositoryPath: repository.path))
    }

    var needsStackRebase: Bool {
        mutableStackBranches.contains(where: stacking.outOfPlaceBranches.contains)
    }

    var unsignedStackBranches: [String] {
        mutableStackBranches.filter(stacking.unsignedBranches.contains)
    }

    var queuedBranchBlocker: String? {
        guard let listedBranch else {
            return nil
        }

        let queued = pullRequests.cachedQueuedBranches(repositoryPath: repository.path)
        let fixed = stack.branches.contains(listedBranch) && mutableStackBranches.contains(listedBranch) == false
        guard queued.contains(listedBranch) || fixed
        else {
            return nil
        }

        return "This branch is queued or below queued work; wait for it to merge or dequeue it"
    }
}
