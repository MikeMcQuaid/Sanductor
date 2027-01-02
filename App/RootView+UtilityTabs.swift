import PRFeature
import ReviewFeature
import SanductorData
import SanductorDomain
import SwiftUI
import TerminalUI

// MARK: Utility tab content

extension RootView {
    /// The agent terminal: copies are prose, so multi-line copies
    /// reflow for pasting into chat and pull request bodies.
    func agentTerminal(for session: AgentSession, in worktreePath: String, isActive: Bool) -> some View {
        func attach(size: (Int, Int)?) -> [String] {
            session.paneID.map { dependencies.service.attachCommand(paneID: $0, size: size) } ?? []
        }
        return TerminalPaneView(
            command: attach(size: nil),
            sizedCommand: { attach(size: ($0, $1)) },
            reflowsCopies: true,
            isActive: isActive,
            stageAttachment: dependencies.service.stageDroppedFile,
            onCopyReply: { await dependencies.service.lastReply(agent: session.agent, in: worktreePath) },
            reattachRequest: dependencies.dashboard.reattachRequests[session.name] ?? 0,
        )
        // A hair of room either side: the agent's own frames draw to
        // their last column, which sat against the pane's edges.
        .padding(.horizontal, Self.terminalInset)
    }

    /// Swaps a live session between its terminal and its reader.
    func readerToggle(for session: AgentSession) -> some View {
        PaneIconButton(
            "book",
            help: "Read the formatted conversation and send a short reply",
            isOn: dependencies.dashboard.readerSessions.contains(session.name),
        ) {
            dependencies.dashboard.readerSessions.formSymmetricDifference([session.name])
        }
    }

    /// The strip's Copy Last Reply, for a session showing its
    /// reader, whose terminal and its menu are out of reach.
    func copyLastReply(of session: AgentSession, in worktreePath: String) {
        let clipboard = ClipboardCopy()
        Task {
            await MarkdownClipboard.copy(to: clipboard) {
                await dependencies.service.lastReply(agent: session.agent, in: worktreePath)
            }
        }
    }

    /// The host shell terminal, a plain local shell on the pane's
    /// own PTY: no server to wedge and nothing left behind when the
    /// app quits. Copies stay verbatim for code. The pane stays
    /// mounted behind other tabs, worktrees and pages, so it reports
    /// whether it is the visible one and yields keyboard focus
    /// otherwise.
    func shellTerminal(
        at path: String,
        onExit: @escaping @MainActor () -> Void,
        isActive: Bool,
    ) -> TerminalPaneView {
        TerminalPaneView(
            shellIn: path,
            environment: dependencies.service.shellEnvironment(),
            isActive: isActive,
            onProcessTerminated: onExit,
        )
    }

    /// The one editor implementation, filling whichever slot asked:
    /// the utility pane's Editor tab or the centre pane. The file a
    /// command waits on goes only to the preferred slot, so it can
    /// never take over both, and the move button is offered only
    /// while the other slot could take the file.
    func editorPane(for item: WorktreeItem, role: EditorPane.Role) -> some View {
        let path = item.worktree.path
        let prefersCentre = centreShowsEditor(for: item)
        let canMove = role == .centre || centreCanShowEditor(for: item)
        return EditorPane(
            listing: FileListingRequest(worktreePath: path, revision: item.revision, session: item.session),
            service: dependencies.service,
            role: role,
            onMoveFile: canMove
                ? { file, line in receiveMoved(file: file, line: line, at: path, into: role.other) }
                : nil,
            // The closure stays a non-final argument: the formatter
            // rewrites a trailing one after a multiline call.
            onFinishedWaiting: { finishedWaitingEdit() },
            waitingEdit: (role == .centre) == prefersCentre ? waitingEdit(in: path) : nil,
        )
        .id(path)
    }

    /// The worktree the review surfaces describe: on the repository
    /// page, the conversation selected in the list wins, so clicking
    /// around conversations retargets Review and PRs.
    func reviewTarget(for item: WorktreeItem, conversationPath: String?) -> WorktreeItem {
        guard item.worktree.path == item.worktree.repositoryPath,
              let path = conversationPath,
              let match = repositoryItems(for: item).first(where: { $0.worktree.path == path })
        else {
            return item
        }

        return match
    }

    /// The non-terminal utility tabs' content.
    func switchedUtility(for item: WorktreeItem, conversationPath: String?) -> some View {
        let target = reviewTarget(for: item, conversationPath: conversationPath)
        // Review, the editor and the pull requests stay mounted and
        // hide, rather than being rebuilt on every tab switch: each
        // costs a git or GitHub read to come back, and flipping
        // between them showed a loading state every time.
        let shown = utilityTab
        // Top-aligned, as each of these was before they shared a
        // stack: a pane with nothing in it belongs at the top of the
        // pane, not floating in the middle of it.
        return ZStack(alignment: .top) {
            ReviewView(
                worktree: target.worktree,
                branchStatus: dependencies.dashboard.publishedItem(target).branchStatus,
                git: dependencies.git,
                github: dependencies.github,
                service: dependencies.service,
                localReviews: dependencies.localReviews,
            )
            .hidden(shown != .review)
            editorPane(for: item, role: .utility)
                .hidden(shown != .editor)
            pullRequestsPane(for: item, target: target)
                .hidden(shown != .pullRequests)
            if shown == .errors {
                ErrorsPane(
                    isVisible: dependencies.dashboard.isWindowVisible && showsUtility && isCovered == false,
                    quota: dependencies.agentQuota,
                )
            }
        }
        .environment(\.startAutofixAgent) { state, branch in
            await dependencies.dashboard.startAutofixAgent(
                for: state,
                branch: branch,
            ) { await resumeLatest(in: $0) }
        }
    }

    /// The Pull requests tab, out of the stack for its length.
    func pullRequestsPane(for item: WorktreeItem, target: WorktreeItem) -> some View {
        PullRequestsView(
            repository: Repository(
                name: target.worktree.repositoryName,
                path: target.worktree.isHostDirectory
                    ? target.worktree.path
                    : target.worktree.repositoryPath,
            ),
            items: repositoryItems(for: item),
            github: dependencies.github,
            service: dependencies.service,
            store: dependencies.store,
            branch: target.worktree.branch,
            worktreePath: target.worktree.path,
            defaultBranch: defaultBranch(of: item),
            isMainCheckout: target.worktree.path == target.worktree.repositoryPath,
            onStartAgent: startAgentAction(for: target.worktree),
        )
    }

    /// The Pull requests tab's Start Agent action, nil for a host
    /// directory, which is no repository of the sandbox's.
    func startAgentAction(for worktree: Worktree) -> StartAgentAction? {
        guard worktree.isHostDirectory == false else {
            return nil
        }

        let repository = Repository(name: worktree.repositoryName, path: worktree.repositoryPath)
        return { number, immediately in
            Task {
                await dependencies.dashboard.startAgent(
                    onPullRequest: number,
                    repository: repository,
                    immediately: immediately,
                )
            }
        }
    }
}
