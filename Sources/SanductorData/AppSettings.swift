import Foundation
import SanductorDomain

/// The user preferences the Settings window edits, read where each
/// applies. One place holds the keys and defaults so the window and
/// the readers can never disagree; every value is derived state the
/// app works without, per the metadata rules.
public enum AppSettings {
    // MARK: Public

    /// Point sizes accepted by the font picker.
    public static let fontSizeRange: ClosedRange<Double> = 9 ... 32
    /// Seconds between visible dashboard refreshes.
    public static let pollRange = 2 ... 60
    /// Seconds between stack refreshes.
    public static let stackRange: ClosedRange<Double> = 15 ... 600

    /// The default reviewer; empty selects the other agent.
    public static let reviewAgentKey = "reviewAgent"

    /// The pull request timeline's order toggle, on until turned off;
    /// off is oldest first.
    public static let newestCommentsFirstKey = "newestCommentsFirst"

    /// The default for syncing PR text after a push.
    public static let pinPullRequestDescriptionsKey = "pinPullRequestDescriptions"

    /// Whether a click on a plain-text file path SwiftTerm detected in
    /// agent output opens it like a hyperlinked one; off by default.
    public static let opensDetectedFileLinksKey = "opensDetectedFileLinks"

    /// The poll cadence's storage key, in seconds.
    public static let pollIntervalKey = "pollIntervalSeconds"

    /// The stack re-derivation cadence's storage key, in seconds.
    public static let stackIntervalKey = "stackRefreshSeconds"

    /// The idle-sleep inhibition toggle's storage key.
    public static let inhibitsSleepKey = "inhibitsSleepWhileWorking"

    /// The signing requirement toggle's storage key.
    public static let requireSignedCommitsKey = "requireSignedCommits"

    /// The external editor command's storage key.
    public static let externalEditorKey = "externalEditorCommand"

    /// The Cmd-click browser's storage key, an application path;
    /// empty means the system's default browser.
    public static let externalBrowserKey = "externalBrowser"

    /// The repositories directory override's storage key; empty
    /// keeps the shared workspace's own.
    public static let repositoriesDirectoryKey = "repositoriesDirectory"

    /// The worktrees directory override's storage key.
    public static let worktreesDirectoryKey = "worktreesDirectory"

    /// Interface typography: labels, headings, captions and prose.
    public static let interfaceFontNameKey: String = FontPreferences.interfaceFontNameKey
    /// The interface body point size, which every text style follows.
    public static let interfaceFontSizeKey: String = FontPreferences.interfaceFontSizeKey

    /// The monospace face's storage key.
    public static let codeFontNameKey: String = FontPreferences.codeFontNameKey

    /// The monospace point size's storage key.
    public static let codeFontSizeKey: String = FontPreferences.codeFontSizeKey

    /// Repository-name typography in the sidebar.
    public static let repositoryFontNameKey = "repositoryFontName"
    /// The repository-name point size.
    public static let repositoryFontSizeKey = "repositoryFontSize"

    /// Worktree and branch-name typography.
    public static let nameFontNameKey: String = FontPreferences.nameFontNameKey
    /// The point size for worktree and branch names.
    public static let nameFontSizeKey: String = FontPreferences.nameFontSizeKey

    /// The utility pane's tab typography.
    public static let tabFontNameKey = "tabFontName"
    /// The utility tab point size.
    public static let tabFontSizeKey = "tabFontSize"

    /// How often the system is re-read while the window shows.
    public static var pollInterval: Int {
        let stored = UserDefaults.standard.integer(forKey: pollIntervalKey)
        return stored > 0 ? stored : defaultPollInterval
    }

    /// How long a derived stack is trusted before re-deriving.
    public static var stackInterval: TimeInterval {
        let stored = UserDefaults.standard.double(forKey: stackIntervalKey)
        return stored > 0 ? stored : defaultStackInterval
    }

    /// Whether to pin PR descriptions without an explicit choice.
    public static var pinDescriptionsByDefault: Bool {
        UserDefaults.standard.bool(forKey: pinPullRequestDescriptionsKey)
    }

    /// Whether running agents and shells block idle sleep.
    public static var inhibitsSleep: Bool {
        boolDefaultingTrue(inhibitsSleepKey)
    }

    /// Whether pushing demands a signed tip. On by default: the
    /// sandbox cannot sign and unsigned pushes are normally blocked
    /// by hooks, but a repository without that hook may not care.
    public static var requiresSignedCommits: Bool {
        boolDefaultingTrue(requireSignedCommitsKey)
    }

    /// The review model preference, kept separately for each agent.
    public static func reviewModelKey(for agent: AgentKind) -> String {
        "reviewModel." + agent.rawValue
    }

    /// The review effort preference, independent of session defaults.
    public static func reviewEffortKey(for agent: AgentKind) -> String {
        "reviewEffort." + agent.rawValue
    }

    /// Reads preferences when a review starts; empty values keep CLI defaults.
    public static func reviewOptions(
        for agent: AgentKind,
        defaults: UserDefaults = .standard,
    ) -> AgentLaunchOptions {
        AgentLaunchOptions(
            model: defaults.string(forKey: reviewModelKey(for: agent)).flatMap { $0.isEmpty ? nil : $0 },
            effort: defaults.string(forKey: reviewEffortKey(for: agent)).flatMap { $0.isEmpty ? nil : $0 },
        )
    }

    // MARK: Internal

    static let defaultPollInterval = 5
    static let defaultStackInterval: TimeInterval = 60

    // MARK: Private

    /// A toggle whose absence means true, so existing behaviour
    /// holds until the user turns it off.
    private static func boolDefaultingTrue(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil || UserDefaults.standard.bool(forKey: key)
    }
}
