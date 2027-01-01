import AppKit
import DashboardFeature
import SanductorData
import SanductorDomain
import SanductorInterface
import SessionFeature
import SwiftUI

// MARK: - SettingsView

/// The Settings window (Cmd-,): the preferences that were scattered
/// across menus, hidden defaults keys and constants, in one place.
struct SettingsView: View {
    // MARK: Internal

    let dependencies: AppDependencies

    var body: some View {
        TabView(selection: $pane) {
            GeneralSettingsPane(settings: dependencies.settings)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag("general")
            WorkModeSettingsPane(dashboard: dependencies.dashboard)
                .tabItem { Label("Work hours", systemImage: "briefcase") }
                .tag("workMode")
            PromptsView(model: dependencies.prompts, dashboard: dependencies.dashboard)
                .tabItem { Label("Prompts", systemImage: "text.bubble") }
                .tag("prompts")
            SecretsSettingsPane(service: dependencies.service)
                .tabItem { Label("Secrets", systemImage: "key") }
                .tag("secrets")
            sessionsPane
            ReviewSettingsPane(dashboard: dependencies.dashboard)
                .tabItem { Label("Review", systemImage: "text.bubble") }
                .tag("review")
            FontsSettingsPane()
                .tabItem { Label("Fonts", systemImage: "textformat.size") }
                .tag("fonts")
            NotificationsSettingsPane()
                .tabItem { Label("Notifications", systemImage: "bell") }
                .tag("notifications")
            AdvancedSettingsPane()
                .tabItem { Label("Advanced", systemImage: "wrench.and.screwdriver") }
                .tag("advanced")
        }
        .frame(width: Self.width, height: Self.height)
        .onAppear {
            if pane == "schedules" {
                pane = "prompts"
            } else if pane == "editor" {
                pane = "general"
            }
        }
    }

    // MARK: Private

    private static let width: CGFloat = 840
    private static let height: CGFloat = 720

    @AppStorage("settingsPane")
    private var pane = "general"
    @AppStorage("closeBrowserRequest")
    private var closeBrowserRequest = 0
    @AppStorage("agentKind")
    private var agent: AgentKind = .claudeCode
    @AppStorage("agentModel")
    private var agentModel = ""
    @AppStorage("agentEffort")
    private var agentEffort = ""

    private var sessionsPane: some View {
        VStack(spacing: 0) {
            LabeledContent("New session defaults") {
                AgentOptionPickers(
                    agent: $agent,
                    model: $agentModel,
                    effort: $agentEffort,
                    choices: dependencies.dashboard.launchChoices,
                )
            }
            .padding()
            Divider()
            SessionManagerView(service: dependencies.service) { path in
                UserDefaults.standard.set(path, forKey: "closeBrowserPath")
                closeBrowserRequest += 1
            }
        }
        .tabItem { Label("Sessions", systemImage: "terminal") }
        .tag("sessions")
    }
}

// MARK: - GeneralSettingsPane

/// External apps, signing and restored host preferences.
private struct GeneralSettingsPane: View {
    // MARK: Internal

    let settings: PortableSettings

    var body: some View {
        Form {
            if settings.restoredHostSettings.isEmpty == false {
                Section("Restored host settings") {
                    ForEach(settings.restoredHostSettings.keys.sorted(), id: \.self) { key in
                        if let value = settings.restoredHostSettings[key],
                           let title = PortableSettings.hostSettingTitles[key]
                        {
                            LabeledContent(title) {
                                Text(verbatim: value).textSelection(.enabled)
                                Button("Use on this Mac") { settings.useHostSetting(key, value: value) }
                            }
                        }
                    }
                }
            }
            signingSection
            externalAppsSection
            agentOutputSection
            conversationsSection
        }
        .formStyle(.grouped)
    }

    // MARK: Private

    /// The apps registered for web links, by their shown names.
    private static let browsers: [(name: String, path: String)] = {
        guard let web = URL(string: "https://example.com") else {
            return []
        }

        return NSWorkspace.shared
            .urlsForApplications(toOpen: web)
            .map { (name: FileManager.default.displayName(atPath: $0.path), path: $0.path) }
            .sorted { $0.name < $1.name }
    }()

    @AppStorage(AppSettings.requireSignedCommitsKey)
    private var requireSignedCommits = true
    @AppStorage(AppSettings.externalBrowserKey)
    private var externalBrowser = ""
    @AppStorage(AppSettings.externalEditorKey)
    private var externalEditor = ""

    @AppStorage(AppSettings.pinPullRequestDescriptionsKey)
    private var pinPullRequestDescriptions = false
    @AppStorage(AppSettings.newestCommentsFirstKey)
    private var newestCommentsFirst = true
    @AppStorage(AppSettings.opensDetectedFileLinksKey)
    private var opensDetectedFileLinks = false

