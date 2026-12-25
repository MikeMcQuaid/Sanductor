import SanductorDomain
import SanductorInterface
import SwiftUI
import TerminalUI

/// The prompt library, including repository schedules, in Settings.
public struct PromptsView: View {
    // MARK: Lifecycle

    public init(model: PromptsModel, dashboard: DashboardModel) {
        self.model = model
        self.dashboard = dashboard
    }

    // MARK: Public

    public var body: some View {
        VStack(spacing: 0) {
            Picker("Prompts", selection: $showsBuiltIn) {
                Text("Saved").tag(false)
                Text("Built-in").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.vertical, Self.selectorInset)
            if showsBuiltIn {
                builtInLibrary
            } else {
                savedLibrary
            }
        }
        .padding([.horizontal, .bottom])
        .frame(minHeight: Self.height)
        .loadPromptSecretNames()
        .task(id: repositories.compactMap(\.owner)) { OwnerAvatar.preload(repositories.compactMap(\.owner)) }
        .sheet(item: $editing) { prompt in
            PromptEditorSheet(
                prompt: prompt, model: model, repositories: repositories, choices: dashboard.launchChoices,
            )
        }
    }

    // MARK: Private

    private static let selectorInset: CGFloat = 8
    private static let rowInset: CGFloat = 4
    private static let height: CGFloat = 480
    private static let avatarSize: CGFloat = 14

    @State private var showsBuiltIn = false
    @State private var category: BuiltInPrompt.Group?
    @State private var repositoryPath = ""
    @State private var editing: SavedPrompt?

    private let model: PromptsModel
    private let dashboard: DashboardModel

    private var repositories: [Repository] {
        Set(dashboard.groups.map(\.repository.path) + model.prompts.map(\.repositoryPath) + [repositoryPath])
            .filter { $0.isEmpty == false }
            .sorted()
            .map { path in
                dashboard.groups.first { $0.repository.path == path }?.repository
                    ?? Repository(name: URL(filePath: path).lastPathComponent, path: path)
            }
    }

    private var repositoryPrompts: [SavedPrompt] {
        model.prompts
            .filter { repositoryPath.isEmpty || $0.schedule == nil || $0.repositoryPath == repositoryPath }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var builtInLibrary: some View {
        VStack(alignment: .leading) {
            HStack {
                Picker("Category", selection: $category) {
                    Text("All categories").tag(nil as BuiltInPrompt.Group?)
                    ForEach(BuiltInPrompt.Group.allCases, id: \.self) { group in
                        Text(group.rawValue).tag(group as BuiltInPrompt.Group?)
                    }
                }
                Spacer()
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(category.map { [$0] } ?? BuiltInPrompt.Group.allCases, id: \.self) { group in
                        if category == nil {
                            Text(group.rawValue)
                                .interfaceFont(.subheadline)
                                .foregroundStyle(.secondary)
                                .accessibilityAddTraits(.isHeader)
                                .padding(.vertical, Self.rowInset)
                        }
                        ForEach(group.prompts, id: \.key) { prompt in
                            BuiltInPromptRow(prompt: prompt)
                                .padding(.vertical, Self.rowInset)
                            Divider()
                        }
                    }
                }
            }
        }
    }

