import SanductorData
import SanductorDomain
import TerminalUI

extension ReviewModel {
    var selectedLinesLabel: String {
        let count = selections.values.reduce(0) { $0 + $1.count }
        return count == 1 ? "1 line" : String(count) + " lines"
    }

    var selectionIsStaged: Bool {
        guard let (path, lines) = selections.first, let line = lines.first else {
            return false
        }

        return isStaged(path: path, hunk: line.hunkIndex)
    }

    var canDiscardLines: Bool {
        guard showsUncommitted else {
            return canUpdateLastCommit
        }

        let staged = selectionIsStaged
        return selections.allSatisfy { path, lines in
            (staged == false || unstagedFiles[path] == nil)
                && lines.allSatisfy { isStaged(path: path, hunk: $0.hunkIndex) == staged }
        }
    }

    func isStaged(path: String, hunk: Int) -> Bool {
        showsUncommitted && hunk < (stagedFiles[path]?.hunks.count ?? 0)
    }

    func canSelectLines(in file: DiffFile) -> Bool {
        guard isReadOnly == false, isWriting == false, hidesWhitespace == false, file.additions + file.deletions > 0
        else {
            return false
        }

        if showsUncommitted {
            return scope == .uncommitted && diffFingerprint != nil
        }
        return scope == .lastCommit && lastCommitHash != nil && isCommitting(file.path)
    }

    struct WorkingDiff {
        let staged: String?
        let working: String

        var fingerprint: String? {
            staged.map { LocalReviewInput.fingerprint($0 + "\0" + working) }
        }
    }

    func workingDiff() async throws -> WorkingDiff {
        let tree = try await git.indexTree(worktreePath: worktreePath)
        async let working = git.uncommittedDiff(
            worktreePath: worktreePath, ignoringWhitespace: hidesWhitespace, indexTree: tree,
        )
        let staged = tree == nil ? nil : try await git.stagedDiff(
            worktreePath: worktreePath, ignoringWhitespace: hidesWhitespace,
        )
        return try await WorkingDiff(staged: staged, working: working)
    }

    func commitSelected(amending: Bool = false) async {
        guard hasSomethingToCommit, selections.isEmpty == false else {
            return
        }

        let selected = files.filter { selections[$0.path] != nil }
        guard selected.count == selections.count, selected.allSatisfy(canSelectLines) else {
            return
        }

        var patch = ""
        var indexPatch = ""
        do {
            for file in selected {
                let lines = selections[file.path] ?? []
                if let staged = stagedFiles[file.path], let working = unstagedFiles[file.path] {
                    patch += try PatchBuilder.commitPatch(staged: staged, working: working, selection: lines) ?? ""
                    let unstaged = workingLines(lines, offset: staged.hunks.count)
                    indexPatch += try PatchBuilder.forwardPatch(file: working, selection: unstaged) ?? ""
                } else {
                    let change = try PatchBuilder.forwardPatch(file: file, selection: lines) ?? ""
                    patch += change
                    if stagedFiles[file.path] == nil {
                        indexPatch += change
                    }
                }
            }
        } catch {
            setStatus(error.localizedDescription)
            return
        }
        guard patch.isEmpty == false else {
            setStatus("The selected changes cancel each other out.")
            return
        }

        let draft = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = draft.isEmpty ? "Commit selected lines" : draft
        await applySelected(.commit(message: amending ? nil : message, indexPatch: indexPatch), patch: patch)
    }

    func rejectSelected() async {
        guard canDiscardLines, selections.isEmpty == false, let patch = reverseSelection() else {
            return
        }

        if showsUncommitted, selectionIsStaged == false {
            await applySelected(.discard(selections.keys.compactMap { unstagedFiles[$0] }), patch: patch)
        } else {
            await applySelected(.reject, patch: patch)
        }
    }

    func reverseSelection() -> String? {
        let selected = files.filter { selections[$0.path] != nil }
        guard selected.count == selections.count, selected.allSatisfy(canSelectLines) else {
            return nil
        }

        var patch = ""
        for file in selected {
            var lines = selections[file.path] ?? []
            var source = file
            if showsUncommitted {
                if selectionIsStaged {
                    source = stagedFiles[file.path] ?? file
                } else {
                    source = unstagedFiles[file.path] ?? file
                    lines = workingLines(lines, offset: stagedFiles[file.path]?.hunks.count ?? 0)
                }
            }
            do {
                guard let change = try PatchBuilder.reversePatch(file: source, selection: lines) else {
                    return nil
                }

                patch += change
            } catch {
                setStatus(error.localizedDescription)
                return nil
            }
        }
        return patch
    }

    private func workingLines(_ lines: Set<DiffSelection>, offset: Int) -> Set<DiffSelection> {
        Set(lines.compactMap { line in
            guard line.hunkIndex >= offset else {
                return nil
            }

            return DiffSelection(hunkIndex: line.hunkIndex - offset, lineIndex: line.lineIndex)
        })
    }

    private func applySelected(_ action: GitClient.LineAction, patch: String) async {
        reloadGeneration += 1
        isWriting = true
        defer { isWriting = false }
        do {
            // Git accepts offsets. Never let a stale selection find a
            // different copy of the same lines after an agent's edit.
            if let warning = try await selectionWarning() {
                selections = [:]
                await reload()
                setStatus(warning)
                return
            }

            try await git.apply(patch: patch, action: action, worktreePath: worktreePath)
            if showsUncommitted == false {
                try await git.amend(worktreePath: worktreePath, message: nil)
            }
            if case .commit(.some, _) = action {
                commitMessage = ""
            }
            selections = [:]
            status = nil
            UtilityTabTarget.requestSidebarRefresh()
            await reload()
        } catch {
            report(error.localizedDescription)
            await reload()
        }
    }

    private func selectionWarning() async throws -> String? {
        if showsUncommitted {
            if try await workingDiff().fingerprint == diffFingerprint {
                return nil
            }
        } else if try await git.stagedDiff(worktreePath: worktreePath).isEmpty == false {
            return "Discard requires a clean index. Your commit and working files are unchanged."
        } else if await git.commitHash(of: "HEAD", worktreePath: worktreePath) == lastCommitHash {
            return nil
        }
        return "Changes refreshed. Select the lines again."
    }
}
