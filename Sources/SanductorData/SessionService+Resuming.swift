import Foundation
import SanductorDomain

/// Getting an agent running again in a worktree. Resuming fails in
/// ways that look like success: the agent starts, refuses the
/// conversation it was handed and exits back to its pane's shell,
/// so the label is taken and the terminal attaches to an empty
/// prompt. Every way in therefore replaces whatever holds the label
/// and is checked for still being alive a moment later.
extension SessionService {
    typealias ResumeAttempt = (command: String, resumeID: String?)

    /// Resumes the session last recorded in a worktree, whether or
    /// not a live workspace still carries it, and whether or not
    /// the one that does is still alive: a refused conversation
    /// leaves an empty shell holding the label, so every way in is
    /// tried until one is still running.
    public func resumeWorktree(_ worktree: Worktree, repositoryTokenID: String? = nil) async throws {
        guard let sessionName = store.load().sessionsByWorktree[worktree.path] else {
            throw CommandError(
                command: "resume " + worktree.path,
                result: ProcessResult(status: 1, standardOutput: "", standardError: "No session recorded here yet"),
            )
        }
        guard let agent = agentKind(of: sessionName) else {
            throw CommandError(
                command: "resume " + sessionName,
                result: ProcessResult(status: 1, standardOutput: "", standardError: "Unknown agent in session name"),
            )
        }

        await progress("Backing up the conversation")
        await backUpConversation(of: worktree)
        try await start(
            sessionName: sessionName,
            directory: worktree.path,
            trying: resumeCommands(sessionName: sessionName, agent: agent, worktreePath: worktree.path),
            repositoryTokenID: repositoryTokenID,
        )
    }

    /// Relaunches a past conversation in its own worktree, replacing
    /// whatever session is already there. An agent that will not
    /// take the conversation back (one it has rolled away, or a
    /// version that no longer reads that transcript) exits at once,
    /// so the worktree's other conversations and then a fresh
    /// session are tried rather than leaving a dead pane behind.
    @discardableResult
    public func resumePast(
        _ past: TranscriptSession, worktree: Worktree, repositoryTokenID: String? = nil,
    ) async throws -> String {
        let sessionName = SessionName.make(
            repository: worktree.repositoryName,
            branch: worktree.branch,
            agent: past.agent,
        )
        let preferred = runner(for: past.agent).resumeCommand(resumeID: past.resumeID, extraArguments: "")
        var commands = await resumeCommands(
            sessionName: sessionName,
            agent: past.agent,
            worktreePath: worktree.path,
        ).filter { $0.command != preferred }
        commands.insert((preferred, past.resumeID), at: 0)
        try await start(
            sessionName: sessionName, directory: worktree.path, trying: commands, repositoryTokenID: repositoryTokenID,
        )
        await ConversationBackup(paths: paths).store(past, worktree: worktree)
        return sessionName
    }

    /// Recreate the original directory independently of the new branch name.
    public func resumeInNewWorktree(
        _ past: TranscriptSession, repository: Repository, restoring originalPath: String,
    ) async throws -> String {
        let seed = past.title.isEmpty ? past.id : past.title
        let slot = try await createWorktree(
            repository: repository, named: branchName(for: "resume " + seed), restoring: originalPath,
        )
        let sessionName = SessionName.make(repository: repository.name, branch: slot.branch, agent: past.agent)
        let agentRunner = runner(for: past.agent)
        if slot.path != originalPath {
            await progress("Copying the transcript into the new worktree")
            copyTranscript(past, intoWorktree: slot.path, using: agentRunner)
        }
        try await startFresh(
            sessionName: sessionName,
            directory: slot.path,
            command: agentRunner.resumeCommand(resumeID: past.resumeID, extraArguments: ""),
        )
        remember(sessionName: sessionName, worktreePath: slot.path, resumeID: past.resumeID)
        await awaitReady(sessionName: sessionName)
        return sessionName
    }

