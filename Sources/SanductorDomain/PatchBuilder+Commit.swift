public extension PatchBuilder {
    /// The staged diff ends at the index and the working diff starts
    /// there. Join on index line numbers so adjacent changes can be
    /// committed independently even when their context overlaps.
    static func commitPatch(
        staged: DiffFile, working: DiffFile, selection: Set<DiffSelection>,
    ) throws -> String? {
        var rows = [Int: IndexRow]()
        for (index, hunk) in (staged.hunks + working.hunks).enumerated() {
            let fromHead = index < staged.hunks.count
            var position = max(1, fromHead ? hunk.newStart : hunk.oldStart)
            for (number, line) in hunk.lines.enumerated() {
                let selected = selection.contains(DiffSelection(hunkIndex: index, lineIndex: number))
                if line.kind == (fromHead ? .deletion : .addition) {
                    rows[position, default: IndexRow()].before.append((line, selected))
                } else {
                    rows[position, default: IndexRow()].include(line, selected: selected)
                    position += 1
                }
            }
        }

        var hunks = [DiffHunk]()
        var lines = [DiffLine]()
        var chosen = Set<DiffSelection>()
        var start = 0
        var previous = 0
        var offset = 0
        for (position, row) in rows.sorted(by: { $0.key < $1.key }) {
            if position != previous + 1 || start == 0 {
                if lines.isEmpty == false {
                    hunks.append(DiffHunk(oldStart: start, newStart: start, lines: lines))
                    lines = []
                }
                start = position + offset
            }
            previous = position
            for (line, selected) in row.before + [row.entry].compactMap(\.self) {
                if selected {
                    chosen.insert(DiffSelection(hunkIndex: hunks.count, lineIndex: lines.count))
                }
                lines.append(line)
            }
            offset += row.before.count { $0.line.kind == .deletion }
            if row.entry?.line.kind == .addition {
                offset -= 1
            }
        }
        hunks.append(DiffHunk(oldStart: start, newStart: start, lines: lines))
        var file = DiffFile(path: staged.path, hunks: hunks, isNew: staged.isNew, oldPath: staged.oldPath)
        // A deletion on one side need not remove the file in the commit.
        if staged.isNew || chosen.allSatisfy({ hunks[$0.hunkIndex].lines[$0.lineIndex].kind == .deletion }) {
            file.modeChange = staged.modeChange ?? working.modeChange
        }
        return try forwardPatch(file: file, selection: chosen)
    }

    private typealias Entry = (line: DiffLine, selected: Bool)

    private struct IndexRow {
        var before: [Entry] = []
        var entry: Entry?

        mutating func include(_ line: DiffLine, selected: Bool) {
            if entry?.line.kind == .addition {
                // A later deletion can cancel an addition to the index.
                if line.kind == .deletion, selected {
                    entry?.selected = false
                }
            } else if entry == nil || line.kind == .deletion {
                entry = (line, selected)
            }
        }
    }
}
