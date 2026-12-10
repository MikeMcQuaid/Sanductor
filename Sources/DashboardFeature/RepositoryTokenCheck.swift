import SanductorData
import SanductorInterface
import SwiftUI
import TerminalUI

// MARK: - RepositoryTokenRequest

struct RepositoryTokenRequest {
    var isRequested = false
    var approved: (path: String, id: String)?

    var repositoryTokenID: String? {
        if isRequested {
            approved?.id
        } else {
            nil
        }
    }

    func blocksLaunch(at path: String?) -> Bool {
        isRequested && (approved == nil || approved?.path != path)
    }
}

// MARK: - RepositoryTokenCheck

/// Opens GitHub’s creation form on request and holds the draft until delivery is authorised.
struct RepositoryTokenCheck: View {
    // MARK: Internal

    let service: SessionService
    let path: String?

    @Binding var request: RepositoryTokenRequest

    var openTokenForm: (URL) -> Void = { LinkOpener.open($0.absoluteString, inExternalBrowser: true) }

    var body: some View {
        HStack {
            Toggle("Read-only GitHub access", isOn: $request.isRequested)
                .toggleStyle(.checkbox)
                .disabled(path == nil || saving != nil)
                .hoverHelp("Use a read-only 30-day token for the GitHub repositories this work needs.")
            if request.isRequested, let path {
                switch result {
                case let .create(_, name, url, _):
                    Button("Create on GitHub…") { openTokenForm(url) }
                        .buttonStyle(.glass)
                        .hoverHelp("Open the token form on GitHub. Choose Only select repositories and include "
                            + name + " and any dependencies.")

                case let .ready(_, name, expiry):
                    Text(name + " · Expires " + expiry.formatted(date: .abbreviated, time: .omitted))
                        .interfaceFont(.caption)
                        .task(id: expiry) {
                            do {
                                try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
                            } catch {
                                return
                            }
                            request.approved = nil
                            await check(path)
                        }

                case nil:
                    ProgressView().controlSize(.small)
                    Text("Checking access…").interfaceFont(.caption)

                case .blocked:
                    EmptyView()
                }
            }
        }
        .task(id: request.isRequested) {
            result = nil
            value = ""
            saveError = nil
            request.approved = nil
            if request.isRequested, let path {
                await check(path)
            }
        }
        .onDisappear {
            saving = nil
            value = ""
        }
        if request.isRequested, let path {
            if case let .create(id, name, _, notice) = result {
                HStack {
                    SecureField("Paste fine-grained personal access token", text: $value)
                        .privacySensitive()
                        .disabled(saving != nil)
                    BusyButton("Save", busy: "Checking…", disabled: value.isEmpty) {
                        await save(id: id, name: name, path: path)
                    }
                    .hoverHelp("Check this token with GitHub and save it in your Keychain.")
                }
                if let message = saveError ?? notice {
                    Text(message).interfaceFont(.caption).foregroundStyle(.secondary)
                }
            } else if case let .blocked(reason) = result {
                Text(reason + " Clear the checkbox to start without a token.")
                    .interfaceFont(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Private

    @State private var value = ""
    @State private var saveError: String?
    @State private var saving: UUID?
    @State private var result: RepositoryTokenEligibility?

    private func check(_ path: String) async {
        do {
            let eligibility = try await service.repositoryTokenEligibility(at: path)
            try Task.checkCancellation()
            if case let .ready(id, _, _) = eligibility {
                request.approved = (path, id)
            }
            result = eligibility
        } catch {
            if Task.isCancelled == false {
                result = .blocked(error.localizedDescription)
            }
        }
    }

    private func save(id: String, name: String, path: String) async {
        guard request.isRequested, value.isEmpty == false, saving == nil else {
            return
        }

        let attempt = UUID()
        saving = attempt
        defer { saving = nil }
        do {
            let token = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let expiry = try await service.saveRepositoryToken(token, for: id, at: path)
            guard saving == attempt, request.isRequested else {
                return
            }

            value = ""
            request.approved = (path, id)
            result = .ready(id: id, name: name, expiresAt: expiry)
        } catch {
            saveError = error.localizedDescription
        }
    }
}