    /// Starts a session under a name, trying each command in turn
    /// until one is still running, and killing whatever holds the
    /// name before each attempt. Throws when none of them stayed up.
    func start(
        sessionName: String, directory: String, trying commands: [ResumeAttempt], repositoryTokenID: String? = nil,
    ) async throws {
        var failure: any Error?
        for (command, resumeID) in commands {
            let token = try await repositoryToken(for: .init(repositoryTokenID: repositoryTokenID), at: directory)
            await progress("Trying `" + command.prefix(Self.commandPreview) + "`")
            do {
                try await startFresh(
                    sessionName: sessionName, directory: directory, command: command, repositoryToken: token,
                )
            } catch {
                failure = error
                continue
            }
            let started = Date()
            await progress("Checking the agent is still running")
            if await isRunning(sessionName: sessionName) {
                remember(sessionName: sessionName, worktreePath: directory, resumeID: resumeID, at: started)
                await awaitReady(sessionName: sessionName)
                return
            }
        }
        throw failure ?? CommandError(
            command: commands.last?.command ?? sessionName,
            result: ProcessResult(
                status: 1,
                standardOutput: "",
                standardError: "The agent exited as soon as it started",
            ),
        )
    }

    /// Waits until herdr detects the launched agent's interface, so
    /// the page narrating the launch stays until the agent is there
    /// to take input, rather than switching to a pane that is still
    /// booting. A pane running something herdr could never recognise
    /// as an agent has nothing to wait for, and a detection that
    /// never comes stops the wait after a minute rather than forever.
    func awaitReady(sessionName: String) async {
        await progress("Waiting for the agent's interface to come up")
        let agents = AgentKind.allCases.map(\.rawValue)
        var sawFinished = false
        for _ in 0 ..< Self.readyPolls {
            let panes = await (try? herdr.panes()) ?? []
            guard let pane = panes.first(where: { $0.sessionName == sessionName }) else {
                return
            }

            let unrecognisable = pane.foregroundCommand.map { agents.contains($0) == false } ?? false
            // One finished reading is not the truth: herdr reports a
            // pane finished in the instant between its creation and
            // the command's process registering, and returning on
            // that flicker showed a live session as ended. Finished
            // only counts when two consecutive readings agree.
            let finished = pane.isFinished && sawFinished
            sawFinished = pane.isFinished
            if finished || pane.activity != nil || unrecognisable {
                await progress(pane.activity == nil
                    ? "The pane is running `" + (pane.foregroundCommand ?? "nothing") + "`; nothing more to wait for"
                    : "The agent's interface is up")
                return
            }

            // A cancelled sleep ends the wait rather than spinning
            // the listings back to back.
            guard await (try? Task.sleep(for: .seconds(Self.readyPollSeconds))) != nil else {
                return
            }
        }
    }

    /// Copies a worktree's newest conversation somewhere the sandbox
    /// cannot reach, and says where it went. Called wherever a
    /// conversation is about to be relied on or left behind, since
    /// those are the moments it is worth having a copy of.
    func backUpConversation(of worktree: Worktree) async {
        guard let newest = await sessionsInDirectories(of: worktree.path, liveSession: nil).first else {
            return
        }

        await ConversationBackup(paths: paths).store(newest, worktree: worktree)
    }

    /// Copies the conversation of every worktree with a running
    /// session, at most once an hour each and only when the
    /// transcript has moved on. A session can run for a day between
    /// being started and being closed, and a copy taken only at
    /// those two moments would be a day stale when the sandbox went
    /// away. Off the caller's actor: this reads and copies files
    /// while the window is being used.
    @concurrent
    func backUpRunningConversations(_ groups: [RepositoryGroup]) async {
        let backedUpAt = store.load().conversationBackupAt
        var copied = [String]()
        let now = Date()
        for item in groups.flatMap(\.items) where item.session?.status == .running {
            let last = backedUpAt[item.worktree.path] ?? .distantPast
            guard now.timeIntervalSince(last) >= Self.backupIntervalSeconds else {
                continue
            }

            await backUpConversation(of: item.worktree)
            copied.append(item.worktree.path)
        }
        guard copied.isEmpty == false else {
            return
        }

        store.update { metadata in
            for path in copied {
                metadata.conversationBackupAt[path] = now
            }
        }
    }

