import SanductorDomain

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
        guard let selected, selected.state == "OPEN", selected.headBranch == listedBranch,
              listedWorktree != nil, commitsAboveBase == 1
        else {
            return false
        }

        // The branch listing includes the fork owner, so a same-named
        // branch in Mine or Open cannot reset an unrelated PR.
        return pullRequests.cachedListing(repositoryPath: repository.path, scope: .branch(selected.headBranch))?
            .contains { $0.number == selected.number } == true
    }

    func resetFromSingleCommit(number: Int) async -> Bool {
        guard canResetFromSingleCommit, selected?.number == number, let worktree = listedWorktree,
              isEditing == false, isOpening == false, isBranchActionRunning == false
        else {
            return true
        }

        isOpening = true
        defer { isOpening = false }
        let range = listedRange
        let messages = await fetchCommitMessages(worktree, range)
        guard await refreshCommitCount() == 1, canResetFromSingleCommit, range == listedRange,
              let selected, selected.number == number
        else {
            return true
        }
        guard messages.count == 1, let message = messages.first else {
            report("Could not read a single commit message for `" + selected.headBranch + "`.")
            return false
        }

        let description = Self.description(splitFromMessage: message)
        let template = Self.splitTemplate(from: selected.body ?? "", template: originalTemplate)?.template
        guard hasTemplate == false || template != nil else {
            report("Could not locate the repository template in PR #" + String(number) + ". Review it in Edit PR.")
            return false
        }

        return await saveEdits(
            to: selected, title: description.title, body: Self.joined(body: description.body, template: template ?? ""),
        )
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
        let split = hasTemplate ? Self.splitTemplate(from: selected.body ?? "", template: originalTemplate) : nil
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

    /// The body as it was opened, taken apart again: what was
    /// written, then the template after an empty line. The template
    /// is found by its first line, since ticking its boxes and
    /// filling its sections leaves the rest of it changed, at the
    /// last place that whole line matches: the template was appended
    /// after the words, so a description using the same heading
    /// itself keeps it. Repeated separators are counted back from
    /// the last match, keeping edited sections and the closing rule.
    static func splitTemplate(from body: String, template: String) -> (body: String, template: String)? {
        func marker(_ line: Substring) -> String {
            String(line).replacing(/^([ \t]*(?:[-*+]|[0-9]+[.)])[ \t]+)\[[xX]\](?=[ \t]|$)/) { $0.1 + "[ ]" }
        }

        let lines = template.split(whereSeparator: \.isNewline).map(marker)
        guard let first = lines.first(where: { isBlank($0) == false }),
              let start = body.split(whereSeparator: \.isNewline)
                  .filter({ marker($0) == first })
                  .dropLast(lines.count(where: { $0 == first }) - 1)
                  .last?
                  .startIndex
        else {
            return nil
        }

        let written = body[..<start].trimmingCharacters(in: .whitespacesAndNewlines)
        return (written, String(body[start...]))
    }

    /// The body and the template as GitHub gets them: the template
    /// after an empty line, or the body alone when there is none.
    static func joined(body: String, template: String) -> String {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        return body + (trimmed.isEmpty ? "" : "\n\n" + trimmed)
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
        let body = editingSplitsTemplate ? Self.joined(body: prBody, template: prTemplate) : prBody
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
