import AppKit
import SanductorDomain
import SwiftUI
import TerminalUI

// MARK: - FileCollapseCaret

/// The one caret that hides or shows a file's body in review lists.
struct FileCollapseCaret: View {
    // MARK: Internal

    let isCollapsed: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            Image(systemName: "chevron.right")
                .interfaceFont(.caption, weight: .semibold)
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isCollapsed ? 0 : Self.expandedDegrees))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isCollapsed ? "Show file" : "Hide file")
        .hoverHelp(isCollapsed ? "Show this file" : "Hide this file")
    }

    // MARK: Private

    private static let expandedDegrees: Double = 90
}

// MARK: - DiffStatText

/// The compact `+n −n` insertion and deletion counts shown beside
/// diffs, green and red like every diffstat.
struct DiffStatText: View {
    let additions: Int
    let deletions: Int

    var body: some View {
        HStack(spacing: DiffFileView.statSpacing) {
            Text("+" + String(additions)).foregroundStyle(.green)
            Text("\u{2212}" + String(deletions)).foregroundStyle(.red)
        }
        .interfaceFont(.callout, monospaced: true)
    }
}

// MARK: - DiffFileView

/// One file's hunks with tappable, selectable changed lines, hidden
/// behind the caret when collapsed.
struct DiffFileView: View {
    // MARK: Internal

    /// A diff line with its numbers drawn.
    struct NumberedLine {
        let line: DiffLine
        let numbers: String
    }

    static let statSpacing: CGFloat = 4

    static let changeOpacity = 0.15

    var codeStyle: CodeStyle = .init()

    let file: DiffFile
    let model: ReviewModel
    let isCollapsed: Bool
    let onToggleCollapse: () -> Void
    let onEdit: () -> Void
    var conversations: (Int) -> AnyView = { _ in AnyView(EmptyView()) }

    var selectionForeground: NSColor {
        if controlActiveState == .inactive {
            .unemphasizedSelectedTextColor
        } else {
            .alternateSelectedControlTextColor
        }
    }

    var selectionBackground: NSColor {
        if controlActiveState == .inactive {
            .unemphasizedSelectedContentBackgroundColor
        } else {
            .selectedContentBackgroundColor
        }
    }

    /// The highlighter language for this file, judged by extension.
    var language: SyntaxLanguage? {
        SyntaxLanguage.language(forPath: file.path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.lineSpacing) {
            headerRow
            if isCollapsed == false {
                ForEach(Array(file.hunks.enumerated()), id: \.offset) { hunkIndex, hunk in
                    // The find bar scrolls to a hunk, since a hunk's
                    // lines are drawn as one block of text.
                    hunkView(hunkIndex: hunkIndex, hunk: hunk)
                        .id(ReviewModel.FindTarget(file: file.path, hunk: hunkIndex).id)
                    conversations(hunkIndex)
                }
            }
        }
        .padding(.bottom, isCollapsed ? Self.collapsedPadding : Self.filePadding)
    }

    static func pad(_ number: Int?) -> String {
        let text = number.map(String.init) ?? ""
        return String(repeating: " ", count: max(0, numberWidth - text.count)) + text
    }

    /// Internal, since the selectable extension file colours its
    /// gutters from it too.
    func isSelected(hunkIndex: Int, lineIndex: Int) -> Bool {
        model.selections[file.path]?
            .contains(DiffSelection(hunkIndex: hunkIndex, lineIndex: lineIndex)) ?? false
    }

    // MARK: Private

    private static let collapsedPadding: CGFloat = 1

    private static let lineSpacing: CGFloat = 2

    private static let filePadding: CGFloat = 8
    private static let numberWidth = 4

    @Environment(\.controlActiveState)
    private var controlActiveState

    /// Whether Delete is asking before removing the file.
    @State private var isConfirmingDelete = false

    /// Whether Reset is asking before putting the file back.
    @State private var isConfirmingReset = false

