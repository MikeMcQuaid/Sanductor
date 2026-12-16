import AppKit
@testable import ReviewFeature
import SanductorData
import SanductorDomain
import SwiftUI
import TerminalUI
import Testing

@MainActor
struct DiffFileViewTests {
    @Test
    func `colours follow UTF-16 ranges and find highlights take precedence over whitespace`() throws {
        let model = ReviewModel(
            worktreePath: "/missing", repositoryName: "repo", git: GitClient(runner: FoundationProcessRunner()),
        )
        let line = DiffLine(kind: .addition, content: "🙂,42\tend  ")
        let hunk = DiffHunk(oldStart: 0, newStart: 1, lines: [line])
        let view = DiffFileView(
            file: DiffFile(path: "data.csv", hunks: [hunk]),
            model: model,
            isCollapsed: false,
            onToggleCollapse: { Issue.record("Unexpected collapse") },
            onEdit: { Issue.record("Unexpected edit") },
        )
        let gutter = DiffFileView.hunkGutterLength
        func colour(_ text: NSAttributedString, _ key: NSAttributedString.Key, at index: Int) -> NSColor? {
            unsafe text.attribute(key, at: index, effectiveRange: nil) as? NSColor
        }

        let text = view.hunkText(hunkIndex: 0, entries: view.numbered(hunk))
        #expect(text.string.dropFirst(gutter) == line.content)
        #expect(colour(text, .foregroundColor, at: gutter + 3) == NSColor(Color.blue))
        let whitespace = NSColor(CodeStyle.whitespaceColour)
        #expect(colour(text, .backgroundColor, at: gutter + 5) == whitespace)
        #expect(colour(text, .backgroundColor, at: text.length - 1) == whitespace)

        model.findQuery = "END "
        let found = view.hunkText(hunkIndex: 0, entries: view.numbered(hunk))
        let highlight = try #require(colour(found, .backgroundColor, at: gutter + 6))
        #expect(colour(found, .backgroundColor, at: found.length - 2) == highlight)
        #expect(colour(found, .backgroundColor, at: found.length - 1) == whitespace)
        #expect(highlight != whitespace)
    }
}