    /// The ways to continue a worktree's own agent, best first: the
    /// conversation recorded for it, then the conversations its
    /// transcripts still name, then a fresh one. Relaunching with
    /// the original prompt is deliberately not among them: it would
    /// re-run the whole task against an already changed worktree.
    func resumeCommands(sessionName: String, agent: AgentKind, worktreePath: String) async -> [ResumeAttempt] {
        let metadata = store.load()
        let arguments = metadata.arguments[sessionName] ?? ""
        let agentRunner = runner(for: agent)
        var ids = await sessionsInDirectories(of: worktreePath, liveSession: nil, agent: agent)
            .prefix(Self.transcriptAttempts)
            .map(\.resumeID)
        // The Codex index already accounts for a later /new in the same pane.
        if let recorded = metadata.resumeIDs[sessionName], agent != .codexCLI || ids.contains(recorded) == false {
            ids.removeAll { $0 == recorded }
            ids.insert(recorded, at: 0)
        }
        var commands: [ResumeAttempt] = ids.map { id in
            (agentRunner.resumeCommand(resumeID: id, extraArguments: arguments), id)
        }
        commands.append((agentRunner.launchCommand(extraArguments: arguments, promptFile: nil), nil))
        return commands
    }

    // MARK: Private

    /// How often a running session's conversation is copied: often
    /// enough that little is lost, rarely enough that copying a long
    /// transcript is never in anyone's way.
    private static let backupIntervalSeconds = 3_600.0

    /// How much of a command a narrated step shows; the prompt
    /// rides inside the command and can be long.
    private static let commandPreview = 120

    /// How long to wait for the agent's interface before giving up
    /// on detection and showing the pane anyway.
    private static let readyPolls = 120
    private static let readyPollSeconds = 0.5

    /// How many recorded conversations to offer the agent before
    /// giving up on continuing one: the newest few are the ones a
    /// resume plausibly means.
    private static let transcriptAttempts = 3

    /// How long a session has to survive to count as started, as
    /// polls: an agent that refuses its conversation exits at once,
    /// well inside this.
    private static let livenessPolls = 4
    private static let livenessPollMilliseconds = 350

    /// Whether the session is still there with its agent running
    /// shortly after starting. Only a matching, finished pane fails
    /// the check; a missing pane or failed listing cannot justify
    /// replacing an agent that is still starting.
    private func isRunning(sessionName: String) async -> Bool {
        for _ in 0 ..< Self.livenessPolls {
            // Cancellation leaves the answer as it stands: a live
            // agent must never read as dead, since the caller's
            // retry would kill it.
            guard await (try? Task.sleep(for: .milliseconds(Self.livenessPollMilliseconds))) != nil else {
                return true
            }
            guard let panes = try? await herdr.panes() else {
                continue
            }

            if let pane = panes.first(where: { $0.sessionName == sessionName }), pane.isFinished {
                return false
            }
        }
        return true
    }

    /// Copies a transcript into the working directory's own
    /// transcript directory, because agents look sessions up by
    /// working directory; nothing to copy for one flat tree.
    private func copyTranscript(
        _ past: TranscriptSession,
        intoWorktree worktreePath: String,
        using agentRunner: any AgentRunner,
    ) {
        guard agentRunner.scopesTranscriptsByWorkingDirectory,
              let directory = agentRunner.transcriptDirectory(
                  workingDirectory: worktreePath,
                  sandboxHome: paths.sandboxHome,
              )
        else {
            return
        }

        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try? FileManager.default.copyItem(atPath: past.path, toPath: directory + "/" + past.resumeID + ".jsonl")
    }

    private func remember(sessionName: String, worktreePath: String, resumeID: String?, at started: Date = Date()) {
        store.update { metadata in
            metadata.resumeIDs[sessionName] = resumeID
            metadata.resumedAt[sessionName] = resumeID == nil ? nil : started
            metadata.sessionsByWorktree[worktreePath] = sessionName
            metadata.intentionallyClosed.removeAll { $0 == worktreePath }
        }
    }
}
