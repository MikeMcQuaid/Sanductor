import Foundation
import SanductorDomain

// MARK: - SessionServiceError

/// A user-facing service failure with a plain message.
struct SessionServiceError: Error, LocalizedError {
    // MARK: Lifecycle

    /// Creates an error with its displayed message.
    init(_ message: String) {
        self.message = message
    }

    // MARK: Internal

    let message: String

    var errorDescription: String? {
        message
    }
}

// MARK: - SessionService

/// Orchestrates the core loop: worktrees, sessions, review actions
/// and lifecycle. Feature models call this; it composes the clients.
/// Deletion and the repository sessions browser live in their own
/// extension file.
public struct SessionService: Sendable {
    // MARK: Lifecycle

    /// Creates the service.
    public init(
        paths: WorkspacePaths,
        git: GitClient,
        herdr: HerdrClient,
        github: GitHubClient,
        transcripts: TranscriptReader,
        spool: EventSpool,
        store: MetadataStore,
        runners: [any AgentRunner],
        processes: any ProcessRunner = FoundationProcessRunner(),
        launcher: SandvaultLauncher? = nil,
        summariser: FoundationModelClient = FoundationModelClient(),
        progress: @escaping LaunchReporter = silentLaunchReporter,
    ) {
        self.paths = paths
        codexIndex = CodexTranscriptIndex(root: paths.sandboxHome + "/.codex/sessions")
        self.git = git
        self.herdr = herdr
        self.github = github
        pullRequests = PullRequestStore(github: github, store: store)
        self.transcripts = transcripts
        self.spool = spool
        self.store = store
        self.runners = runners
        self.processes = processes
        self.launcher = launcher ?? SandvaultLauncher(hostUser: paths.hostUser)
        self.summariser = summariser
        self.progress = progress
    }

    // MARK: Public

    /// The worktree the sidebar has selected, as the storage bus
    /// names it: what is read from disk among directories of your
    /// own. A closure lets tests name one without writing defaults
    /// every other test in the process reads.
    public var selectedWorktreePath: @Sendable () -> String? = {
        UserDefaults.standard.string(forKey: selectedWorktreeKey)
    }

    /// The non-admin account that runs agents and their shells.
    public var sandboxUser: String {
        launcher.sandboxUser
    }

    /// The repositories in the shared workspace.
    public func repositories() -> [Repository] {
        git.repositories(under: paths.repositoriesDirectory)
    }

    /// A copy narrating into another log, herdr's steps included, so
    /// launches running side by side each keep their own.
    public func reporting(to reporter: @escaping LaunchReporter) -> Self {
        var service = self
        service.progress = reporter
        service.herdr.progress = reporter
        return service
    }

    /// A watcher over the workspace roots whose file-system events
    /// decide when a repository's git is worth reading again.
    public func makeWorkspaceWatcher() -> WorkspaceWatcher {
        WorkspaceWatcher(roots: [paths.repositoriesDirectory, paths.worktreesDirectory])
    }

    /// Creates a worktree and branch for a prompt and starts the
    /// agent in herdr with the picked model, effort and the prompt
    /// as its initial message. Returns the session name.
    @preconcurrency
    public func createSession(
        repository: Repository,
        prompt: String,
        agent: AgentKind,
        options: AgentLaunchOptions = AgentLaunchOptions(),
        baseBranch: String? = nil,
        composing: @Sendable (String) -> String = \.self,
    ) async throws -> String {
        // The version probe costs a sandbox launch of its own, so it
        // runs beside the naming and the worktree rather than in
        // front of the agent. Clear quarantine before probing so
        // Gatekeeper will allow a newly installed CLI to start.
        let token = try await repositoryToken(for: options, at: repository.path)
        let prepared = try await preparePrompt(prompt, composing: composing)
        try validate(options, for: agent)
        await clearQuarantine(for: agent)
        async let probed = probeVersion(of: agent)
        await progress("Naming the branch from the prompt and checking the installed agent version")
        let name = await branchName(for: prepared.template)
        await progress("Creating the worktree for `" + name + "`")
        let slot = try await createWorktree(repository: repository, named: name, base: baseBranch)
        return try await start(
            prompt: prepared,
            agent: agent,
            options: options,
            slot: slot,
            probed: probed,
            repositoryToken: token,
        )
    }

    /// The repository's worktree directory.
    public func worktreeContainer(repository: Repository) -> String {
        paths.worktreesDirectory + "/" + repository.name
    }

    // MARK: Internal

    /// The most search hits returned to the UI.
    static let searchHitLimit = 200

    /// The most files the fuzzy finder considers.
    static let fileListLimit = 5_000

    /// ripgrep output splits into path, line and text.
    static let searchFieldSplits = 2

    /// Finds Codex conversations by their embedded working
    /// directory, sharing one index across all copies of this service.
    let codexIndex: CodexTranscriptIndex
    let pullRequests: PullRequestStore
    let refReads: SharedReads<String, Never> = .init()
    let stackReads: SharedReads<BranchStack, Never> = .init()
    let stackFactReads: SharedReads<StackFacts, Never> = .init()

    /// Names branches from prompts on device.
    let summariser: FoundationModelClient

    let paths: WorkspacePaths
    let git: GitClient
    var herdr: HerdrClient
    let github: GitHubClient

