import SanductorDomain
import SwiftUI

/// Reader drafts belong only to the visible native text field.
public struct ReaderReplyField: View {
    // MARK: Lifecycle

    public init(isActive: Bool = true, send: @escaping (ReaderReply) async throws -> Void) {
        self.isActive = isActive
        self.send = send
    }

    // MARK: Public

    public var body: some View {
        VStack(alignment: .leading) {
            HStack(spacing: Self.fieldInset) {
                #if os(iOS)
                    keyboardButton
                    ReaderReplyInput(text: validatedDraft, focused: $focused, submit: submitFromKeyboard)
                        .background(alignment: .leading) {
                            if draft.isEmpty {
                                Text("Reply to agent")
                                    .foregroundStyle(Color(uiColor: .placeholderText))
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.horizontal, Self.fieldInset)
                        .background(.quaternary, in: .rect(cornerRadius: Self.fieldInset))
                #else
                    TextField("Reply to agent", text: validatedDraft)
                        .focused($focused)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.send)
                        .onSubmit(submitFromKeyboard)
                #endif
                sendButton.keyboardShortcut(.return, modifiers: .command)
            }
            if let error {
                Text(error).interfaceFont(.caption).foregroundStyle(.secondary)
            }
        }
        .disabled(isActive == false || sending)
        #if os(iOS)
            .padding(.horizontal, Self.fieldInset)
            .padding(.vertical, Self.rowInset)
        #else
            .padding(.horizontal)
            .padding(.vertical, Self.fieldInset)
            .defaultFocus($focused, true)
        #endif
    }

    // MARK: Private

    private static let fieldInset: CGFloat = 8

    #if os(iOS)
        private static let keyboardIconSize: CGFloat = 20
        private static let rowInset: CGFloat = 4

        @State private var focused = true
    #else
        @FocusState private var focused: Bool
    #endif

    @State private var draft = ""
    @State private var error: String?
    @State private var sending = false

    private let isActive: Bool
    private let send: (ReaderReply) async throws -> Void

    private var validatedDraft: Binding<String> {
        Binding(get: { draft }, set: { value in
            if ReaderReply.accepts(value) {
                draft = value
                error = nil
            } else {
                error = "Enter a single line of up to 1,000 bytes."
            }
        })
    }

    #if os(iOS)
        private var keyboardButton: some View {
            Button {
                focused.toggle()
            } label: {
                Image(systemName: focused ? "keyboard.chevron.compact.down" : "keyboard")
                    .frame(width: Self.keyboardIconSize, height: Self.keyboardIconSize)
                    .contentTransition(.identity)
            }
            .accessibilityLabel(focused ? "Hide keyboard" : "Show keyboard")
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
        }
    #endif

    private var sendButton: some View {
        #if os(iOS)
            BusyButton(
                "",
                busy: "",
                systemImage: "arrow.up",
                accessibilityLabel: sending ? "Sending" : "Send",
                prominent: true,
                disabled: ReaderReply(draft) == nil,
                action: submit,
            )
            .buttonBorderShape(.circle)
        #else
            BusyButton("Send", busy: "Sending", prominent: true, disabled: ReaderReply(draft) == nil, action: submit)
        #endif
    }

    private func submitFromKeyboard() {
        Task {
            await submit()
        }
    }

    private func submit() async {
        guard sending == false, let reply = ReaderReply(draft) else {
            return
        }

        sending = true
        defer { sending = false }
        do {
            try await send(reply)
            draft = ""
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
