#if os(iOS)
    import SanductorDomain
    import SanductorInterface
    import SanductorRemote
    import SwiftUI
    import Textual

    struct MobileReader: View {
        // MARK: Internal

        let model: MobileModel
        let session: MobileSession

        var body: some View {
            VStack(spacing: 0) {
                transcript
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                Divider()
                ReaderReplyField { reply in
                    guard let client = model.remote, model.isConnected else {
                        throw RemoteError("Reconnect before sending a reply.")
                    }

                    try await client.reply(reply, paneID: session.id)
                }
            }
        }

        // MARK: Private

        @Environment(\.scenePhase)
        private var phase
        @State private var attempt = 0
        // Nil while loading; an empty window is a completed read.
        // swiftlint:disable:next discouraged_optional_collection
        @State private var entries: [TranscriptEntry]?
        @State private var error: String?

        private var path: String? {
            model.sidebarEntry(for: session)?.transcriptPath
        }

        private var transcript: some View {
            VStack(spacing: 0) {
                if let error {
                    ContentUnavailableView {
                        Label("Cannot read conversation", systemImage: "book.closed")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Retry") { attempt += 1 }
                    }
                } else if let entries, entries.isEmpty {
                    ContentUnavailableView("No recent messages", systemImage: "text.bubble")
                } else if let entries {
                    TranscriptLogView(entries: entries) { text in
                        StructuredText(markdown: text)
                            .textual
                            .structuredTextStyle(.gitHub)
                            .textual
                            .textSelection(.enabled)
                            .environment(\.openURL, .agentWebLink)
                    }
                } else {
                    LaunchProgressView("Reading the conversation…", waitingOn: "the agent's transcript")
                }
            }
            .task(id: phase == .active ? path ?? "" : nil) {
                error = nil
                entries = nil
                guard phase == .active, let client = model.remote else {
                    return
                }

                do {
                    guard let path else {
                        let sidebar = try await client.sidebar()
                        try Task.checkCancellation()
                        guard model.remote === client else {
                            return
                        }
                        guard session.sidebarEntry(in: sidebar)?.transcriptPath != nil else {
                            error = "Reader will open automatically when the Mac publishes this transcript."
                            return
                        }

                        model.sidebar = sidebar
                        return
                    }

                    try await client.followTranscript(at: path) { @MainActor latest in
                        if Task.isCancelled == false {
                            entries = latest
                        }
                    }
                } catch {
                    if Task.isCancelled == false {
                        self.error = error.localizedDescription
                    }
                }
            }
            .id(attempt)
        }
    }

    extension OpenURLAction {
        static let agentWebLink = Self { url in
            guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil else {
                return .discarded
            }

            return .systemAction
        }
    }
#endif
