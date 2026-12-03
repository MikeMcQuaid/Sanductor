import SanductorDomain
import SanductorInterface
import SwiftUI
import TerminalUI

private func previewLines(_ text: String) -> [Substring] {
    text.split(whereSeparator: \.isNewline).filter { $0.allSatisfy(\.isWhitespace) == false }
}

private let previewLineLimit = BuiltInPrompt.Group.allCases
    .flatMap(\.prompts)
    .lazy
    .map { previewLines($0.defaultText).count }
    .max() ?? 1

// MARK: - PromptLibraryPreview

struct PromptLibraryPreview<Title: View>: View {
    // MARK: Internal

    let usage: String
    let text: String
    let model: PromptModelSource?
    var template: BuiltInPrompt?
    var choices: ((AgentKind) -> AgentChoices)?
    @ViewBuilder let title: Title

    var style: PromptTextStyle = .init()

    var body: some View {
        VStack(alignment: .leading, spacing: lineSpacing) {
            HStack(alignment: .firstTextBaseline) {
                title.interfaceFont(.headline)
                Spacer(minLength: 0)
                if let model {
                    PromptModelLabel(source: model, choices: choices)
                }
            }
            Text(usage)
            Text(style.formatted(previewLines(text).joined(separator: "\n"), template: template))
                .foregroundStyle(.secondary)
                .lineLimit(text == template?.defaultText ? nil : previewLineLimit)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Private

    private let lineSpacing: CGFloat = 2
}
