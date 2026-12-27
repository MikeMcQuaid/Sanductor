#if os(iOS)
    import SanductorCloud
    import SanductorDomain
    import SanductorInterface
    import SanductorRemote
    import SwiftUI

    /// The iPhone's repository navigation and selected agent terminal.
    public struct MobileRootView: View {
        // MARK: Lifecycle

        public init(model: MobileModel) {
            self.model = model
        }

        // MARK: Public

        public var body: some View {
            NavigationStack {
                MobileScreen { header } content: { content }
                    .navigationTitle("Sanductor")
                    .navigationDestination(item: $model.selection) { session in
                        MobileTerminalScreen(model: model, session: session)
                    }
                    .sheet(isPresented: $showsSettings) { MobileSettings(model: model) }
                    .sheet(item: $newRepository) { repository in
                        MobileNewSession(model: model, repository: repository.name)
                    }
                    .alert(
                        "Trust this Mac?",
                        isPresented: hostTrustPresented,
                        presenting: model.pendingHostKey,
                    ) { hostKey in
                        Button("Cancel", role: .cancel) {
                            model.deactivate()
                            model.error = "The host key has not been trusted."
                        }
                        Button("Trust") { model.trustHost(hostKey) }
                    } message: { key in
                        Text("Verify " + (model.activeConfiguration ?? model.configuration).hostIdentity
                            + " on your Mac:\n" + SSHCredentials.fingerprint(key))
                    }
            }
            .overlay {
                if model.isOpeningAlert {
                    LaunchProgressView(spinner: "Opening the Mac's alert…").background(.background)
                }
            }
            .interfaceFont(.body)
            .task {
                await RefreshCadence.maintainDaily {
                    async let alerts: Void = PhoneNotifications.removeExpired()
                    await OwnerAvatar.cleanCache()
                    await alerts
                }
            }
            .onAppear {
                if model.configuration.isValid == false {
                    showsSettings = true
                }
            }
        }

        // MARK: Private

        private static let titleSpacing: CGFloat = 6

        @Bindable private var model: MobileModel
        @State private var showsSettings = false
        @State private var newRepository: Repository?

        private var hostTrustPresented: Binding<Bool> {
            Binding(
                get: { model.pendingHostKey != nil },
                set: { presented in
                    if presented == false {
                        model.pendingHostKey = nil
                    }
                },
            )
        }

        @ViewBuilder private var header: some View {
            Button("Settings", systemImage: "gearshape") { showsSettings = true }
                .labelStyle(.iconOnly)
            if model.isConnected || model.isConnecting {
                Button("Disconnect", systemImage: "network.slash") { model.disconnect() }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.primary)
                    .help("Disconnect")
                    .disabled(model.isCreating)
            } else {
                connectButton
            }
            HStack(spacing: Self.titleSpacing) {
                MobileAppIcon()
                Text("Sanductor").interfaceFont(.subheadline, weight: .semibold)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .accessibilityAddTraits(.isHeader)
            if model.isConnected {
                NewSessionMenu(repositories: model.repositories.map { name in
                    Repository(
                        name: name,
                        path: name,
                        fullName: model.sidebar.first { $0.name == name && $0.owner != nil }?.fullName,
                    )
                }) { newRepository = $0 }
            }
        }

        private var connectButton: some View {
            Button("Connect", systemImage: "network") {
                if model.configuration.isValid {
                    model.reconnect()
                } else {
                    showsSettings = true
                }
            }
            .labelStyle(.iconOnly)
            .foregroundStyle(model.isDisconnected ? Color.blue : .primary)
            .help("Connect")
        }

        @ViewBuilder private var content: some View {
            if model.configuration.isValid == false {
                ContentUnavailableView(
                    "Connect to your Mac",
                    systemImage: "network",
                    description: Text("Open Settings to add your SSH connection."),
                )
            } else if model.isConnected == false {
                if let error = model.error {
                    VStack {
                        ContentUnavailableView(
                            "Could not connect", systemImage: "wifi.exclamationmark", description: Text(error),
                        )
                        Button("Reconnect") { model.reconnect() }.buttonStyle(.glassProminent)
                    }
                } else if model.isDisconnected {
                    ContentUnavailableView {
                        Text("Disconnected")
                    } description: {
                        Text("Your agents are still running on your Mac.")
                        Text("Choose \(Image(systemName: "network")) Connect to return.")
                            .accessibilityLabel("Choose Connect to return.")
                    }
                } else {
                    LaunchProgressView("Connecting", progress: model.progress)
                }
            } else {
                MobileSidebar(model: model, newRepository: $newRepository)
            }
        }
    }

    private struct MobileScreen<Header: View, Content: View>: View {
        // MARK: Internal

        @ViewBuilder let header: Header
        @ViewBuilder let content: Content

        var body: some View {
            VStack(spacing: 0) {
                HStack { header }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .padding(.horizontal, headerInset)
                    .frame(minHeight: headerHeight)
                Divider()
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
            }
            .toolbarVisibility(.hidden, for: .navigationBar)
        }

        // MARK: Private

        private let headerInset: CGFloat = 8
        private let headerHeight: CGFloat = 44
    }

    private struct MobileTerminalScreen: View {
        // MARK: Internal

        let model: MobileModel
        let session: MobileSession

        var body: some View {
            MobileScreen {
                Button("Back", systemImage: "chevron.backward") { dismiss() }
                    .labelStyle(.iconOnly)
                Text(currentSession.branch)
                    .interfaceFont(.subheadline, weight: .semibold)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity)
                    .accessibilityAddTraits(.isHeader)
                if currentSession.agent != nil {
                    Button(
                        showsReader ? "Show terminal" : "Show Reader",
                        systemImage: showsReader ? "terminal" : "book",
                    ) {
                        ready = false
                        showsReader.toggle()
                    }
                    .labelStyle(.iconOnly)
                }
                if let entry = model.sidebarEntry(for: currentSession) {
                    MobileBranchBadges(entry: entry)
                }
            } content: {
                if showsReader, currentSession.agent != nil, model.isConnected {
                    MobileReader(model: model, session: currentSession).id(model.connectionGeneration)
                } else {
                    terminalContent
                }
            }
            .navigationTitle(currentSession.branch)
            .onChange(of: model.connectionGeneration) {
                if handedOff == false {
                    ready = false
                }
            }
        }

        // MARK: Private

        private static let handoffCorner: CGFloat = 16
        private static let handoffDimming = 0.7

        @Environment(\.dismiss)
        private var dismiss
        @Environment(\.colorScheme)
        private var colorScheme
        @State private var showsReader = false
        @State private var ready = false
        @State private var handoffGeneration: UUID?

        private var currentSession: MobileSession {
            model.sessions.first { $0.id == session.id } ?? session
        }

        private var handedOff: Bool {
            handoffGeneration != nil
        }

        private var terminalContent: some View {
            ZStack {
                if model.isConnected || handedOff {
                    terminal
                }
                if handedOff {
                    handoffOverlay
                } else if let error = model.error, model.isConnected == false {
                    VStack {
                        Text(error)
                        Button("Reconnect") { model.reconnect() }.buttonStyle(.glassProminent)
                    }
                    .padding()
                    .background(.regularMaterial)
                } else if ready == false || model.isConnected == false {
                    LaunchProgressView(
                        "Opening agent",
                        waitingOn: model.isConnected ? "the terminal's first frame" : "the SSH connection",
                    )
                    .background(.background)
                }
            }
        }

        private var handoffOverlay: some View {
            VStack {
                Text("This terminal is controlled on another device.")
                    .multilineTextAlignment(.center)
                Button("Take control") { handoffGeneration = nil; ready = false; model.reconnect() }
                    .buttonStyle(.glassProminent)
                    .tint(.blue)
            }
            .padding()
            .background {
                if ready {
                    RoundedRectangle(cornerRadius: Self.handoffCorner)
                        .fill(.regularMaterial)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if ready {
                    Color(uiColor: .systemBackground).opacity(Self.handoffDimming)
                }
            }
        }

        private var terminal: some View {
            let generation = handoffGeneration ?? model.connectionGeneration
            return MobileTerminal(
                model: model,
                session: session,
                onReady: { ready = true },
                onHandoff: { handoffGeneration = generation },
                dark: colorScheme == .dark,
            )
            .id(generation)
            .allowsHitTesting(ready && handedOff == false)
        }
    }
#endif