    let transcripts: TranscriptReader
    let spool: EventSpool
    let store: MetadataStore
    let agentVersions: AgentVersions = .init()
    let runners: [any AgentRunner]
    let processes: any ProcessRunner
    let launcher: SandvaultLauncher

    var readRepositoryToken: @Sendable (String) throws -> KeychainPassword? = KeychainPasswords.repositoryTokens.read
    var storeRepositoryToken: @Sendable (String, KeychainPassword, KeychainPasswords.StoreMode) throws -> Void =
        KeychainPasswords.repositoryTokens.store
    var removeExpiredRepositoryTokens: @Sendable (String?, Date) throws -> Void =
        KeychainPasswords.repositoryTokens.removeExpired

    var promptSecret: @Sendable (String) throws -> String? = PromptSecrets.read

    /// Where launches narrate their steps.
    var progress: LaunchReporter

    /// See `OverwriteTips`; a default so the public init is
    /// untouched.
    let overwriteTips: OverwriteTips = .init()

    /// See `HostFactsCache`; a default so the public init is
    /// untouched, and a class so every copy of the service shares
    /// what each directory of your own last said.
    let hostFacts: HostFactsCache = .init()

    /// See `PaneLoads`; a default so the public init is untouched,
    /// and a class so every copy of the service shares one set of
    /// pane shells and busy spells.
    let paneLoadCache: PaneLoads = .init()

    /// See `ForkRemotes`; a default so the public init is
    /// untouched, and a class so every copy of the service shares
    /// which fork each checked-out pull request belongs to.
    let forkRemotes: ForkRemotes = .init()

    /// See `LastPanes`; a default so the public init is untouched,
    /// and a class so every copy of the service holds one answer.
    let lastPanes: LastPanes = .init()

    /// See `FileListings`; a default so the public init is
    /// untouched, and a class so every copy of the service shares
    /// one set of in-flight listings.
    let fileListings: FileListings = .init()

    /// See `InFlightFetches`; shared by every copy like the listings.
    let inFlightFetches: InFlightFetches = .init()
    let keychainCheck: KeychainCheck = .init()
    let feedbackCollector: FeedbackCollector = .init()

    let autofixCoordinator: AutofixCoordinator = .init()

    func runner(for agent: AgentKind) -> any AgentRunner {
        runners.first { $0.kind == agent } ?? ClaudeCodeRunner()
    }

    func agentKind(of sessionName: String) -> AgentKind? {
        AgentKind.allCases.first { sessionName.hasSuffix("--" + $0.rawValue) }
    }

    func rememberResumeID(sessionName: String, worktreePath: String) {
        guard let agent = agentKind(of: sessionName),
              let directory = runner(for: agent).transcriptDirectory(
                  workingDirectory: worktreePath,
                  sandboxHome: paths.sandboxHome,
              ),
              let transcript = transcripts.latestTranscript(in: directory)
        else {
            return
        }

        store.update { metadata in
            metadata.resumeIDs[sessionName] = transcripts.resumeID(of: transcript)
        }
    }

    /// Launches an agent in a prepared worktree slot: prompt file,
    /// herdr workspace, paste, metadata.
    func start(
        prompt: SessionPrompt,
        agent: AgentKind,
        options: AgentLaunchOptions,
        slot: WorktreeSlot,
        probed version: String? = nil,
        repositoryToken: RepositoryTokenDelivery? = nil,
    ) async throws -> String {
        try requireSandboxWorkspace(slot.path)

        if let repositoryToken {
            try await checkTokenTarget(repositoryToken.repositoryKey, at: slot.path)
        }
        let launch = try validate(options, for: agent)
        let sessionName = SessionName.make(repository: slot.repository.name, branch: slot.branch, agent: agent)
        let agentRunner = runner(for: agent)
        let arguments = agentRunner.optionArguments(model: launch.model, effort: launch.effort)
        let catalogue = store.load().modelCatalogues[agent.rawValue]
        let model = launch.model ?? catalogue?.models.first
        let effort = launch.effort ?? model.flatMap { catalogue?.defaultEfforts[$0] } ?? agentRunner.defaultEffort
        await progress("Writing the prompt file")
        let promptFile = try PromptPayload.write(prompt.delivery, paths: paths, store: store)

        // The prompt travels inside the launch command, read from
        // its file as the agent starts: pasting it after launch
        // raced the agent's terminal setup, which flushed pending
        // input and lost the prompt (Codex reliably, Claude Code
        // sometimes).
        try await startFresh(
            sessionName: sessionName,
            directory: slot.path,
            command: agentRunner.launchCommand(extraArguments: arguments, promptFile: promptFile),
            probed: version,
            attributionArguments: agentRunner.optionArguments(model: model, effort: effort),
            repositoryToken: repositoryToken,
        )

        await progress("Recording the session `" + sessionName + "`")
        store.update { metadata in
            metadata.prompts[sessionName] = prompt.template
            metadata.arguments[sessionName] = arguments
            metadata.resumeIDs[sessionName] = nil
            metadata.resumedAt[sessionName] = nil
            metadata.sessionsByWorktree[slot.path] = sessionName
            metadata.intentionallyClosed.removeAll { $0 == slot.path }
        }
        await awaitReady(sessionName: sessionName)
        return sessionName
    }
}