    private var conversationsSection: some View {
        Section("Pull requests") {
            Toggle("Pin PR descriptions by default", isOn: $pinPullRequestDescriptions)
            Text("Update the title and body from the commit message on single-commit pushes. "
                + "Cmd-click the reset button on a PR to pin or unpin it.")
                .interfaceFont(.caption)
                .foregroundStyle(.secondary)
            Toggle("Show newest comments first", isOn: $newestCommentsFirst)
            Text("Off, a pull request's comments and reviews read oldest first; its description stays on top.")
                .interfaceFont(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var agentOutputSection: some View {
        Section("Agent output") {
            Toggle("Open plain file paths on click", isOn: $opensDetectedFileLinks)
            Text("Agents usually print paths without a link. On, clicking a path or file:// URL in agent output "
                + "previews it in Quick Look and Cmd-click opens it in its default app; off, it stays selectable "
                + "text only.")
                .interfaceFont(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var signingSection: some View {
        Section("Signing") {
            Toggle("Require signed commits", isOn: $requireSignedCommits)
            Text("Off, nothing signs or checks signatures: rebases stop passing "
                + "--gpg-sign and pushes skip the tip check.")
                .interfaceFont(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var externalAppsSection: some View {
        Section("External apps") {
            Picker("Web browser", selection: $externalBrowser) {
                Text("Default browser").tag("")
                ForEach(Self.browsers, id: \.path) { browser in
                    Text(browser.name).tag(browser.path)
                }
            }
            Text("Cmd-click a web link to open it in this browser. A plain click opens it in Sanductor.")
                .interfaceFont(.caption)
                .foregroundStyle(.secondary)
            TextField("Editor command", text: $externalEditor, prompt: Text("e.g. zed --wait"))
            Text("Cmd-click a workspace file in agent output to open it in its default app. "
                + "Elsewhere, Cmd-click uses this editor, or the file’s default app if the command is empty. "
                + "A plain click opens the file in Sanductor. Sanductor splits the command on spaces and appends "
                + "the worktree path followed by the file path. Open in external editor passes just the directory.")
                .interfaceFont(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - AdvancedSettingsPane

/// Cadences and machinery: how often the system is re-read, sleep
/// inhibition and the performance log.
private struct AdvancedSettingsPane: View {
    // MARK: Internal

    var body: some View {
        Form {
            locationsSection
            cadenceSection
            machineSection
        }
        .formStyle(.grouped)
    }

    // MARK: Private

    private static let stackStep: Double = 15

    /// Literal defaults, matching `AppSettings`' own: the formatter
    /// rewrites `Type.member` initialisers into broken type
    /// annotations, so the shared constants cannot be named here.
    @AppStorage(AppSettings.pollIntervalKey)
    private var pollSeconds = 5
    @AppStorage(AppSettings.stackIntervalKey)
    private var stackSeconds = 60.0
    @AppStorage(AppSettings.inhibitsSleepKey)
    private var inhibitsSleep = true

    /// Redraws the toggle when flipped; the truth lives in the
    /// marker file `PerformanceLog` reads.
    @State private var logGeneration = 0

    private var performanceLogBinding: Binding<Bool> {
        Binding(
            get: {
                _ = logGeneration
                return PerformanceLog.isEnabled
            },
            set: { enabled in
                PerformanceLog.setEnabled(enabled)
                logGeneration += 1
            },
        )
    }

    private var locationsSection: some View {
        let shared = WorkspacePaths.current().sharedWorkspace
        return Section("Locations") {
            LocationRow(
                title: "Repositories",
                key: AppSettings.repositoriesDirectoryKey,
                fallback: shared + "/repositories",
            )
            LocationRow(
                title: "Worktrees",
                key: AppSettings.worktreesDirectoryKey,
                fallback: shared + "/worktrees",
            )
            Text("Where checkouts and worktrees live; the defaults are the shared "
                + "workspace's own directories. Takes effect on the next refresh, which "
                + "is also when the sanductor command and the iPhone follow them.")
                .interfaceFont(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var cadenceSection: some View {
        Section("Cadence") {
            LabeledContent("Refresh every") {
                Stepper(String(pollSeconds) + " s", value: $pollSeconds, in: AppSettings.pollRange)
            }
            Text("How often herdr, git and transcripts are re-read while the window is "
                + "visible; hidden windows drop to a minute regardless.")
                .interfaceFont(.caption)
                .foregroundStyle(.secondary)
            LabeledContent("Re-derive stacks every") {
                Stepper(
                    String(Int(stackSeconds)) + " s",
                    value: $stackSeconds,
                    in: AppSettings.stackRange,
                    step: Self.stackStep,
                )
            }
            Text("How long a derived branch stack is trusted; lone branches wait five "
                + "times as long.")
                .interfaceFont(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var machineSection: some View {
        Section("Machine") {
            Toggle("Keep the Mac awake while agents or shells run", isOn: $inhibitsSleep)
            Text("Blocks idle sleep only; closing the lid still sleeps.")
                .interfaceFont(.caption)
                .foregroundStyle(.secondary)
            Toggle("Performance log", isOn: performanceLogBinding)
            Text("Records every process, network call and cache decision to the shared "
                + "log, the switch script/performance-log flips.")
                .interfaceFont(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - LocationRow

/// One Settings-chosen directory: the current pick or its default,
/// a chooser and the way back.
private struct LocationRow: View {
    // MARK: Lifecycle

    init(title: String, key: String, fallback: String) {
        self.title = title
        self.fallback = fallback
        _stored = AppStorage(wrappedValue: "", key)
    }

    // MARK: Internal

    let title: String
    let fallback: String

    var body: some View {
        LabeledContent(title) {
            HStack {
                Text(stored.isEmpty ? fallback : stored)
                    .foregroundStyle(stored.isEmpty ? Color.secondary : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button("Choose…") { choose() }
                    .hoverHelp("Pick another directory")
                if stored.isEmpty == false {
                    Button("Default") { stored = "" }
                        .hoverHelp("Back to " + fallback)
                }
            }
        }
    }

    // MARK: Private

    @AppStorage private var stored: String

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: stored.isEmpty ? fallback : stored)
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        stored = url.path
    }
}
