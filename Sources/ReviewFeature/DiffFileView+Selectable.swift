import AppKit
import SanductorDomain
import SwiftUI
import TerminalUI

// NSTextView renders NSAttributedString, so it is the currency here.
// swiftlint:disable legacy_objc_type

/// The hunk as one selectable text in every scope: a diff is only
/// read, so its lines share a view and a drag can cross them. Split
/// from the view body for length; internal rather than private
/// throughout, since the formatter deletes a private declaration
/// nothing in its own file reads.
extension DiffFileView {
    /// The gutter's character count, identical on every line since
    /// the numbers are padded.
    static var hunkGutterLength: Int {
        gutter(numbers: pad(nil) + " " + pad(nil), kind: .context).count
    }

    /// Internal, since the stacked rows draw the same markers.
    static func marker(for kind: DiffLine.Kind) -> String {
        switch kind {
        case .context:
            " "

        case .addition:
            "+"

        case .deletion:
            "-"
        }
    }

    /// Internal, for the same gutters.
    static func background(for kind: DiffLine.Kind) -> Color {
        switch kind {
        case .context:
            .clear

        case .addition:
            .green.opacity(changeOpacity)

        case .deletion:
            .red.opacity(changeOpacity)
        }
    }

    /// One hunk as the selectable text view, its gutter clicks still
    /// toggling changed lines independently of text selection.
    func selectableHunk(hunkIndex: Int, hunk: DiffHunk) -> some View {
        let entries = numbered(hunk)
        // Bound first: the formatter rewrites a trailing closure
        // after a multiline call.
        let toggle: (Int) -> Void = { lineIndex in
            model.toggle(file: file, selection: DiffSelection(hunkIndex: hunkIndex, lineIndex: lineIndex))
        }
        return DiffHunkTextView(
            text: hunkText(hunkIndex: hunkIndex, entries: entries),
            gutterLength: Self.hunkGutterLength,
            changedLines: model.canSelectLines(in: file)
                ? Set(entries.indices.filter { entries[$0].line.kind != .context }) : [],
            onToggleLine: toggle,
        )
        .hoverHelp(gutterHelp)
    }

    /// The hunk's lines as one attributed text: the gutter rides at
    /// the head of each line in the same colours the stacked rows
    /// drew, wrapped continuations indent past it, and the code
    /// keeps the colouring `lineText` already built.
    func hunkText(hunkIndex: Int, entries: [NumberedLine]) -> NSAttributedString {
        let text = NSMutableAttributedString()
        for (lineIndex, entry) in entries.enumerated() {
            if lineIndex > 0 {
                text.append(NSAttributedString(string: "\n"))
            }
            let gutter = Self.gutter(numbers: entry.numbers, kind: entry.line.kind)
            if isSelected(hunkIndex: hunkIndex, lineIndex: lineIndex) {
                let start = text.length + gutter.utf16.count
                text.append(NSAttributedString(
                    string: gutter + (entry.line.content.isEmpty ? " " : entry.line.content),
                    attributes: [.foregroundColor: selectionForeground, .backgroundColor: selectionBackground],
                ))
                for match in model.findRanges(in: entry.line.content) {
                    var range = NSRange(match, in: entry.line.content)
                    range.location += start
                    text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
                }
            } else {
                text.append(NSAttributedString(
                    string: gutter,
                    attributes: [
                        .foregroundColor: NSColor.secondaryLabelColor,
                        .backgroundColor: NSColor(Self.background(for: entry.line.kind)),
                    ],
                ))
                text.append(lineText(entry.line))
            }
        }
        let whole = NSRange(location: 0, length: text.length)
        text.addAttribute(.font, value: codeStyle.appKitFont, range: whole)
        let style = NSMutableParagraphStyle()
        style.headIndent = gutterWidth()
        text.addAttribute(.paragraphStyle, value: style, range: whole)
        return text
    }

    // MARK: Private

    private var gutterHelp: String {
        if model.canSelectLines(in: file) {
            return "Click changed line numbers to select lines. Drag over code to copy without line numbers."
        }
        if model.showsCommitTicks {
            if model.showsUncommitted, model.diffFingerprint == nil {
                return "Resolve merge conflicts to select lines"
            }
            if model.hidesWhitespace {
                return "Show whitespace to select lines"
            }
        }
        return "Drag over code to copy without line numbers."
    }

    private static let foundOpacity = 0.45

    /// Building a Swift attributed string token by token and converting
    /// the whole line to AppKit stalled Review on wide CSVs.
    private func lineText(_ line: DiffLine) -> NSAttributedString {
        let text = NSMutableAttributedString(string: line.content.isEmpty ? " " : line.content)
        let background = Self.background(for: line.kind)
        if background != .clear {
            text.addAttribute(
                .backgroundColor, value: NSColor(background), range: NSRange(location: 0, length: text.length),
            )
        }

        var offset = 0
        for token in CodeHighlighter.tokens(for: line.content, language: language) {
            let range = NSRange(location: offset, length: token.text.utf16.count)
            guard NSMaxRange(range) <= text.length else {
                break
            }

            text.addAttribute(.foregroundColor, value: NSColor(HighlightedLine.colour(for: token.kind)), range: range)
            offset += range.length
        }

        let whitespace = NSColor(CodeStyle.whitespaceColour)
        for tab in line.content.ranges(of: "\t") {
            text.addAttribute(.backgroundColor, value: whitespace, range: NSRange(tab, in: line.content))
        }
        let trailing = line.content.reversed().prefix { $0 == " " || $0 == "\t" }.count
        if trailing > 0 {
            let range = NSRange(location: text.length - trailing, length: trailing)
            text.addAttribute(.backgroundColor, value: whitespace, range: range)
        }
        for match in model.findRanges(in: line.content) {
            text.addAttribute(
                .backgroundColor,
                value: NSColor(Color.yellow.opacity(Self.foundOpacity)),
                range: NSRange(match, in: line.content),
            )
        }
        return text
    }

    /// One line's gutter as drawn: the padded numbers, the change
    /// marker and the space keeping the code off it.
    private static func gutter(numbers: String, kind: DiffLine.Kind) -> String {
        numbers + " " + marker(for: kind) + " "
    }

    /// Where wrapped continuations start: past the gutter, under
    /// the code, measured once from the monospaced font.
    private func gutterWidth() -> CGFloat {
        let sample = String(repeating: " ", count: Self.hunkGutterLength) as NSString
        return sample.size(withAttributes: [.font: codeStyle.appKitFont]).width
    }
}

// swiftlint:enable legacy_objc_type
