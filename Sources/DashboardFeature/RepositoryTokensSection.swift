import SanductorData
import SanductorInterface
import SwiftUI

struct RepositoryTokensSection: View {
    // MARK: Internal

    let service: SessionService

    var body: some View {
        Section("GitHub personal access tokens") {
            if loaded {
                let sorted = tokens.sorted { left, right in
                    left.displayName.localizedStandardCompare(right.displayName) == .orderedAscending
                }
                ForEach(sorted, content: row)
                if tokens.isEmpty {
                    Text("No saved tokens. Enable read-only GitHub access when starting a session.")
                        .foregroundStyle(.secondary)
                }
            } else if error == nil {
                ProgressView("Reading saved tokens…")
            }
            if let error {
                Text(error).foregroundStyle(.red)
                Button("Retry") { reload += 1 }.buttonStyle(.glass)
            }
        }
        .disabled(removing)
        .task(id: reload) { await load() }
        .onChange(of: active) {
            if active == .key {
                reload += 1
            }
        }
        .sheet(item: $replacing, onDismiss: refresh) { token in
            SecretEditorSheet(item: .token(token, service))
        }
        .confirmationDialog(
            "Delete the saved token for " + (deleting?.displayName ?? "") + "?",
            isPresented: $confirming,
            presenting: deleting,
        ) { token in
            Button("Delete from Keychain", role: .destructive) {
                Task {
                    await remove(token)
                }
            }
        } message: { _ in
            Text("This removes Sanductor’s saved copy. To revoke the token for existing agents, delete it on GitHub.")
        }
    }

    // MARK: Private

    @Environment(\.controlActiveState)
    private var active
    @State private var tokens: [SavedRepositoryToken] = []
    @State private var loaded = false
    @State private var replacing: SavedRepositoryToken?
    @State private var deleting: SavedRepositoryToken?
    @State private var error: String?
    @State private var confirming = false
    @State private var removing = false
    @State private var reload = 0

    private func row(_ token: SavedRepositoryToken) -> some View {
        HStack {
            Text(token.displayName).textSelection(.enabled).hoverHelp(token.id)
            if tokens.contains(where: { $0.displayName == token.displayName && $0.id != token.id }) {
                Text("Account " + token.id.prefix { $0 != "/" }).interfaceFont(.caption)
            }
            if let expiry = token.expiresAt {
                Text("Expires " + expiry.formatted(date: .abbreviated, time: .omitted))
                    .interfaceFont(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Replace") { replacing = token }.buttonStyle(.glass)
            Button("Delete " + token.displayName, systemImage: "trash", role: .destructive) {
                deleting = token
                confirming = true
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .hoverHelp("Delete the saved token for " + token.displayName)
        }
    }

    private func refresh() {
        reload += 1
    }

    private func load() async {
        do {
            let saved = try await SavedRepositoryToken.all()
            try Task.checkCancellation()
            loaded = true
            tokens = saved
            error = nil
            let named = await service.resolvingTokenNames(saved)
            try Task.checkCancellation()
            if named != saved {
                tokens = named
            }
        } catch {
            if Task.isCancelled == false {
                self.error = error.localizedDescription
            }
        }
    }

    private func remove(_ token: SavedRepositoryToken) async {
        removing = true
        defer { removing = false }
        do {
            try await token.remove()
            reload += 1
        } catch {
            self.error = error.localizedDescription
        }
    }
}
