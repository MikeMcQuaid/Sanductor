import SanductorDomain
import SanductorInterface
import SwiftUI
import TerminalUI

// MARK: - BuiltInPromptRow

/// One template in the prompt library or the review preferences.
public struct BuiltInPromptRow: View {
    // MARK: Lifecycle

    /// Observes the same private override wherever this row appears.
    public init(prompt: BuiltInPrompt) {
        self.prompt = prompt
        _customText = AppStorage(prompt.key)
    }

    // MARK: Public

    public var body: some View {
        HStack(alignment: .top) {
            PromptLibraryPreview(usage: prompt.usage, text: currentText, model: prompt.model, template: prompt) {
                Text(prompt.displayTitle(for: currentText))
            }
            Button("Edit " + prompt.title, systemImage: "pencil") { editing = true }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .hoverHelp("Edit " + prompt.title)
        }
        .sheet(isPresented: $editing) {
            BuiltInPromptEditor(prompt: prompt, text: currentText) { text in
                customText = text == prompt.defaultText ? nil : text
            }
        }
    }

    // MARK: Private

    @AppStorage private var customText: String?
    @State private var editing = false

    private let prompt: BuiltInPrompt

    private var currentText: String {
        prompt.text(overriding: customText)
    }
}

// MARK: - BuiltInPromptEditor

private struct BuiltInPromptEditor: View {
    // MARK: Lifecycle

    init(prompt: BuiltInPrompt, text: String, save: @escaping (String) -> Void) {
        self.prompt = prompt
        _draft = State(initialValue: text)
        self.save = save
    }

    // MARK: Internal

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(prompt.displayTitle(for: draft)).interfaceFont(.headline)
                Spacer()
                PromptModelLabel(source: prompt.model)
            }
            Text(prompt.usage)
            TextEditor(text: style.editing($draft, template: prompt))
                .interfaceFont(.body)
                .accessibilityLabel(prompt.title)
                .focused($focused)
            if prompt.placeholders.isEmpty == false {
                LabeledContent("Available fields") {
                    Text(prompt.placeholders.joined(separator: "  "))
                        .font(codeStyle.font)
                        .textSelection(.enabled)
                }
                .help("Use these fields in the prompt. A paragraph is omitted when all its fields are empty.")
            }
            buttons
        }
        .padding()
        .frame(width: Self.width, height: Self.height)
        .onAppear { focused = true }
    }

    // MARK: Private

    private static let width: CGFloat = 620
    private static let height: CGFloat = 460

    @State private var draft: String
    @FocusState private var focused: Bool
    @Environment(\.dismiss)
    private var dismiss

    private var style: PromptTextStyle = .init()
    private var codeStyle: CodeStyle = .init()

    private let prompt: BuiltInPrompt
    private let save: (String) -> Void

    private var buttons: some View {
        HStack {
            Button("Reset prompt", systemImage: ActionSymbol.reset) { draft = prompt.defaultText }
                .buttonStyle(.glass)
                .disabled(draft == prompt.defaultText)
            Spacer()
            Button("Cancel") { dismiss() }
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
            Button("Save") {
                save(draft)
                dismiss()
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}
