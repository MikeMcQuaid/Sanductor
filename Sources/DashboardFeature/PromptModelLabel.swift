import SanductorDomain
import SanductorInterface
import SwiftUI

/// Built-ins show their possible providers. A schedule names the model it runs.
struct PromptModelLabel: View {
    // MARK: Internal

    let source: PromptModelSource
    var choices: ((AgentKind) -> AgentChoices)?

    var body: some View {
        HStack(spacing: Self.spacing) {
            switch source {
            case .launch:
                agentIcons("The agent you select for the new session receives this prompt.")

            case let .scheduled(agent, model):
                scheduledLabel(agent, model: model)

            case .reviewer:
                agentIcons("The agent selected for the local review receives this prompt.")

            case .onDevice:
                Image(systemName: "apple.logo")
                    .accessibilityLabel("Apple Intelligence runs this prompt locally on your Mac.")
                    .hoverHelp("Apple Intelligence runs this prompt locally on your Mac.")

            case .codeRabbit:
                Image(ReviewBot.codeRabbit.iconAssetName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: Self.iconSize, height: Self.iconSize)
                    .accessibilityLabel("CodeRabbit receives this prompt to review the pull request.")
                    .hoverHelp("CodeRabbit receives this prompt to review the pull request.")

            case .session:
                agentIcons("The agent running in the worktree receives this prompt.")

            case .clipboard:
                agentIcons("You choose the recipient when you paste this prompt.")

            case .sessionOrClipboard:
                agentIcons("Send this prompt to the worktree agent or copy it and choose where to paste it.")
            }
        }
        .interfaceFont(.caption)
        .foregroundStyle(.secondary)
    }

    // MARK: Private

    private static let iconSize: CGFloat = 14
    private static let spacing: CGFloat = 4

    private func agentIcons(_ usage: String) -> some View {
        ForEach(AgentKind.allCases, id: \.self) { agent in
            let detail = agent.displayName + " · " + usage
            AgentIcon(agent, size: Self.iconSize)
                .accessibilityLabel(detail)
                .hoverHelp(detail)
        }
    }

    private func scheduledLabel(_ agent: AgentKind, model: String) -> some View {
        let name = model.isEmpty ? "CLI default" : AgentOptionName.display(model, named: choices?(agent).names ?? [:])
        let detail = "Scheduled run · " + agent.displayName + " · " + name
        return HStack(spacing: Self.spacing) {
            AgentIcon(agent, size: Self.iconSize)
            Text(verbatim: name).lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(detail)
        .hoverHelp(detail)
    }
}
