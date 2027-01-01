import Foundation

// MARK: - DiffSelection

/// A selected line within a parsed diff, addressed by hunk and line
/// index.
public struct DiffSelection: Hashable, Sendable {
    // MARK: Lifecycle

    /// Creates a selection.
    public init(hunkIndex: Int, lineIndex: Int) {
        self.hunkIndex = hunkIndex
        self.lineIndex = lineIndex
    }

    // MARK: Public

    public let hunkIndex: Int
    public let lineIndex: Int
}

// MARK: - PatchBuilder

/// Partial patches keep the source side of each unselected change as context.
public enum PatchBuilder {
    // MARK: Public

    /// Apply to the old side to stage or commit the selection.
    public static func forwardPatch(file: DiffFile, selection: Set<DiffSelection>) throws -> String? {
        try patch(file: file, selection: selection, reverse: false)
    }

    /// Apply with `-R` to the new side to unstage or discard the selection.
    public static func reversePatch(file: DiffFile, selection: Set<DiffSelection>) throws -> String? {
        try patch(file: file, selection: selection, reverse: true)
    }

    // MARK: Private

    private struct MissingNewline: LocalizedError {
        var errorDescription: String? {
            "Select the final newline change too, so the lines stay separate."
        }
    }

    private static let quote: UInt8 = .init(ascii: "\"")
    private static let backslash: UInt8 = .init(ascii: "\\")
    private static let octal = 8
    private static let octalWidth = 3

    private static func patch(file: DiffFile, selection: Set<DiffSelection>, reverse: Bool) throws -> String? {
        var offset = 0
        let hunks = try file.hunks.enumerated().compactMap { index, hunk in
            try hunkText(hunk: hunk, hunkIndex: index, selection: selection, reverse: reverse, offset: &offset)
        }
        guard hunks.isEmpty == false else {
            return nil
        }

        // A line action leaves any rename itself on the original side.
        let path = reverse ? file.path : file.oldPath ?? file.path
        let old = quoted("a/" + path)
        let new = quoted("b/" + path)
        var header = "diff --git \(old) \(new)\n"
        if file.isNew, reverse == false || selection.count == file.additions {
            header += (file.modeChange ?? "new file mode 100644") + "\n--- /dev/null\n+++ \(new)\n"
        } else if let mode = file.modeChange, file.isNew == false, reverse || selection.count == file.deletions {
            header += mode + "\n--- \(old)\n+++ /dev/null\n"
        } else {
            header += "--- \(old)\n+++ \(new)\n"
        }
        return header + hunks.joined()
    }

    /// Git accepts C-quoted names. A path can itself contain a tab or newline.
    private static func quoted(_ path: String) -> String {
        guard path.utf8.contains(where: { $0 <= UInt8(ascii: " ") || $0 == quote || $0 == backslash }) else {
            return path
        }

        return "\"" + path.utf8
            .map { byte in
                "\\" + ("00" + String(byte, radix: octal)).suffix(octalWidth)
            }
            .joined() + "\""
    }

    private static func hunkText(
        hunk: DiffHunk, hunkIndex: Int, selection: Set<DiffSelection>, reverse: Bool, offset: inout Int,
    ) throws -> String? {
        var body = [String]()
        var additions = 0
        var deletions = 0
        let insertion: DiffLine.Kind = reverse ? .deletion : .addition
        var unterminated = false
        for (lineIndex, line) in hunk.lines.enumerated() {
            let selected = selection.contains(DiffSelection(hunkIndex: hunkIndex, lineIndex: lineIndex))
            if selected == false, line.kind == insertion {
                continue
            }
            // Only context and insertions survive in the resulting file.
            if selected == false || line.kind == insertion {
                guard unterminated == false else {
                    throw MissingNewline()
                }

                unterminated = line.missingNewline
            }
            if selected == false {
                body.append(" " + line.patchContent)
            } else if line.kind == .addition {
                body.append("+" + line.patchContent)
                additions += 1
            } else {
                body.append("-" + line.patchContent)
                deletions += 1
            }
        }
        guard additions + deletions > 0 else {
            return nil
        }

        let oldCount = body.count - additions
        let newCount = body.count - deletions
        let start = max(1, reverse ? hunk.newStart : hunk.oldStart)
        let old = oldCount == 0 ? 0 : start + (reverse ? offset : 0)
        let new = newCount == 0 ? 0 : start + (reverse ? 0 : offset)
        offset += reverse ? deletions - additions : additions - deletions
        let header = "@@ -\(old),\(oldCount) +\(new),\(newCount) @@\n"
        return header + body.joined(separator: "\n") + "\n"
    }
}
