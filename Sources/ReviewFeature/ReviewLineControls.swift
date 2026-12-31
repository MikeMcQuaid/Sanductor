import SanductorInterface
import SwiftUI

/// Shares the footer's existing row so selections never move the diff.
struct ReviewLineControls: View {
    // MARK: Internal

    let model: ReviewModel

    var body: some View {
        HStack {
            Text(model.selectedLinesLabel)
                .foregroundStyle(.secondary)
            Button("Clear selection", systemImage: "xmark") { model.selections = [:] }
                .hoverHelp("Clear the line selection")
            Button("Discard selected lines", systemImage: "trash") { confirmsDiscard = true }
                .disabled(model.canDiscardLines == false)
                .hoverHelp(discardHelp)
                .confirmationDialog(
                    "Discard " + model.selectedLinesLabel + "?",
                    isPresented: $confirmsDiscard,
                    titleVisibility: .visible,
                ) {
                    Button("Discard", role: .destructive) {
                        Task {
                            await model.rejectSelected()
                        }
                    }
                    Button("Cancel", role: .cancel) { confirmsDiscard = false }
                } message: {
                    Text(discardHelp)
                }
        }
        .interfaceFont(.caption)
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .controlSize(.mini)
    }

    // MARK: Private

    @State private var confirmsDiscard = false

    private var discardHelp: String {
        if model.showsUncommitted == false {
            guard model.canDiscardLines else {
                return "Keep at least one change in the last commit."
            }

            return "Remove the selected changes from both the last commit and the working files."
        }
        if model.canDiscardLines == false {
            return "Discard staged and unstaged lines separately. Staged changes require a matching working file."
        }
        return model.selectionIsStaged
            ? "Permanently remove the selected changes from the working files and the index."
            : "Permanently remove the selected changes from the working files."
    }
}
