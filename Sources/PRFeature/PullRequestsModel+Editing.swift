import SanductorData
import SanductorDomain
import TerminalUI

/// Editing an open pull request's title and body in the creation
/// form: the same fields, the same drafting from the commits and the
/// same reset to them, saved with `gh pr edit` rather than opened.
/// What it is for is bringing a description up to date with what
/// was actually pushed before the pull request merges. Split from
/// the model body for length.
extension PullRequestsModel {
    /// Whether the form is editing the selected pull request.
    var isEditing: Bool {
        editingNumber != nil && editingNumber == selected?.number
    }

    /// Whether the edit shows the template apart from the body,
    /// which it does when the body was opened with the repository's
    /// template: the boxes and sections are then edited where they
    /// were filled in, not as a block of markdown under the words.
    var editsTemplate: Bool {
        isEditing && editingSplitsTemplate
    }

    var canResetFromSingleCommit: Bool {
        canPinDescription && commitsAboveBase == 1
    }

    var canPinDescription: Bool {
        templateLoaded && canPinSelectedBranch
    }

    private var canPinSelectedBranch: Bool {
        guard let selected, selected.state == "OPEN", selected.headBranch == listedBranch,
              listedWorktree != nil
        else {
            return false
        }

        // The branch listing includes the fork owner, so a same-named
        // branch in Mine or Open cannot reset an unrelated PR.
        return pullRequests.cachedListing(repositoryPath: repository.path, scope: .branch(selected.headBranch))?
            .contains { $0.number == selected.number } == true
    }

    func resetFromSingleCommit(number: Int, togglePin: Bool = false) async -> Bool {
        guard let selected, selected.number == number else {
            return true
        }

        if togglePin {
            if isResetPinned(selected) {
                return setDescriptionPin(nil, summary: selected)
            }
            guard canPinDescription else {
                return true
            }

            do {
                guard let fresh = try await fetchPinSummary(number) else {
                    report("Could not read the published PR head.")
                    return false
                }

                return await pinDescription(fresh, automatic: false)
            } catch {
                report(error.localizedDescription)
                return false
            }
        }
        guard canResetFromSingleCommit, let worktree = listedWorktree,
              isEditing == false, isOpening == false, isBranchActionRunning == false
        else {
            return true
        }

        isOpening = true
        defer { isOpening = false }
        let range = listedRange
        let messages = await fetchCommitMessages(worktree, range)
        guard await refreshCommitCount() == 1, canResetFromSingleCommit, range == listedRange,
              let selected = self.selected, selected.number == number
        else {
            return true
        }
        guard messages.count == 1, let message = messages.first else {
            report("Could not read a single commit message for `" + selected.headBranch + "`.")
            return false
        }

        do {
            let text = try PullRequestFormDraft.resetText(
                message: message, summary: selected, template: originalTemplate,
            )
            return await saveEdits(to: selected, title: text.title, body: text.body)
        } catch {
            report(error.localizedDescription)
            return false
        }
    }

    func isResetPinned(_ summary: PullRequestSummary) -> Bool {
        let state = store.load().pullRequestAutomation[PullRequestAutomation.key(for: summary.url)]
        return state?.pinnedDescription != nil && (state?.descriptionPinOverridden == true || pinDescriptionsByDefault)
    }

    var needsDefaultPin: Bool {
        guard pinDescriptionsByDefault, canPinSelectedBranch, let selected else {
            return false
        }

        let state = store.load().pullRequestAutomation[PullRequestAutomation.key(for: selected.url)]
        return state?.descriptionPinOverridden != true && state?.pinnedDescription == nil
    }

    func refreshDefaultPin() {
        if needsDefaultPin, let selected {
            refreshSelection(selected.number)
        }
    }

    func pinDescription(_ summary: PullRequestSummary, automatic: Bool) async -> Bool {
        guard canPinDescription, let worktree = listedWorktree, selected?.number == summary.number,
              selected?.url == summary.url, summary.headBranch == worktree.branch, summary.state == "OPEN"
        else {
            return true
        }

        var pin = PinnedDescription(
            worktreePath: worktree.path,
            head: pullRequests.pendingHead(for: worktree) ?? summary.headCommit,
        )
        if pin.head != nil {
            pin.template = await fetchPinTemplate(pin, summary.url)
        }
        guard selected?.number == summary.number, listedWorktree == worktree,
              automatic == false || needsDefaultPin
        else {
            return true
        }

        return setDescriptionPin(pin, summary: summary, automatic: automatic)
    }

    private func setDescriptionPin(
        _ pin: PinnedDescription?, summary: PullRequestSummary, automatic: Bool = false,
    ) -> Bool {
        do {
            try pullRequests.updateAutomation(repositoryPath: repository.path, summary: summary) { state in
                guard automatic == false || (state.descriptionPinOverridden == false && state.pinnedDescription == nil)
                else {
                    return
                }

                state.descriptionPinOverridden = automatic == false
                state.pinnedDescription = pin
            }
            UtilityTabTarget.resolutionMarksChanged()
            return true
        } catch {
            report(error.localizedDescription)
            return false
        }
    }

    /// Puts the selected pull request's title and body in the form,
    /// the template apart when the body holds it. An edit left half
    /// done comes back: the form's draft is keyed by the pull request
    /// while it is edited, so it never touches the draft of a pull
    /// request yet to open.
    func beginEditing() {
        guard let selected, selected.state == "OPEN", isOpening == false else {
            return
        }

        flushDraft()
        editingNumber = selected.number
        loadingDraft = true
        prTitle = selected.title
        let split = hasTemplate ? PullRequestFormDraft.splitTemplate(
            from: selected.body ?? "",
            template: originalTemplate,
        ) : nil
        editingSplitsTemplate = split != nil
        prBody = split?.body ?? selected.body ?? ""
        prTemplate = split?.template ?? ""
        loadingDraft = false
        loadDraft()
    }

    /// Leaves the edit without saving it, and forgets what was
    /// typed: cancelling is the one deliberate discard.
    func cancelEditing() {
        clearDraft(for: draftKey)
        editingNumber = nil
        editingSplitsTemplate = false
    }

    /// Saves the form's title and body to the pull request; false
    /// opens the errors surface. The template goes back under the
    /// body when the edit took it apart; otherwise the body already
    /// holds whatever of it the pull request was opened with.
    func saveEdits() async -> Bool {
        guard let selected, let number = editingNumber, number == selected.number else {
            return false
        }

        isOpening = true
        defer { isOpening = false }
        let body = editingSplitsTemplate ? composedBody : prBody
        return await saveEdits(to: selected, title: prTitle, body: body)
    }

    private func saveEdits(to summary: PullRequestSummary, title rawTitle: String, body: String) async -> Bool {
        let title = rawTitle.trimmingCharacters(in: .whitespaces)
        guard title.isEmpty == false else {
            report("the pull request needs a title")
            return false
        }

        let key = draftKey(editing: summary.number)
        do {
            try await performEdit(summary.number, title, body)
            let edited = summary.retitled(title, body: body)
            cacheEnriched(edited, headRefreshed: false)
            if selected?.number == summary.number {
                selected = edited
            }
            if let index = summaries.firstIndex(where: { $0.number == summary.number }) {
                summaries[index] = edited
            }
            if editingNumber == summary.number, draftKey == key {
                cancelEditing()
            } else {
                clearDraft(for: key)
            }
            note("edited `#" + String(summary.number) + "`")
            return true
        } catch {
            report(error.localizedDescription)
            return false
        }
    }
}
