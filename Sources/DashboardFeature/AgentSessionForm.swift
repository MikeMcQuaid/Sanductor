import SanductorData
import SanductorDomain
import SwiftUI
import TerminalUI

/// The one session-creation form, shared by the New Session sheet and
/// the per-worktree pane: source (typed prompt, or an open issue, pull
/// request, discussion or security advisory), agent,
/// model and effort.
struct AgentSessionForm: View {
    // MARK: Internal

    /// Where the draft is kept between forms and launches.
    static let promptKey = "newSessionPrompt"

    let model: DashboardModel

    /// The repository the session targets, nil until picked.
    let repository: Repository?

    /// The worktree this form starts an agent in, nil on the new
    /// session form; a failed launch's retry finds its form by it.
    var worktreePath: String?

    /// Whether the issue and pull request pickers take several picks,
    /// each its own session; a worktree's own form is one place.
    var picksSeveral = false

    let submitTitle: String
    let submitHelp: String

    var onSourceChange: (@MainActor (PromptSource) -> Void)?
    let onSubmit: @MainActor (Submission) async -> Void

    var body: some View {
        Group {
            if isStarting || isLaunchingElsewhere {
                if let progress = model.launchProgresses[worktreePath ?? model.selection?.id ?? ""] {
                    LaunchProgressView("Starting the agent…", progress: progress)
                } else {
                    LaunchProgressView("Preparing the agent launch…", waitingOn: "the launch to begin")
                }
            } else {
                form.disabled(promptEditor.isStaging)
            }
        }
        .loadPromptSecretNames(when: prompt.contains("$"))
        .task(id: repository?.id ?? "") { await reloadSources() }
        .onChange(of: source) { onSourceChange?(source) }
        // A worktree's form is already on screen when its retry asks.
        .onChange(of: model.launchRetry) { applyRetry() }
    }

    // MARK: Private

    @State private var tokenRequest: RepositoryTokenRequest = .init()

    @State private var source: PromptSource = .prompt
    /// The last agent, model and effort come back next time: the
    /// agent persists by name beside the model and effort that
    /// always did, because a persisted Codex model over a fresh
    /// default of Claude once launched Claude with a GPT id.
    @AppStorage("agentKind")
    private var agentKindName = AgentKind.claudeCode.rawValue

    /// Kept per source: issues and pull requests share one numbering,
    /// so an issue's number carried over to the pull request picker
    /// would start a launch the picker did not show.
    @State private var issueNumbers: Set<Int> = []
    @State private var pullRequestNumbers: Set<Int> = []
    @State private var ghsaID: String?
    @State private var discussionURL: String?

    /// Guards against double submission: creating a worktree takes
    /// seconds, and a second click during it started a second
    /// session.
    @State private var isStarting = false
    @State private var issues: [IssueSummary] = []
    @State private var pullRequests: [PullRequestSummary] = []
    /// Until the fetch answers, an empty list is not yet proven empty.
    @State private var isLoadingSources = false
    /// The one thing typed here, whichever source is chosen: the
    /// whole prompt when there is no issue or pull request, and what
    /// to say about one when there is. Two fields meant choosing an
    /// issue after typing looked exactly like the app throwing the
    /// typing away.
    @AppStorage(Self.promptKey)
    private var prompt = ""
    @StateObject private var promptEditor: PromptTextView = .init()
    @AppStorage("agentModel")
    private var agentModel = ""
    @AppStorage("agentEffort")
    private var agentEffort = ""

    /// A retry starts this worktree's launch without the form; the
    /// form still has to stand aside for it.
    private var isLaunchingElsewhere: Bool {
        worktreePath.map { model.launchProgresses[$0] != nil } ?? false
    }

    private var agent: Binding<AgentKind> {
        Binding(
            get: { AgentKind(rawValue: agentKindName) ?? .claudeCode },
            set: { agentKindName = $0.rawValue },
        )
    }

    private var submitDisabled: Bool {
        guard repository != nil,
              model.launchChoices(for: agent.wrappedValue).supports(model: agentModel, effort: agentEffort)
        else {
            return true
        }

        switch source {
        case .prompt:
            return prompt.isEmpty

        case .issue,
             .pullRequest:
            return pickedNumbers.isEmpty

        case .advisory:
            return ghsaID == nil

        case .discussion:
            return discussionURL == nil
        }
    }

    private var pickedNumbers: Set<Int> {
        switch source {
        case .issue:
            issueNumbers

        case .pullRequest:
            pullRequestNumbers

        case .advisory,
             .discussion,
             .prompt:
            []
        }
    }

    private var startTitle: String {
        if promptEditor.isStaging {
            "Attaching…"
        } else if pickedNumbers.count > 1 {
            "Start " + String(pickedNumbers.count) + " agents"
        } else {
            submitTitle
        }
    }