    /// Beside the name rather than at the end of the row: it copies
    /// that name, and among the actions it read as one of them.
    private var copyPathButton: some View {
        PaneIconButton("doc.on.doc", help: "Copy this file's path to the clipboard") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(file.path, forType: .string)
        }
    }

    @ViewBuilder private var fileName: some View {
        let path = file.oldPath.map { $0 + " → " + file.path } ?? file.path
        let label = Text(path)
            .interfaceFont(.headline, monospaced: true)
            .lineLimit(1)
            .truncationMode(.middle)
        if model.canSelectLines(in: file) {
            let selected = model.allLinesSelected(in: file)
            let hint = selected ? "Deselect all changed lines in this file" : "Select all changed lines in this file"
            Button {
                model.toggleAllLines(in: file)
            } label: {
                label
                    .foregroundStyle(selected ? Color(nsColor: selectionForeground) : .primary)
                    .background(selected ? Color(nsColor: selectionBackground) : .clear, ignoresSafeAreaEdges: [])
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityHint(hint)
            .hoverHelp(path + "\n" + hint)
        } else {
            label.hoverHelp(path)
        }
    }

    private var headerRow: some View {
        HStack {
            commitTick
            FileCollapseCaret(isCollapsed: isCollapsed, onToggle: onToggleCollapse)
            fileName
            copyPathButton
            if file.isNew {
                Text("new file")
                    .interfaceFont(.caption)
                    .foregroundStyle(.secondary)
                    .hoverHelp("Added or untracked: the whole file is the diff")
            }
            Spacer()
            DiffStatText(additions: file.additions, deletions: file.deletions)
            // The pencil opens the editor in every scope: a diff is
            // for reading, and lines that turned into fields on a
            // click could not be selected across. Uncommitted work
            // can also be put back: a tracked file to what HEAD has,
            // a file never committed thrown away, each after asking.
            Button(action: onEdit) {
                Image(systemName: "pencil")
                    .accessibilityLabel("Edit file")
            }
            .buttonStyle(.borderless)
            .hoverHelp("Open this file in the built-in editor for review-time fixes")
            if model.showsUncommitted, model.selections.isEmpty {
                if file.isNew {
                    deleteButton
                } else {
                    resetButton
                }
            }
        }
    }

    /// Puts a tracked file back to what HEAD has, asking first: it
    /// throws away every uncommitted change to the file, staged or
    /// not, and nothing holds a copy of those.
    private var resetButton: some View {
        Button {
            isConfirmingReset = true
        } label: {
            Image(systemName: ActionSymbol.reset)
                .accessibilityLabel("Reset file")
        }
        .buttonStyle(.borderless)
        .hoverHelp("Put this file back to what HEAD has, losing its uncommitted changes; asks first")
        .confirmationDialog(
            "Reset " + file.path + " to HEAD?",
            isPresented: $isConfirmingReset,
            titleVisibility: .visible,
        ) {
            Button("Reset", role: .destructive) {
                Task {
                    await model.resetFile(file)
                }
            }
            Button("Cancel", role: .cancel) { isConfirmingReset = false }
        } message: {
            Text("Every uncommitted change to the file is thrown away, and nothing holds a copy.")
        }
    }

    /// Deletes a file never committed, asking first: the one action
    /// here that cannot be undone by editing, and the one a tracked
    /// file never offers, since git holds its content anyway.
    private var deleteButton: some View {
        Button {
            isConfirmingDelete = true
        } label: {
            Image(systemName: "trash")
                .accessibilityLabel("Delete file")
        }
        .buttonStyle(.borderless)
        .hoverHelp("Delete this never-committed file from the worktree; asks first")
        .confirmationDialog(
            "Delete " + file.path + " from the worktree?",
            isPresented: $isConfirmingDelete,
            titleVisibility: .visible,
        ) {
            Button("Delete", role: .destructive) {
                Task {
                    await model.deleteFile(file)
                }
            }
            Button("Cancel", role: .cancel) { isConfirmingDelete = false }
        } message: {
            Text("The file was never committed, so this is the end of it.")
        }
    }

    /// One hunk as one selectable text in every scope, its gutter
    /// of numbers and markers at the head of each line and long
    /// lines wrapped to the pane's width as the editor's are: a drag
    /// selects across lines and a copy leaves the gutter behind.
    private func hunkView(hunkIndex: Int, hunk: DiffHunk) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("@@ -\(hunk.oldStart) +\(hunk.newStart) @@")
                    .interfaceFont(.caption, monospaced: true)
                    .textSelection(.enabled)
                if model.showsUncommitted, model.stagedFiles[file.path] != nil {
                    Text(model.isStaged(path: file.path, hunk: hunkIndex) ? "Staged" : "Unstaged")
                        .interfaceFont(.caption, weight: .semibold)
                }
            }
            .foregroundStyle(.secondary)
            selectableHunk(hunkIndex: hunkIndex, hunk: hunk)
        }
        .contextMenu { copyHunkAction(hunk) }
    }

    /// Copying a whole hunk, which wrapping took from dragging: the
    /// code alone, so it pastes as code.
    private func copyHunkAction(_ hunk: DiffHunk) -> some View {
        Button("Copy hunk") {
            let clipboard = ClipboardCopy()
            Task {
                await clipboard.writeText { Self.copyText(of: hunk) }
            }
        }
        .hoverHelp("Copy this hunk's lines without their numbers or change markers")
    }
}
