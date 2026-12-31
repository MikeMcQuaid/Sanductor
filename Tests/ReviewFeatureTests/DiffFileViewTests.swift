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

        model.selections[view.file.path] = [DiffSelection(hunkIndex: 0, lineIndex: 0)]
        let selected = view.hunkText(hunkIndex: 0, entries: view.numbered(hunk))
        #expect(selected.string == text.string)
        let background = try #require(colour(selected, .backgroundColor, at: 0))
        #expect(background == NSColor.selectedContentBackgroundColor)
        #expect(colour(selected, .backgroundColor, at: gutter + 3) == background)
        #expect(colour(selected, .backgroundColor, at: gutter + 6) == background)
        let match = unsafe selected.attribute(.underlineStyle, at: gutter + 6, effectiveRange: nil) as? Int
        #expect(match == NSUnderlineStyle.single.rawValue)
        let neighbour = unsafe selected.attribute(.underlineStyle, at: selected.length - 1, effectiveRange: nil)
        #expect(neighbour == nil)
        #expect(colour(selected, .backgroundColor, at: selected.length - 1) == background)
        #expect(colour(selected, .foregroundColor, at: gutter + 3) == colour(selected, .foregroundColor, at: 0))
    }
}