    private var savedLibrary: some View {
        VStack(alignment: .leading) {
            header
            Text(model.cloudStatus)
                .interfaceFont(.caption)
                .foregroundStyle(.secondary)
            if let error = model.error {
                Text(error).foregroundStyle(.red).textSelection(.enabled)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(repositoryPrompts) { prompt in
                        row(prompt)
                        Divider()
                    }
                }
            }
            .overlay {
                if repositoryPrompts.isEmpty {
                    ContentUnavailableView(
                        "No saved prompts",
                        systemImage: "text.bubble",
                        description: Text("Add reusable text and optionally configure a schedule."),
                    )
                }
            }
        }
    }

    private var header: some View {
        HStack {
            Picker("Repository", selection: $repositoryPath) {
                Text("All repositories").tag("")
                ForEach(repositories) { repository in
                    Label { Text(repository.name) } icon: {
                        OwnerAvatar(owner: repository.owner, size: Self.avatarSize).menuImage
                    }
                    .tag(repository.path)
                }
            }
            Spacer()
            Button("Add prompt", systemImage: "plus") {
                var prompt = SavedPrompt()
                prompt.repositoryPath = repositoryPath
                prompt.agent = AgentKind(rawValue: UserDefaults.standard.string(forKey: "agentKind") ?? "")
                    ?? .claudeCode
                editing = prompt
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .hoverHelp("Add a reusable prompt with an optional schedule")
        }
    }

    private func row(_ prompt: SavedPrompt) -> some View {
        HStack(alignment: .top) {
            details(prompt)
            controls(prompt)
        }
        .padding(.vertical, Self.rowInset)
        .disabled(model.runningID == prompt.id)
    }

    private func controls(_ prompt: SavedPrompt) -> some View {
        VStack(alignment: .trailing) {
            HStack {
                Button("Edit prompt", systemImage: "pencil") { editing = prompt }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .hoverHelp("Edit this prompt and its optional schedule")
                Button("Delete prompt", systemImage: "trash", role: .destructive) { model.delete(prompt) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .hoverHelp("Remove this prompt; existing sessions and worktrees are kept")
            }
            if prompt.schedule != nil {
                HStack {
                    Toggle("Enable “" + prompt.name + "”", isOn: Binding(
                        get: { prompt.isEnabled },
                        set: { enabled in
                            var updated = prompt
                            updated.isEnabled = enabled
                            model.save(updated)
                        },
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    startButton(prompt)
                }
            }
        }
        .fixedSize()
    }

    private func details(_ prompt: SavedPrompt) -> some View {
        VStack(alignment: .leading) {
            PromptLibraryPreview(
                usage: prompt.schedule == nil ? "Inserts this prompt into a new session draft."
                    : "Runs on its schedule or with Start and can also be inserted into a session draft.",
                text: prompt.prompt,
                model: prompt.schedule == nil ? nil : .scheduled(prompt.agent, prompt.model),
                choices: dashboard.launchChoices,
            ) {
                SavedPromptLabel(
                    prompt: prompt, owner: repositories.first { $0.path == prompt.repositoryPath }?.owner,
                )
            }
            if let schedule = prompt.schedule {
                let summary = scheduleSummary(prompt, schedule: schedule)
                let launchError = prompt.lastError == prompt.agent.unsupportedModelMessage ? nil : prompt.lastError
                HStack {
                    OwnerAvatar(
                        owner: repositories.first { $0.path == prompt.repositoryPath }?.owner, size: Self.avatarSize,
                    )
                    Text(summary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .interfaceFont(.caption)
                .hoverHelp(summary + (prompt.lastSession.map { "\n" + $0 } ?? ""))
                if model.runningID == prompt.id {
                    Label("Starting agent…", systemImage: "hourglass")
                } else if let error = modelWarning(for: prompt) ?? launchError {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                }
            }
        }
    }

    private func startButton(_ prompt: SavedPrompt) -> some View {
        let paused = dashboard.isOutOfOffice && model.workSettings(for: prompt, in: dashboard.workModeSettings) != nil
        let warning = modelWarning(for: prompt)
        return BusyButton(
            "",
            busy: "",
            systemImage: "play.fill",
            accessibilityLabel: "Start prompt",
            disabled: model.runningID != nil || prompt.isValid == false || paused || warning != nil,
        ) {
            await model.start(prompt)
        }
        .hoverHelp(warning ?? (paused ? "Work schedules are paused while out of office"
                : "Start now and keep the current schedule"))
    }

    private func modelWarning(for prompt: SavedPrompt) -> String? {
        if dashboard.modelCatalogues[prompt.agent]?.supports(model: prompt.model, effort: prompt.effort) == false {
            prompt.agent.unsupportedModelMessage
        } else {
            nil
        }
    }

    private func scheduleSummary(_ prompt: SavedPrompt, schedule: PromptSchedule) -> String {
        var parts = [
            URL(filePath: prompt.repositoryPath).lastPathComponent,
            schedule.frequency.rawValue.capitalized,
        ]
        if let last = prompt.lastRun {
            parts.append("Last: " + last.formatted(date: .abbreviated, time: .shortened))
        }
        if prompt.isEnabled, let next = prompt.nextRun {
            parts.append("Next: " + next.formatted(date: .abbreviated, time: .shortened))
        } else {
            parts.append("Paused")
        }
        return parts.joined(separator: " · ")
    }
}
