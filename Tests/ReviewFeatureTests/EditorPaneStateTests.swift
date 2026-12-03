import AppKit
@testable import ReviewFeature
import SanductorData
import SanductorDomain
import SwiftUI
import Synchronization
import TerminalUI
import Testing

@MainActor
struct EditorPaneStateTests {
    // MARK: Internal

    @Test
    func `saved files stay with their worktree and closing overrides the legacy file`() throws {
        let suite = "EditorPaneStateTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let role = EditorPane.Role.utility
        defaults.set("old.swift", forKey: role.key("editorFilePath"))
        defaults.set("/first", forKey: role.key("editorFileWorktree"))
        #expect(role.file(in: "/first", defaults: defaults) == "old.swift")
        #expect(role.file(in: "/second", defaults: defaults) == nil)
        #expect(role.other.file(in: "/first", defaults: defaults) == nil)

        defaults.set("other.swift", forKey: role.key("editorFilePath", worktreePath: "/second"))
        defaults.set("", forKey: role.key("editorFilePath", worktreePath: "/first"))
        #expect(role.file(in: "/first", defaults: defaults)?.isEmpty == true)
        #expect(role.file(in: "/second", defaults: defaults) == "other.swift")
    }

    @Test
    func `a mounted finder rescans after a commit and a completed agent turn`() async throws {
        let fixture = try Fixture(role: .utility)
        defer { fixture.close() }
        fixture.defaults.set(".txt", forKey: fixture.role.key("finderQuery"))
        let file = URL(filePath: fixture.root + "/first/file.txt")
        fixture.show("first")
        try await fixture.waitForListing(["file.txt"])
        try FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appending(path: "renamed.txt"))
        fixture.show("first", revision: "new commit")
        try await fixture.waitForListing(["renamed.txt"])
        try Data().write(to: file)
        fixture.show("first", revision: "new commit", session: AgentSession(
            name: "agent", agent: .codexCLI, status: .running, activity: .done,
        ))
        try await fixture.waitForListing(["file.txt", "renamed.txt"])
        try FileManager.default.removeItem(at: file)
        fixture.show("first", revision: "new commit", session: AgentSession(
            name: "agent", agent: .codexCLI, status: .finished,
        ))
        try await fixture.waitForListing(["renamed.txt"])
        #expect(fixture.defaults.string(forKey: fixture.role.key("finderQuery")) == ".txt")
    }

    @Test
    func `binary files in the editor display an image or a read-only message`() throws {
        let fixture = try Fixture(role: .utility)
        defer { fixture.close() }
        let worktree = fixture.root + "/first"
        let file = URL(filePath: worktree + "/image")
        let shared = try #require(fixture.service.workspaceEditorFile(at: file.path, in: worktree))
        try #require(Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==")).write(to: file)
        guard case .image = EditorFileContents(path: file.path, workspaceFile: shared) else {
            Issue.record("The linked image should display in the editor")
            return
        }

        try Data([0, 1, 2]).write(to: file)
        guard case .unavailable = EditorFileContents(path: file.path, workspaceFile: shared) else {
            Issue.record("Binary data should not open as an editable text buffer")
            return
        }
    }

    @Test(arguments: EditorPane.Role.allCases)
    func `switching worktrees restores their files and scroll positions`(role: EditorPane.Role) async throws {
        let fixture = try Fixture(role: role)
        defer { fixture.close() }
        fixture.open(in: "first", line: 3)
        let first = try await fixture.editor(in: "first")
        let scroll = try #require(first.enclosingScrollView)
        let layout = try #require(unsafe first.layoutManager)
        try layout.ensureLayout(for: #require(unsafe first.textContainer))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 600))
        scroll.reflectScrolledClipView(scroll.contentView)
        let origin = scroll.contentView.bounds.origin
        try #require(origin.y > 0)

        fixture.open(in: "second", line: 7)
        _ = try await fixture.editor(in: "second")
        fixture.show("first")
        let restored = try await fixture.editor(in: "first")
        for _ in 0 ..< 100 where restored.enclosingScrollView?.contentView.bounds.origin != origin {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(restored.enclosingScrollView?.contentView.bounds.origin == origin)
        fixture.show("second")
        _ = try await fixture.editor(in: "second")
    }

    @Test(arguments: EditorPane.Role.allCases)
    func `opening a file wins over restoration of the worktree's previous tab`(role: EditorPane.Role) throws {
        let suite = "EditorPaneStateTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var tabs = ["/first": "shell", "/second": "review"]
        defaults.set(false, forKey: UtilityTabTarget.visibilityKey)
        defaults.set("shell", forKey: UtilityTabTarget.key)

        role.reveal(worktreePath: "/second", tabs: &tabs, defaults: defaults)
        // The newly selected worktree restores its tab after routing the file.
        defaults.set(tabs["/second"], forKey: UtilityTabTarget.key)
        #expect(defaults.string(forKey: UtilityTabTarget.key) == (role == .utility ? "editor" : "review"))
        #expect(defaults.bool(forKey: UtilityTabTarget.visibilityKey) == (role == .utility))
        #expect(tabs["/first"] == "shell")
    }

    @Test
    func `off-screen file requests preserve the selected worktree's tab`() throws {
        let suite = "EditorPaneStateTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var tabs = ["/first": "shell", "/second": "review"]
        defaults.set("shell", forKey: UtilityTabTarget.key)

        EditorPane.Role.utility.reveal(
            worktreePath: "/second", tabs: &tabs, defaults: defaults, revealGlobally: false,
        )
        // The selected worktree remembers the shared tab when it changes.
        tabs["/first"] = defaults.string(forKey: UtilityTabTarget.key)
        #expect(defaults.string(forKey: UtilityTabTarget.key) == "shell")
        #expect(tabs["/first"] == "shell")
        #expect(tabs["/second"] == "editor")

        defaults.set(tabs["/second"], forKey: UtilityTabTarget.key)
        #expect(defaults.string(forKey: UtilityTabTarget.key) == "editor")
        #expect(defaults.bool(forKey: UtilityTabTarget.visibilityKey))
    }

    // MARK: Private

    private struct Fixture {
        // MARK: Lifecycle

        init(role: EditorPane.Role) throws {
            self.role = role
            defaults = try #require(UserDefaults(suiteName: suite))
            root = FileManager.default.currentDirectoryPath + "/.test-scratch/" + suite
            for name in ["first", "second"] {
                try FileManager.default.createDirectory(atPath: root + "/" + name, withIntermediateDirectories: true)
                try (0 ..< 200)
                    .lazy
                    .map { name + " line " + String($0) }
                    .joined(separator: "\n")
                    .write(toFile: root + "/" + name + "/file.txt", atomically: true, encoding: .utf8)
            }
            let paths = WorkspacePaths(
                hostUser: "test",
                sharedWorkspace: root,
                sandboxHome: root + "/home",
                metadataFile: root + "/state.json",
            )
            service = SessionService(
                paths: paths,
                git: GitClient(runner: runner),
                herdr: HerdrClient(
                    runner: runner, launcher: SandvaultLauncher(hostUser: "test"), isInsideSandbox: true,
                ),
                github: GitHubClient(runner: runner),
                transcripts: TranscriptReader(),
                spool: EventSpool(directory: paths.eventsDirectory),
                store: MetadataStore(file: paths.metadataFile),
                runners: [],
                processes: runner,
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
        }

        // MARK: Internal

        let suite = "EditorPaneStateTests-" + UUID().uuidString
        let runner: ListingRunner = .init()
        let root: String
        let defaults: UserDefaults
        let role: EditorPane.Role
        let service: SessionService
        let host: NSHostingView = .init(rootView: AnyView(EmptyView()))
        let window: NSWindow = .init(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 400),
            styleMask: [],
            backing: .buffered,
            defer: false,
        )

        func open(in name: String, line: Int) {
            defaults.set("file.txt", forKey: role.key("editorFilePath", worktreePath: root + "/" + name))
            defaults.set(line, forKey: role.key("editorFileLine", worktreePath: root + "/" + name))
            defaults.set(
                defaults.integer(forKey: role.key("editorFileRequest")) + 1,
                forKey: role.key("editorFileRequest"),
            )
            show(name)
        }

        func waitForListing(_ expected: [String]) async throws {
            for _ in 0 ..< 100 where runner.files.withLock({ $0 }) != expected {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(runner.files.withLock { $0 } == expected)
        }

        func show(_ name: String, revision: String? = nil, session: AgentSession? = nil) {
            let listing = FileListingRequest(worktreePath: root + "/" + name, revision: revision, session: session)
            host.rootView = AnyView(EditorPane(listing: listing, service: service, role: role)
                // Matches the identity applied by RootView.editorPane.
                .id(root + "/" + name)
                .defaultAppStorage(defaults))
            host.layoutSubtreeIfNeeded()
        }

        func editor(in name: String) async throws -> EditingTextView {
            for _ in 0 ..< 100 {
                host.layoutSubtreeIfNeeded()
                if let view = Self.editor(in: host), view.string.hasPrefix(name) {
                    return view
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            let view = try #require(Self.editor(in: host), "The worktree's open file should be restored")
            try #require(view.string.hasPrefix(name))
            return view
        }

        func close() {
            host.rootView = AnyView(EmptyView())
            window.close()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(atPath: root)
        }

        // MARK: Private

        private static func editor(in view: NSView) -> EditingTextView? {
            (view as? EditingTextView) ?? view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
    }

    private final class ListingRunner: ProcessRunner {
        // MARK: Lifecycle

        deinit {
            // No process is spawned.
        }

        // MARK: Internal

        let files: Mutex<[String]> = .init([])

        func run(
            _ arguments: [String], workingDirectory: String?, environment _: [String: String], outputLimit _: Int?,
        ) throws -> ProcessResult {
            guard arguments.starts(with: ["rg", "--files"]), let workingDirectory else {
                return ProcessResult(status: 0, standardOutput: "", standardError: "")
            }

            let paths = try FileManager.default.contentsOfDirectory(atPath: workingDirectory).sorted()
            files.withLock { $0 = paths }
            return ProcessResult(status: 0, standardOutput: paths.joined(separator: "\n"), standardError: "")
        }
    }
}
