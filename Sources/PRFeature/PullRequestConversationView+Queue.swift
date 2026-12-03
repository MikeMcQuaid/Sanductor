import SanductorDomain
import SwiftUI
import TerminalUI

extension PullRequestConversationView {
    @ViewBuilder
    func timeline(description: String, events: [ReviewComment], removals: [MergeQueueRemoval]) -> some View {
        if description.isEmpty == false {
            MarkdownText(description)
            Divider()
        }
        ForEach(removals) { removal in
            queueRemovalEntry(removal)
        }
        if events.isEmpty == false {
            PullRequestTimeline(events: events)
        }
    }

    private func queueRemovalEntry(_ removal: MergeQueueRemoval) -> some View {
        PullRequestTimeline.entry {
            HStack {
                ConversationAuthor("github-merge-queue")
                Text(removal.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .interfaceFont(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                BusyButton("", busy: "", systemImage: "doc.on.doc", accessibilityLabel: "Copy queue feedback") {
                    let clipboard = ClipboardCopy(clearing: true)
                    if await model.copyQueueFeedback(removal, for: summary, to: clipboard) == false,
                       clipboard.isCurrent
                    {
                        UserDefaults.standard.set(UtilityTabTarget.errors, forKey: UtilityTabTarget.key)
                    }
                }
                .controlSize(.small)
                .hoverHelp("Copy queue feedback with failing checks and available job logs")
            }
            Text("Removed from the merge queue · \(removal.description)")
                .interfaceFont(.callout)
                .textSelection(.enabled)
        }
    }
}
