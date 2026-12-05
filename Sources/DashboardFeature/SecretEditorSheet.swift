import SanductorData
import SanductorInterface
import SwiftUI
import TerminalUI

/// A write-only field, including when rotating an existing key.
struct SecretEditorSheet: View {
    // MARK: Internal

    enum Item {
        case prompt(String?)
        case token(SavedRepositoryToken, SessionService)

        // MARK: Internal

        var title: String {
            switch self {
            case let .prompt(name):
                name.map { "Replace secret “" + $0 + "”" } ?? "Add secret"

            case let .token(token, _):
                "Replace token for " + token.displayName
            }
        }
    }

    let item: Item

    var body: some View {
        VStack(alignment: .leading) {
            Text(item.title)
                .interfaceFont(.headline)
            Form {
                if case .prompt(nil) = item {
                    TextField("Name", text: $name, prompt: Text("SENTRY_TOKEN"))
                        .focused($focus, equals: .name)
                }
                SecureField(fieldLabel, text: $value)
                    .privacySensitive()
                    .focused($focus, equals: .value)
                if let error {
                    Text(error).foregroundStyle(.red)
                }
            }
            actions
        }
        .padding()
        .frame(width: Self.width)
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .onAppear {
            if case .prompt(nil) = item {
                focus = .name
            } else {
                focus = .value
            }
        }
        .onDisappear { value = "" }
    }

    // MARK: Private

    private enum Field { case name, value }

    private static let width: CGFloat = 440

    @Environment(\.dismiss)
    private var dismiss
    @FocusState private var focus: Field?
    @State private var name = ""
    @State private var value = ""
    @State private var error: String?
    @State private var saving = false

    private var cannotSave: Bool {
        if case .prompt(nil) = item, name.isEmpty {
            return true
        }
        return value.isEmpty
    }

    private var fieldLabel: String {
        if case .token = item {
            "New fine-grained personal access token"
        } else {
            "Secret value"
        }
    }

    private var actions: some View {
        HStack {
            if case let .token(token, service) = item {
                BusyButton("Create on GitHub…", busy: "Opening…") {
                    saving = true
                    defer { saving = false }
                    do {
                        let url = try await service.replacementForm(for: token)
                        LinkOpener.open(url.absoluteString, inExternalBrowser: true)
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .hoverHelp("On GitHub, choose Only select repositories and include the repositories this work needs.")
            }
            Spacer()
            Button("Cancel") { dismiss() }
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
            BusyButton("Save", busy: "Saving", prominent: true, disabled: cannotSave, action: save)
                .keyboardShortcut(.return, modifiers: .command)
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            switch item {
            case let .prompt(existing):
                try await PromptSecrets.save(name: existing ?? name, value: value, replacing: existing != nil)

            case let .token(token, service):
                try await service.replaceRepositoryToken(
                    token, with: value.trimmingCharacters(in: .whitespacesAndNewlines),
                )
            }
            value = ""
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
