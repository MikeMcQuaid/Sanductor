import SanductorData
import SanductorDomain
import TerminalUI

/// Which branch the tab acts on and whether it can: an entry of a
/// stack is read without being checked out, so what a button reads
/// and what it moves are not always the branch the worktree holds.
/// Split from the actions for length.
extension PullRequestsModel {
    /// What the last read said of the tip commit's signature:
    /// unread until the current tip has been checked. Pushing
    /// unsigned commits is never allowed, so Push waits for proof
    /// rather than trusting a stale answer, and dims until Rebase
    /// on origin signs the branch.
    enum TipSignature {
        case unread
        case unsigned
        case signed
    }

    var pushDoneTitle: String? {
        if isBranchActionRunning == false, isPushed {
            "Pushed"
        } else {
            nil
        }
    }

    /// What the worktree itself says: its stack, signing, rebase
    /// need, template and checked-out branch. Skipped when moving
    /// between a stack's entries, which share all of it.
    func refreshWorktreeFacts(_ worktree: Worktree) async {
        // Claim the refresh before a slow stack read can be superseded.
        stacking.factsGeneration += 1
        let generation = stacking.factsGeneration
        await loadStack()
        guard generation == stacking.factsGeneration, isBrowsingRemoteBranch == false else {
            return
        }

        // Before the counts are read: a pull request from a fork has
        // no tracking ref until its remote is named, and everything
        // below counts against one.
        let live = await fetchCurrentBranch(worktree.path)
        let selection = stacking.selected
        let listed = self.worktree(on: selection ?? live ?? listedBranch) ?? worktree
        _ = await nameFork(listed)
        let pushed = pullRequests.currentPush(for: listed)
        let tip = await fetchTipCommit(listed)
        let signature: TipSignature =
            if let tip {
                await checkSignature(listed, tip) ? .signed : .unsigned
            } else {
                .unread
            }
        let need = await fetchRebaseNeed(listed)
        let template = await fetchTemplate(worktree.path)
        let labels = availableLabels.isEmpty ? await fetchLabels() : availableLabels
        guard generation == stacking.factsGeneration, selection == stacking.selected else {
            return
        }

        if let live {
            currentBranch = live
        }
        tipSignature = signature
        pullRequests.reconcile(listed, tip: tip, previouslyPushed: pushed)
        rebaseNeed = need
        availableLabels = labels
        hasTemplate = template != nil
        originalTemplate = template ?? ""
        if prTemplate.isEmpty, isEditing == false {
            prTemplate = editableTemplate
        }
        await prefillFromSingleCommit(listed)
    }

    /// The rebase button's label names exactly what it would do.
    var rebaseTitle: String {
        guard AppSettings.requiresSignedCommits else {
            return "Rebase on origin"
        }

        return switch rebaseNeed {
        case .sign:
            "Sign commits"

        case .rebaseAndSign:
            "Rebase and sign"

        case .nothing,
             .rebase:
            "Rebase on origin"
        }
    }

    /// Rebase only lights up when it would actually change
    /// something: move the base, sign commits, or both. It acts on
    /// the entry in view, checking it out for the rebase and putting
    /// the worktree back: an entry whose tip is unsigned could
    /// otherwise never be pushed, since Push waits for the signature
    /// only this can give it.
    var canRebase: Bool {
        branchItem != nil && isBranchActionRunning == false && queuedBranchBlocker == nil
            && rebaseNeed != SessionService.RebaseNeed.nothing
    }