    private var tokenPath: String? {
        worktreePath ?? repository?.path
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            Picker("Source", selection: $source) {
                ForEach(PromptSource.allCases, id: \.self) { source in
                    Text(source.title).tag(source)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .hoverHelp(
                "Where the prompt comes from: typed text, an open issue, pull request or discussion,"
                    + " or a security advisory in triage or draft",
            )
            AgentOptionPickers(
                agent: agent,
                model: $agentModel,
                effort: $agentEffort,
            ) { model.launchChoices(for: $0) }
            sourceFields
            RepositoryTokenCheck(service: model.service, path: tokenPath, request: $tokenRequest)
                .id(tokenPath)
            HStack {
                SavedPromptMenu(model: model, repositoryPath: repository?.path) { saved in
                    guard let text = promptEditor.prepend(saved) else {
                        ErrorLog.shared.report("Could not read the prompt editor. Your draft has been kept.")
                        return
                    }

                    prompt = text
                }
                Spacer()
                submitButton
            }
        }
    }

    /// The submit button, on Cmd-Return since plain Return types a
    /// newline in the prompt editor.
    private var submitButton: some View {
        Button(isStarting ? "Starting…" : startTitle) { submit() }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(submitDisabled || isStarting || tokenRequest.blocksLaunch(at: tokenPath))
            .hoverHelp(submitHelp)
    }

    @ViewBuilder private var sourceFields: some View {
        switch source {
        case .prompt:
            PromptEditor(text: $prompt, view: promptEditor, service: model.service)
                .frame(minHeight: Self.promptHeight)
                .border(.separator)

        case .advisory,
             .discussion,
             .issue,
             .pullRequest:
            SourcePicker(
                model: model,
                source: source,
                repository: repository,
                picksSeveral: picksSeveral,
                issueNumbers: $issueNumbers,
                pullRequestNumbers: $pullRequestNumbers,
                ghsaID: $ghsaID,
                discussionURL: $discussionURL,
                issues: issues,
                pullRequests: pullRequests,
                isLoadingSources: isLoadingSources,
            )
            .id(repository?.id ?? "")
            PromptEditor(text: $prompt, view: promptEditor, service: model.service)
                .frame(minHeight: Self.contextHeight)
                .border(.separator)
                .hoverHelp("Context appended to each fetched title and body; anything typed first is kept")
        }
    }

    private func reloadSources() async {
        issueNumbers = []
        pullRequestNumbers = []
        ghsaID = nil
        discussionURL = nil
        applyRetry()
        guard let repository else {
            issues = []
            pullRequests = []
            isLoadingSources = false
            return
        }

        // The cache paints the pickers instantly; the fetch refreshes
        // them in place.
        isLoadingSources = true
        let cached = model.cachedOpenSources(repository: repository)
        issues = cached.issues
        pullRequests = cached.pullRequests
        // A fetch for a repository no longer picked must not overwrite
        // the current one's lists or end its loading state.
        let freshIssues = await model.openIssues(repository: repository)
        guard Task.isCancelled == false else {
            return
        }

        issues = freshIssues
        let freshPullRequests = await model.openPullRequests(repository: repository)
        guard Task.isCancelled == false else {
            return
        }

        pullRequests = freshPullRequests
        isLoadingSources = false
    }

    /// Takes back a failed launch's draft meant for this form: its
    /// text, source and pick.
    private func applyRetry() {
        guard let retry = model.launchRetry, retry.worktreePath == worktreePath,
              retry.repositoryPath == repository?.path
        else {
            return
        }

        model.launchRetry = nil
        source = retry.draft.source
        let picks = Set([retry.draft.number].compactMap(\.self))
        issueNumbers = retry.draft.source == .issue ? picks : []
        pullRequestNumbers = retry.draft.source == .pullRequest ? picks : []
        ghsaID = retry.draft.ghsaID
        discussionURL = retry.draft.discussionURL
        promptEditor.replace(with: retry.draft.text)
        prompt = retry.draft.text
        tokenRequest.isRequested = retry.draft.options.repositoryTokenID != nil
        agentKindName = retry.draft.agent.rawValue
        let choices = model.launchChoices(for: retry.draft.agent)
        agentModel = retry.draft.options.model ?? choices.defaultModel
        agentEffort = retry.draft.options.effort ?? choices.defaultEffort
    }

    private func submit() {
        guard let repository, isStarting == false, promptEditor.isStaging == false,
              tokenRequest.blocksLaunch(at: tokenPath) == false
        else {
            return
        }
        guard let text = promptEditor.capture() else {
            ErrorLog.shared.report("Could not read the prompt editor. Your draft has been kept.")
            return
        }

        isStarting = true
        let submission = Submission(
            repository: repository,
            source: source,
            numbers: pickedNumbers.sorted(),
            ghsaID: ghsaID,
            prompt: source == .prompt ? text : "",
            context: source == .prompt ? "" : text,
            agent: agent.wrappedValue,
            options: AgentLaunchOptions(
                model: agentModel.isEmpty ? nil : agentModel,
                effort: agentEffort.isEmpty ? nil : agentEffort,
                repositoryTokenID: tokenRequest.isRequested ? tokenRequest.approved?.id : nil,
            ),
            discussionURL: discussionURL,
        )
        promptEditor.replace(with: "")
        prompt = ""
        Task {
            await onSubmit(submission)
            isStarting = false
        }
    }
}
