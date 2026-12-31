import Foundation
import SanductorDomain

/// Putting back or throwing away the working files the uncommitted
/// diff shows. Split from the model body for length.
extension ReviewModel {
    func allLinesSelected(in file: DiffFile) -> Bool {
        selections[file.path]?.count == file.additions + file.deletions
    }

    func toggleAllLines(in file: DiffFile) {
        guard canSelectLines(in: file) else {
            return
        }

        if allLinesSelected(in: file) {
            selections[file.path] = nil
            return
        }

        var lines = Set<DiffSelection>()
        for (hunkIndex, hunk) in file.hunks.enumerated() {
            for (lineIndex, line) in hunk.lines.enumerated() where line.kind != .context {
                lines.insert(DiffSelection(hunkIndex: hunkIndex, lineIndex: lineIndex))
            }
        }
        selections[file.path] = lines
    }

    /// Toggles one line's selection.
    func toggle(file: DiffFile, selection: DiffSelection) {
        guard canSelectLines(in: file), file.hunks.indices.contains(selection.hunkIndex),
              file.hunks[selection.hunkIndex].lines.indices.contains(selection.lineIndex),
              file.hunks[selection.hunkIndex].lines[selection.lineIndex].kind != .context
        else {
            return
        }

        var set = selections[file.path] ?? []
        if set.remove(selection) == nil {
            set.insert(selection)
        }
        selections[file.path] = set.isEmpty ? nil : set
    }

    /// Puts a tracked working file back to what HEAD has, staged
    /// changes included, then reloads so the diff no longer shows
    /// it. False means git refused and the status says why.
    @discardableResult
    func resetFile(_ file: DiffFile) async -> Bool {
        do {
            try await git.restoreFromHead(worktreePath: worktreePath, path: file.path, oldPath: file.oldPath)
        } catch {
            status = "Resetting " + file.path + " failed: " + error.localizedDescription
            return false
        }
        await reload()
        return true
    }

    /// Deletes a working file the uncommitted diff shows, so the
    /// diff then shows the deletion (or, for a file never committed,
    /// nothing at all). False means it could not be removed.
    @discardableResult
    func deleteFile(_ file: DiffFile) async -> Bool {
        do {
            try FileManager.default.removeItem(atPath: worktreePath + "/" + file.path)
        } catch {
            status = "Deleting " + file.path + " failed: " + error.localizedDescription
            return false
        }
        await reload()
        return true
    }
}