    func rebaseSigned() async -> Bool {
        // Rebasing one layer alone would detach the branches stacked above it.
        guard stacking.stack.isStacked == false else {
            return await restack()
        }
        guard let worktree = listedWorktree else {
            return true
        }

        isBranchActionRunning = true
        defer { isBranchActionRunning = false }
        do {
            var result = try await rebaseAndVerify(worktree)
            if result.signature == .unsigned {
                result = try await rebaseAndVerify(worktree)
            }
            if result.signature == .unread {
                UtilityTabTarget.requestSidebarRefresh()
                report("Could not confirm the current tip of `" + worktree.branch + "` after rebasing")
                return false
            }
            // Done means Push agrees; reporting success with the tip
            // still unsigned took a second press to notice.
            if result.signature == .unsigned {
                report("Rebased twice, but the tip still reads unsigned; check the signing key")
                return false
            }
            status = nil
            note("Rebased `" + worktree.branch + "` on `" + result.target + "` and signed it.")
            UtilityTabTarget.requestSidebarRefresh()
            return true
        } catch {
            if listedWorktree == worktree {
                stacking.factsGeneration += 1
                tipSignature = .unread
            }
            UtilityTabTarget.requestSidebarRefresh()
            report(error.localizedDescription)
            return false
        }
    }

    private func rebaseAndVerify(_ worktree: Worktree) async throws -> (target: String, signature: TipSignature) {
        let pushed = pullRequests.currentPush(for: worktree)
        let target = try await performRebase(worktree)
        let need = await fetchRebaseNeed(worktree)
        guard listedWorktree == worktree else {
            return (target, .unread)
        }

        stacking.factsGeneration += 1
        let verificationGeneration = stacking.factsGeneration
        tipSignature = .unread
        guard let commit = await fetchTipCommit(worktree) else {
            return (target, .unread)
        }

        var signed = await checkSignature(worktree, commit)
        if signed == false {
            try? await Task.sleep(for: .milliseconds(Self.signatureSettleMilliseconds))
            signed = await checkSignature(worktree, commit)
        }
        // A concurrent refresh owns the displayed facts and may have seen a newer tip.
        var confirmationGeneration: Int
        repeat {
            confirmationGeneration = stacking.factsGeneration
            guard await fetchTipCommit(worktree) == commit, listedWorktree == worktree, Task.isCancelled == false else {
                return (target, .unread)
            }
        } while confirmationGeneration != stacking.factsGeneration

        pullRequests.reconcile(worktree, tip: commit, previouslyPushed: pushed)
        let signature: TipSignature = signed ? .signed : .unsigned
        if verificationGeneration == confirmationGeneration {
            rebaseNeed = need
            tipSignature = signature
        }
        return (target, signature)
    }

    /// How long a tip that reads unsigned straight after a rebase
    /// is given before it is read again.
    static let signatureSettleMilliseconds = 500

    /// The one merge action's label, naming exactly what a click
    /// does right now; nil when no open conversation is selected.
    var mergeActionTitle: String? {
        guard let selected, selected.state == "OPEN" else {
            return nil
        }

        if selected.isDraft {
            return "Ready"
        }
        if selected.isQueued {
            return "Queued"
        }
        if selected.hasAutomerge {
            return "Automerge"
        }
        if Self.isReadyToMerge(selected), isInStack == false || isStackBelowReady {
            return hasMergeQueue ? "Queue" : "Merge"
        }
        return isInStack ? "Waiting" : "Automerge"
    }

    /// Whether GitHub has scheduled merging, independent of readiness.
    var isMergeScheduled: Bool {
        selected?.hasAutomerge == true || selected?.isQueued == true
    }

    /// Draft and cancellation actions do not wait for stack readiness.
    var canMergeAction: Bool {
        guard let selected, selected.state == "OPEN" else {
            return false
        }

        return selected.isDraft || isMergeScheduled || isInStack == false
            || (canMergeStack && Self.isReadyToMerge(selected))
    }

    /// Why the merge action is in the state it is in.
    var mergeActionHelp: String {
        switch mergeActionTitle {
        case "Automerge":
            if selected?.hasAutomerge == true {
                return "Automerge is enabled on GitHub. Click to disable it"
            }
            return "Ask GitHub to merge when its requirements are met, using its merge queue if required"

        case "Queued":
            if isInStack {
                return "Queued on GitHub. Click to remove this pull request and those above it from the queue"
            }
            return "Queued for merging on GitHub. Click to remove it from the queue"

        case "Waiting":
            return "Wait for this pull request and every pull request below it to be ready to merge"

        case "Ready":
            return "Take this pull request out of draft"

        default:
            break
        }
        if isInStack {
            if let blocker = stack.stackingBlocker {
                return blocker
            }
            if isStackLinked == false {
                return "Open the pull requests below this one before merging the stack"
            }
            return "Merge or queue this pull request and every pull request below it"
        }
        return "Merge or queue this pull request on GitHub"
    }

    /// The present-tense form while the merge action runs.
    var mergeActionBusyTitle: String {
        switch mergeActionTitle {
        case "Ready":
            "Readying"

        case "Queued":
            "Dequeuing"

        case "Automerge":
            selected?.hasAutomerge == true ? "Disabling" : "Enabling"

        case "Queue":
            "Queueing"

        case "Merge":
            "Merging"

        default:
            "Waiting"
        }
    }

    /// Every entry has its own pushed tip, even when a different pane pushed the stack.
    var isPushed: Bool {
        listedWorktree.flatMap(pullRequests.pushedTip) != nil
    }

    /// Push makes sense with unpushed commits that this tab has not
    /// already pushed and a tip proven GPG signed; an unread tip
    /// dims the button rather than trusting the last answer, since
    /// a click on unverified commits could only end in a refusal.
    /// Nil upstream means nothing was ever pushed. A stack counts the
    /// selected branch, its bases and published branches above it.
    var canPush: Bool {
        if isInStack {
            return canPushStack
        }
        // One branch action at a time: a push pressed while a rebase
        // still runs failed against the branch mid-move.
        guard branchItem != nil, isBranchActionRunning == false, isGuardedDefaultBranch == false,
              tipSignature == .signed, queuedBranchBlocker == nil
        else {
            return false
        }

        return hasUnpushedCommits
    }

    /// Whether the listed branch has commits the remote lacks: the
    /// stack's own reading when there is one, the worktree's
    /// upstream count otherwise.
    var hasUnpushedCommits: Bool {
        guard isPushed == false else {
            return false
        }
        guard stacking.stack.isStacked, let listed = listedBranch else {
            return (branchItem?.aheadOfUpstream ?? 1) > 0
        }

        return stacking.unpushedBranches.contains(listed)
    }

    /// Why Push is in its current state, for the button's hover:
    /// with nothing to push that is the whole story, and signing
    /// only matters once commits are waiting.
    var pushHelp: String {
        if let queuedBranchBlocker {
            return queuedBranchBlocker
        }
        if isInStack {
            return pushStackHelp
        }
        guard isGuardedDefaultBranch == false else {
            return "This repository guards its default branch: put the work on a branch of its own "
                + "and open a pull request for it"
        }
        guard branchItem != nil, hasUnpushedCommits else {
            return "Everything is already pushed"
        }

        return switch tipSignature {
        case .unread:
            "Checking that the tip commit is GPG signed; Push enables once it proves to be"

        case .unsigned:
            "The tip commit is not GPG signed; Sign and Push signs the branch before pushing"

        case .signed:
            "Push this branch's unpushed commits to origin; a failure reports to the Errors tab"
        }
    }

    /// The same worktree with the listed entry's branch: a pull
    /// request is opened for the branch whose form was filled in,
    /// which in a stack need not be the one checked out.
    var listedWorktree: Worktree? {
        if isBrowsingRemoteBranch {
            nil
        } else {
            worktree(on: listedBranch)
        }
    }

    /// The branch item's worktree as it stands on another of its
    /// branches; every entry of a stack is the same directory.
    func worktree(on branch: String?) -> Worktree? {
        guard let item = branchItem else {
            return nil
        }
        guard let branch, branch != item.worktree.branch else {
            return item.worktree
        }

        return Worktree(
            repositoryName: item.worktree.repositoryName,
            repositoryPath: item.worktree.repositoryPath,
            branch: branch,
            path: item.worktree.path,
        )
    }

    /// Whether a pull request is ready; an empty decision means no review is required.
    static func isReadyToMerge(_ summary: PullRequestSummary) -> Bool {
        summary.state == "OPEN" && summary.isDraft == false
            && summary.mergeable == "MERGEABLE" && summary.checks == "SUCCESS"
            && ["", "APPROVED"].contains(summary.reviewDecision)
    }
}
